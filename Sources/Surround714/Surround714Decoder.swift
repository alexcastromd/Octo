import Accelerate
import AVFoundation
import Foundation

/// Decodificação e agendamento da área 7.1.4. Roda na própria fila serial, fora da `@MainActor`:
/// lê o par (`Merged714Reader`), aplica mute/solo/volume, reordena para o layout Atmos 7.1.4
/// e mantém buffers enfileirados no `playerNode`. O `play()` do nó é sempre validado na `@MainActor`
/// com geração e estado do engine para evitar `NSException` em transições rápidas.
final class Surround714Decoder: @unchecked Sendable {
    let playerNode: AVAudioPlayerNode
    private let queue = DispatchQueue(label: "Octo.Surround714.decode", qos: .userInitiated)

    /// Níveis por canal (0...1, ordem do arquivo) para o Palco, cerca de 15 vezes por segundo.
    var onLevels: (@Sendable ([Float]) -> Void)?
    /// O último buffer do par tocou. Carrega a geração para descartar avisos antigos (`isCurrent`).
    var onFinished: (@Sendable (Int) -> Void)?
    var onError: (@Sendable (String) -> Void)?

    /// Hooks opcionais usados em testes para verificar a coordenação de `play()`, contagem de `start` e RMS.
    var isEngineRunningCheck: (@MainActor () -> Bool)?
    var playNodeHandler: (@MainActor () -> Void)?
    var onStartInvoked: (() -> Void)?
    var onRMSComputed: (@Sendable () -> Void)?
    #if DEBUG
    var currentFrameOverrideForTesting: (() -> AVAudioFramePosition?)?
    #endif

    // Apenas tocados em `queue`
    private var reader: Merged714Reader?
    private var format: AVAudioFormat?
    private var scheduledAhead = 0
    private var reachedEnd = false
    /// A leitura falhou: o fim não é real, então não reporta término da faixa.
    private var readFailed = false
    private var levelSmoothing = [Float](repeating: 0, count: 12)
    private var lastLevelPush = Date.distantPast

    /// Estado sincronizado entre `@MainActor` e `queue` sem esperar leitura de disco.
    private let stateLock = NSLock()
    private var generation = 0
    private var playToken = 0
    private var wantsPlay = false
    private var isRenderTimeValid = false
    private var startFrame: AVAudioFramePosition = 0
    /// Medição RMS e envio para o Palco só rodam quando há tela visível em primeiro plano.
    private var meteringEnabled = false

    /// Serializa apenas `playerNode.scheduleBuffer` e `playerNode.stop()` (microssegundos, nunca durante I/O).
    /// Ordem de locks quando combinados: sempre `nodeLock` antes de `stateLock`.
    private let nodeLock = NSLock()

    private let gainLock = NSLock()
    private var gains = [Float](repeating: 1, count: 12)

    static let chunk: AVAudioFrameCount = 2048
    /// Cerca de 0,35 s enfileirados a 48 kHz: folga para leitura lenta sem falhas no áudio.
    private static let buffersAhead = 8
    /// Ordem no arquivo (L R C LFE Rls Rrs Ls Rs Ltf Rtf Ltb Rtb) -> Atmos 7.1.4 (L R C LFE Ls Rs Rls Rrs Vhl Vhr Ltr Rtr).
    private static let outputMap = [0, 1, 2, 3, 6, 7, 4, 5, 8, 9, 10, 11]

    init(playerNode: AVAudioPlayerNode) {
        self.playerNode = playerNode
    }

    /// Novo par: invalida imediatamente o que estava agendado e prepara a leitura do início.
    func setReader(_ newReader: Merged714Reader) {
        invalidateSynchronously(startFrame: 0)
        queue.async { [self] in
            reader = newReader
            scheduledAhead = 0
            reachedEnd = false
            readFailed = false
            levelSmoothing = [Float](repeating: 0, count: 12)
        }
    }

    /// Formato de saída do `playerNode` (definido quando o grafo é conectado).
    func setFormat(_ newFormat: AVAudioFormat) {
        queue.async { [self] in
            format = newFormat
        }
    }

    /// Para o nó e descarta buffers pendentes (conclusões antigas são ignoradas pela geração).
    func stop() {
        invalidateSynchronously(startFrame: nil)
        queue.async { [self] in
            scheduledAhead = 0
            reachedEnd = false
            readFailed = false
        }
    }

    /// Para a reprodução e libera o leitor (fecha os descritores de arquivo dos dois FLACs).
    func unload() {
        invalidateSynchronously(startFrame: nil)
        queue.async { [self] in
            reader = nil
            scheduledAhead = 0
            reachedEnd = false
            readFailed = false
        }
    }

    /// Começa a ler em `frame`; inicia o nó se `play` for verdadeiro e a geração continuar ativa.
    func start(at frame: AVAudioFramePosition, play: Bool) {
        onStartInvoked?()
        let (gen, token) = beginStartSynchronously(at: frame, play: play)
        queue.async { [self] in
            guard isCurrent(gen) else { return }
            scheduledAhead = 0
            reachedEnd = false
            readFailed = false
            reader?.seek(to: frame)
            let actualFrame = reader?.position ?? frame
            updateStartFrameIfCurrent(actualFrame, generation: gen)
            scheduleMore(for: gen)
            if play, canStartPlayback(generation: gen, playToken: token) {
                dispatchPlayIfCurrent(generation: gen, playToken: token)
            }
        }
    }

    /// Retoma após pausa: completa a fila de buffers se necessário e inicia o nó na `@MainActor`.
    func resume() {
        let (gen, token) = beginResumeSynchronously()
        queue.async { [self] in
            guard canStartPlayback(generation: gen, playToken: token) else { return }
            if scheduledAhead == 0 && !reachedEnd && !readFailed {
                scheduleMore(for: gen)
            }
            if canStartPlayback(generation: gen, playToken: token) {
                dispatchPlayIfCurrent(generation: gen, playToken: token)
            }
        }
    }

    /// Pausa imediatamente: invalida pedidos pendentes de `play()` antes do `engine.pause()`.
    func pause() {
        stateLock.lock()
        playToken += 1
        wantsPlay = false
        stateLock.unlock()
        playerNode.pause()
    }

    func setGains(_ newGains: [Float]) {
        gainLock.lock()
        gains = newGains
        gainLock.unlock()
    }

    /// Ativa ou desativa o cálculo de RMS e o envio de níveis para o Palco.
    /// Protegido por `stateLock` (mantendo a ordem `nodeLock` antes de `stateLock`).
    func setMeteringEnabled(_ enabled: Bool) {
        stateLock.lock()
        let changed = (meteringEnabled != enabled)
        meteringEnabled = enabled
        stateLock.unlock()
        if changed && !enabled {
            queue.async { [self] in
                levelSmoothing = [Float](repeating: 0, count: 12)
                lastLevelPush = .distantPast
            }
        }
    }

    var isMeteringEnabled: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return meteringEnabled
    }

    /// Esta geração ainda é a atual? (Leitura imediata sem esperar a fila de decodificação.)
    func isCurrent(_ gen: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return gen == generation
    }

    /// Posição atual em quadros a partir do que o nó realmente renderizou.
    func currentFrame() -> AVAudioFramePosition? {
        #if DEBUG
        if let override = currentFrameOverrideForTesting {
            return override()
        }
        #endif
        stateLock.lock()
        let valid = isRenderTimeValid
        let start = startFrame
        stateLock.unlock()
        guard valid else { return nil }
        // `lastRenderTime` pode existir sem tempo válido logo após iniciar/reconectar o engine:
        // chamar `playerTime(forNodeTime:)` nesse estado lança NSException e fecha o app.
        guard let nodeTime = playerNode.lastRenderTime, nodeTime.isSampleTimeValid,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
              playerTime.isSampleTimeValid else { return nil }
        return start + playerTime.sampleTime
    }

    // MARK: - Sincronização sem bloqueio de I/O

    private func invalidateSynchronously(startFrame newStartFrame: AVAudioFramePosition?) {
        nodeLock.lock()
        stateLock.lock()
        generation += 1
        playToken += 1
        wantsPlay = false
        isRenderTimeValid = false
        if let newStartFrame {
            startFrame = newStartFrame
        }
        stateLock.unlock()
        playerNode.stop()
        nodeLock.unlock()
    }

    private func beginStartSynchronously(at frame: AVAudioFramePosition, play: Bool) -> (Int, Int) {
        nodeLock.lock()
        stateLock.lock()
        generation += 1
        playToken += 1
        wantsPlay = play
        isRenderTimeValid = false
        startFrame = frame
        let gen = generation
        let token = playToken
        stateLock.unlock()
        playerNode.stop()
        nodeLock.unlock()
        return (gen, token)
    }

    private func beginResumeSynchronously() -> (Int, Int) {
        stateLock.lock()
        playToken += 1
        wantsPlay = true
        let gen = generation
        let token = playToken
        stateLock.unlock()
        return (gen, token)
    }

    private func updateStartFrameIfCurrent(_ frame: AVAudioFramePosition, generation gen: Int) {
        stateLock.lock()
        if generation == gen {
            startFrame = frame
        }
        stateLock.unlock()
    }

    private func canStartPlayback(generation gen: Int, playToken token: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return generation == gen && playToken == token && wantsPlay
    }

    /// Executa `playerNode.play()` na `@MainActor` somente se o pedido ainda for o atual e o engine estiver rodando.
    private func dispatchPlayIfCurrent(generation gen: Int, playToken token: Int) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.canStartPlayback(generation: gen, playToken: token) else { return }
            let engineRunning = self.isEngineRunningCheck?() ?? (self.playerNode.engine?.isRunning == true)
            guard engineRunning else { return }
            if let playNodeHandler = self.playNodeHandler {
                playNodeHandler()
            } else {
                self.playerNode.play()
            }
            self.stateLock.lock()
            if self.generation == gen && self.playToken == token && self.wantsPlay {
                self.isRenderTimeValid = true
            }
            self.stateLock.unlock()
        }
    }

    // MARK: - Exclusivo da fila serial (`queue`)

    /// Reordena, aplica ganho por canal, limitador suave (quando `gain > 1`) e RMS vetorizado com vDSP.
    static func mixBlock(
        base: UnsafePointer<UnsafeMutablePointer<Float>>,
        heights: UnsafePointer<UnsafeMutablePointer<Float>>,
        into out: UnsafePointer<UnsafeMutablePointer<Float>>,
        frames: Int,
        gains: [Float],
        meterActive: Bool,
        rmsOut: inout [Float]?
    ) {
        let count = vDSP_Length(frames)
        for outChannel in 0..<12 {
            let source = Self.outputMap[outChannel]
            let src = source < 8 ? base[source] : heights[source - 8]
            let dst = out[outChannel]
            let gain = gains[source]
            if gain == 0 {
                vDSP_vclr(dst, 1, count)
                if meterActive { rmsOut?[source] = 0 }
                continue
            }
            if gain == 1 {
                dst.update(from: src, count: frames)
            } else {
                var g = gain
                vDSP_vsmul(src, 1, &g, dst, 1, count)
            }
            // Reforço de volume (ganho acima de 1): limitador suave, sem corte seco.
            if gain > 1 {
                ChannelMuteState.softLimit(dst, stride: 1, frames: frames)
            }
            if meterActive {
                var chRMS: Float = 0
                vDSP_rmsqv(dst, 1, &chRMS, count)
                rmsOut?[source] = chRMS
            }
        }
    }

    private func scheduleMore(for gen: Int) {
        guard let reader, let format else { return }
        while scheduledAhead < Self.buffersAhead && !reachedEnd {
            guard isCurrent(gen) else { return }
            var bufferToSchedule: AVAudioPCMBuffer?
            var capturedRMS: [Float]?
            let frames: Int
            do {
                frames = try reader.readDirect { base, heights, readFrames in
                    guard self.isCurrent(gen) else { return }
                    self.gainLock.lock()
                    let g = self.gains
                    self.gainLock.unlock()

                    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(readFrames)),
                          let out = buffer.floatChannelData else { return }
                    buffer.frameLength = AVAudioFrameCount(readFrames)
                    let meterActive = self.isMeteringEnabled
                    var rms: [Float]? = meterActive ? [Float](repeating: 0, count: 12) : nil
                    Self.mixBlock(
                        base: base,
                        heights: heights,
                        into: out,
                        frames: readFrames,
                        gains: g,
                        meterActive: meterActive,
                        rmsOut: &rms
                    )
                    if meterActive {
                        self.onRMSComputed?()
                    }
                    bufferToSchedule = buffer
                    capturedRMS = rms
                }
            } catch {
                guard isCurrent(gen) else { return }
                let message = "Erro ao ler o arquivo: \(error.localizedDescription)"
                let callback = onError
                DispatchQueue.main.async { callback?(message) }
                reachedEnd = true
                readFailed = true
                break
            }
            guard isCurrent(gen) else { return }
            guard frames > 0 else { reachedEnd = true; break }
            guard let buffer = bufferToSchedule else { break }

            nodeLock.lock()
            guard isCurrent(gen) else {
                nodeLock.unlock()
                return
            }
            scheduledAhead += 1
            // .dataConsumed: reabastece assim que o nó consome o buffer. Com .dataPlayedBack
            // o reabastecimento esperava o áudio ser OUVIDO, e na latência Bluetooth (AirPods,
            // 0,2 s ou mais) a fila secava antes de repor: gerava engasgos no som.
            playerNode.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
                guard let self else { return }
                self.queue.async {
                    guard self.isCurrent(gen) else { return }
                    self.scheduledAhead = max(0, self.scheduledAhead - 1)
                    // O medidor acompanha o que está tocando agora, não o que foi lido à frente.
                    if let capturedRMS {
                        self.pushLevels(capturedRMS)
                    }
                    self.scheduleMore(for: gen)
                }
            }
            nodeLock.unlock()
        }
        // Cobre também início JÁ no final (seek até o fim, +15 s perto do fim): nada foi
        // agendado, então nenhum callback chegaria para avisar o término.
        if isCurrent(gen) && reachedEnd && !readFailed && scheduledAhead == 0 {
            let callback = onFinished
            // O último buffer foi consumido, mas o som ainda está a caminho da saída
            // (Bluetooth): espera esse atraso para não cortar o final da faixa.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.outputDelay()) { callback?(gen) }
        }
    }

    private static func outputDelay() -> TimeInterval {
        let session = AVAudioSession.sharedInstance()
        return min(max(session.outputLatency + session.ioBufferDuration, 0), 1)
    }

    private func pushLevels(_ rms: [Float]) {
        guard isMeteringEnabled else { return }
        for i in 0..<12 {
            let db = rms[i] > 0.000_001 ? 20 * log10(rms[i]) : -120
            let target = min(max((db + 60) / 60, 0), 1)
            levelSmoothing[i] = target > levelSmoothing[i] ? target : max(target, levelSmoothing[i] * 0.8)
        }
        let now = Date()
        guard now.timeIntervalSince(lastLevelPush) > 1.0 / 15 else { return }
        lastLevelPush = now
        let levels = levelSmoothing
        let callback = onLevels
        DispatchQueue.main.async { callback?(levels) }
    }
}
