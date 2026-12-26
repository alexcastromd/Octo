import Accelerate
import AVFoundation
import Foundation
import os

/// Trava leve (os_unfair_lock) num endereço fixo. A thread de áudio só usa `tryLock`:
/// nunca fica esperando a interface (esperar na thread de tempo real dá falha no som).
final class UnfairLock {
    private let pointer: UnsafeMutablePointer<os_unfair_lock_s>

    init() {
        pointer = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock_s())
    }

    deinit {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    func lock() { os_unfair_lock_lock(pointer) }
    func unlock() { os_unfair_lock_unlock(pointer) }
    func tryLock() -> Bool { os_unfair_lock_trylock(pointer) }
}

/// Cópia dos controles que a thread de áudio usa num buffer.
struct ChannelControlSnapshot {
    var mask: UInt32 = 0
    var metering = false
    var customGain = false
    var totalBoost: Float = 1
}

/// Estado compartilhado entre a thread de áudio (tap) e a interface.
/// Guarda a máscara de canais mudos, os volumes e o nível RMS mais recente de cada canal.
final class ChannelMuteState {
    static let maxChannels = 32
    /// Duração fixa da rampa de ganho (12 ms) para evitar estalos sem depender do tamanho
    /// do callback do CoreAudio (que varia entre 64 e 4096 frames conforme a rota de saída).
    static let rampDurationSeconds: Double = 0.012
    /// Taxa de amostragem padrão usada como fallback quando `mSampleRate <= 0`.
    static let defaultSampleRate: Double = 48_000

    /// Converte a taxa de amostragem em número fixo de amostras para a rampa de 12 ms
    /// (mínimo de 1 frame; fallback para 48 kHz = 576 frames quando inválida).
    static func rampFrames(sampleRate: Double) -> Int {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : defaultSampleRate
        return max(1, Int((rate * rampDurationSeconds).rounded()))
    }

    /// Antes era um NSLock pego 3 + 2×canais vezes por buffer (27 no 7.1.4) na thread de
    /// áudio. Agora a thread de áudio tenta a trava uma vez para copiar tudo e uma para
    /// publicar os níveis; se a interface estiver no meio de uma mudança, usa a cópia anterior.
    private let lock = UnfairLock()
    private var _mask: UInt32 = 0
    private var _meteringEnabled = false
    private var _hasCustomGain = false
    /// Reforço de volume geral (1 = desligado). Acima de 1 entra o limitador suave.
    private var _boost: Float = 1
    /// Compensação de volume do canal isolado (1 = desligada). Soma com o reforço geral
    /// e também passa pelo limitador suave.
    private var _soloMakeup: Float = 1
    private let levels: UnsafeMutablePointer<Float>
    private let gains: UnsafeMutablePointer<Float>

    init() {
        levels = UnsafeMutablePointer<Float>.allocate(capacity: Self.maxChannels)
        levels.initialize(repeating: 0, count: Self.maxChannels)
        gains = UnsafeMutablePointer<Float>.allocate(capacity: Self.maxChannels)
        gains.initialize(repeating: 1, count: Self.maxChannels)
    }

    deinit {
        levels.deallocate()
        gains.deallocate()
    }

    /// Chamar com o lock: ganho alvo de cada canal (0 no mudo) e os controles do buffer.
    private func fillSnapshot(targets: UnsafeMutablePointer<Float>) -> ChannelControlSnapshot {
        let total = _boost * _soloMakeup
        for ch in 0..<Self.maxChannels {
            if (_mask & (UInt32(1) << ch)) != 0 {
                targets[ch] = 0
            } else {
                targets[ch] = _hasCustomGain ? gains[ch] * total : 1
            }
        }
        return ChannelControlSnapshot(mask: _mask, metering: _meteringEnabled, customGain: _hasCustomGain, totalBoost: total)
    }

    /// Thread de áudio (prepare, fora do tempo real): copia os controles atuais.
    func prepareSnapshot(targets: UnsafeMutablePointer<Float>) -> ChannelControlSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return fillSnapshot(targets: targets)
    }

    /// Thread de áudio (process): copia os controles sem esperar. nil = a interface está
    /// mudando algo neste instante; o tap segue com a cópia anterior por um buffer.
    func trySnapshot(targets: UnsafeMutablePointer<Float>) -> ChannelControlSnapshot? {
        guard lock.tryLock() else { return nil }
        defer { lock.unlock() }
        return fillSnapshot(targets: targets)
    }

    /// Thread de áudio: publica os níveis medidos neste buffer, sem esperar (se a trava
    /// estiver ocupada, pula: o medidor lê a 15 Hz e nem nota).
    func tryPublishLevels(_ values: UnsafePointer<Float>, count: Int) {
        let n = min(max(count, 0), Self.maxChannels)
        guard n > 0, lock.tryLock() else { return }
        levels.update(from: values, count: n)
        lock.unlock()
    }

    /// Thread de áudio: algum canal ainda não chegou ao alvo (rampa pendente)?
    static func hasPendingRamp(applied: UnsafeMutablePointer<Float>) -> Bool {
        (0..<maxChannels).contains { applied[$0] != 1 }
    }

    /// Thread de áudio: aplica um ganho constante a `frames` amostras (sem rampa).
    private static func applySteadyGain(
        _ target: Float,
        samples: UnsafeMutablePointer<Float>,
        stride: Int,
        frames: Int
    ) {
        guard frames > 0 else { return }
        if target == 1 { return }
        if target == 0 {
            if stride == 1 {
                vDSP_vclr(samples, 1, vDSP_Length(frames))
            } else {
                var zero: Float = 0
                vDSP_vfill(&zero, samples, vDSP_Stride(stride), vDSP_Length(frames))
            }
            return
        }
        var g = target
        vDSP_vsmul(samples, vDSP_Stride(stride), &g, samples, vDSP_Stride(stride), vDSP_Length(frames))
    }

    /// Thread de áudio: aplica o ganho `target` ao canal com rampa linear de duração fixa
    /// (`rampFrames` amostras), distribuída entre callbacks curtos e encerrada na amostra
    /// exata em callbacks longos (com ganho estável na cauda restante).
    static func applyGain(
        applied: UnsafeMutablePointer<Float>,
        rampRemaining: UnsafeMutablePointer<Int>,
        rampTarget: UnsafeMutablePointer<Float>,
        rampFrames: Int,
        channel ch: Int,
        target: Float,
        samples: UnsafeMutablePointer<Float>,
        stride: Int,
        frames: Int
    ) {
        guard ch >= 0, ch < maxChannels, frames > 0, stride > 0 else { return }

        // Novo alvo (ou ganho inicial fora do alvo sem rampa ativa): reinicia a rampa
        // a partir do ganho atual `applied[ch]` para evitar saltos descontínuos.
        if target != rampTarget[ch] || (rampRemaining[ch] <= 0 && applied[ch] != target) {
            rampTarget[ch] = target
            rampRemaining[ch] = applied[ch] == target ? 0 : max(1, rampFrames)
        }

        var remaining = max(0, rampRemaining[ch])
        if remaining == 0 {
            applySteadyGain(target, samples: samples, stride: stride, frames: frames)
            return
        }

        let n = min(frames, remaining)
        let initialStart = applied[ch]
        var start = initialStart
        var step = (target - initialStart) / Float(remaining)
        vDSP_vrampmul(samples, vDSP_Stride(stride), &start, &step, samples, vDSP_Stride(stride), vDSP_Length(n))

        remaining -= n
        rampRemaining[ch] = remaining
        applied[ch] = remaining == 0 ? target : initialStart + step * Float(n)

        let tail = frames - n
        if tail > 0 {
            applySteadyGain(target, samples: samples + n * stride, stride: stride, frames: tail)
        }
    }

    /// Algum canal com volume próprio (sem contar o reforço de volume geral)?
    var hasChannelGain: Bool {
        lock.lock(); defer { lock.unlock() }
        return (0..<Self.maxChannels).contains { gains[$0] < 0.999 }
    }

    func setSoloMakeup(_ value: Float) {
        lock.lock()
        _soloMakeup = min(max(value, 1), 4)
        updateCustomGainFlag()
        lock.unlock()
    }

    func setBoost(_ value: Float) {
        lock.lock()
        _boost = min(max(value, 1), 4)
        updateCustomGainFlag()
        lock.unlock()
    }

    /// Chamar com o lock.
    private func updateCustomGainFlag() {
        _hasCustomGain = _boost > 1.001 || _soloMakeup > 1.001 || (0..<Self.maxChannels).contains { gains[$0] < 0.999 }
    }

    /// Thread de áudio: o canal precisa passar pelo limitador suave?
    /// Checa tanto o ganho atual (`applied`) quanto o alvo (`target`) para limitar também
    /// durante a rampa de descida quando o reforço ou a compensação de solo desligam.
    static func shouldSoftLimit(applied: Float, target: Float) -> Bool {
        applied > 1.001 || target > 1.001
    }

    @inline(__always)
    private static func softLimitSample(_ x: Float) -> Float {
        let knee: Float = 0.8
        let room: Float = 0.2
        let invRoom: Float = 5.0
        let a = abs(x)
        guard a > knee else { return x }
        let u = min((a - knee) * invRoom, 4.97)
        let u2 = u * u
        let num = u * (135_135 + u2 * (17_325 + u2 * (378 + u2)))
        let den = 135_135 + u2 * (62_370 + u2 * (3_150 + 28 * u2))
        let t = min(num / den, 1)
        let y = knee + room * t
        return x < 0 ? -y : y
    }

    /// Thread de áudio: limitador suave. Abaixo de 0,8 não mexe; acima, curva até no máximo 1,0
    /// em vez de cortar seco (o corte seco do reforço soava como estalo/distorção).
    /// Usa aproximação Padé [7/6] de `tanh` (erro máx. ~1,9e-5 na saída, monótona e sem libm).
    static func softLimit(_ samples: UnsafeMutablePointer<Float>, stride: Int, frames: Int) {
        guard frames > 0, stride > 0 else { return }
        if stride == 1 {
            var peak: Float = 0
            vDSP_maxmgv(samples, 1, &peak, vDSP_Length(frames))
            if peak <= 0.8 { return }

            let zeroV = SIMD4<Float>(repeating: 0)
            let kneeV = SIMD4<Float>(repeating: 0.8)
            let roomV = SIMD4<Float>(repeating: 0.2)
            let invRoomV = SIMD4<Float>(repeating: 5.0)
            let maxUV = SIMD4<Float>(repeating: 4.97)
            let oneV = SIMD4<Float>(repeating: 1.0)
            let c135135 = SIMD4<Float>(repeating: 135_135)
            let c17325 = SIMD4<Float>(repeating: 17_325)
            let c378 = SIMD4<Float>(repeating: 378)
            let c62370 = SIMD4<Float>(repeating: 62_370)
            let c3150 = SIMD4<Float>(repeating: 3_150)
            let c28 = SIMD4<Float>(repeating: 28)

            let simdEnd = frames & ~3
            var i = 0
            while i < simdEnd {
                let x = SIMD4<Float>(samples[i], samples[i + 1], samples[i + 2], samples[i + 3])
                let neg = x .< zeroV
                let a = x.replacing(with: -x, where: neg)
                let over = a .> kneeV
                if any(over) {
                    let rawU = (a - kneeV) * invRoomV
                    let u = rawU.replacing(with: maxUV, where: rawU .> maxUV)
                    let u2 = u * u
                    let num = u * (c135135 + u2 * (c17325 + u2 * (c378 + u2)))
                    let den = c135135 + u2 * (c62370 + u2 * (c3150 + c28 * u2))
                    let ratio = num / den
                    let t = ratio.replacing(with: oneV, where: ratio .> oneV)
                    let y = kneeV + roomV * t
                    let signed = y.replacing(with: -y, where: neg)
                    let out = x.replacing(with: signed, where: over)
                    samples[i] = out[0]
                    samples[i + 1] = out[1]
                    samples[i + 2] = out[2]
                    samples[i + 3] = out[3]
                }
                i += 4
            }
            while i < frames {
                samples[i] = softLimitSample(samples[i])
                i += 1
            }
            return
        }

        var i = 0
        let end = frames * stride
        while i < end {
            samples[i] = softLimitSample(samples[i])
            i += stride
        }
    }

    func setGain(_ value: Float, channel: Int) {
        guard channel >= 0 && channel < Self.maxChannels else { return }
        lock.lock()
        gains[channel] = min(max(value, 0), 1)
        updateCustomGainFlag()
        lock.unlock()
    }

    func resetGains() {
        lock.lock()
        gains.update(repeating: 1, count: Self.maxChannels)
        updateCustomGainFlag()
        lock.unlock()
    }

    var mask: UInt32 {
        get { lock.lock(); defer { lock.unlock() }; return _mask }
        set { lock.lock(); _mask = newValue; lock.unlock() }
    }

    var meteringEnabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _meteringEnabled }
        set { lock.lock(); _meteringEnabled = newValue; lock.unlock() }
    }

    /// Lê e devolve os níveis RMS lineares (0...1) dos primeiros `count` canais.
    func readLevels(count: Int) -> [Float] {
        let n = min(max(count, 0), Self.maxChannels)
        lock.lock()
        defer { lock.unlock() }
        return (0..<n).map { levels[$0] }
    }

    func resetLevels() {
        lock.lock()
        levels.update(repeating: 0, count: Self.maxChannels)
        lock.unlock()
    }
}

enum ChannelMixerTap {
    /// Dados de cada tap. Com "Sem pausa entre faixas" a próxima já tem o tap preparado
    /// enquanto a atual toca: número de canais, rampa e cópia dos controles ficam por tap.
    /// (A rampa no estado compartilhado fazia o prepare da próxima zerar a da atual.)
    private final class TapContext {
        let state: ChannelMuteState
        /// Quando verdadeiro, `prepare` já começa nos ganhos/mudos atuais (sem rampa a partir de 100%).
        let primeOnPrepare: Bool
        /// Daqui para baixo, só lido e escrito na thread de áudio deste tap (prepare e process).
        var channelCount = 0
        /// Formato que o código espera (Float32 PCM). Outro formato passa sem mexer.
        var formatOK = false
        /// Duração fixa da rampa em amostras (derivada de `mSampleRate` em `prepare`).
        var rampFrames = ChannelMuteState.rampFrames(sampleRate: ChannelMuteState.defaultSampleRate)
        var snapshot = ChannelControlSnapshot()
        let targets: UnsafeMutablePointer<Float>
        let applied: UnsafeMutablePointer<Float>
        let rampRemaining: UnsafeMutablePointer<Int>
        let rampTarget: UnsafeMutablePointer<Float>
        let levels: UnsafeMutablePointer<Float>

        init(state: ChannelMuteState, primeOnPrepare: Bool) {
            self.state = state
            self.primeOnPrepare = primeOnPrepare
            let n = ChannelMuteState.maxChannels
            targets = UnsafeMutablePointer<Float>.allocate(capacity: n)
            targets.initialize(repeating: 1, count: n)
            applied = UnsafeMutablePointer<Float>.allocate(capacity: n)
            applied.initialize(repeating: 1, count: n)
            rampRemaining = UnsafeMutablePointer<Int>.allocate(capacity: n)
            rampRemaining.initialize(repeating: 0, count: n)
            rampTarget = UnsafeMutablePointer<Float>.allocate(capacity: n)
            rampTarget.initialize(repeating: 1, count: n)
            levels = UnsafeMutablePointer<Float>.allocate(capacity: n)
            levels.initialize(repeating: 0, count: n)
        }

        deinit {
            targets.deallocate()
            applied.deallocate()
            rampRemaining.deallocate()
            rampTarget.deallocate()
            levels.deallocate()
        }
    }

    static func makeAudioMix(
        for track: AVAssetTrack,
        state: ChannelMuteState,
        primeOnPrepare: Bool = false
    ) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(TapContext(state: state, primeOnPrepare: primeOnPrepare)).toOpaque(),
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<TapContext>.fromOpaque(storage).release()
            },
            prepare: { tap, _, processingFormat in
                let storage = MTAudioProcessingTapGetStorage(tap)
                let context = Unmanaged<TapContext>.fromOpaque(storage).takeUnretainedValue()
                let format = processingFormat.pointee
                context.channelCount = Int(format.mChannelsPerFrame)
                context.formatOK = format.mFormatID == kAudioFormatLinearPCM
                    && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                    && format.mBitsPerChannel == 32
                context.rampFrames = ChannelMuteState.rampFrames(sampleRate: format.mSampleRate)
                context.snapshot = context.state.prepareSnapshot(targets: context.targets)
                for ch in 0..<ChannelMuteState.maxChannels {
                    let initial = context.primeOnPrepare ? context.targets[ch] : 1
                    context.applied[ch] = initial
                    context.rampRemaining[ch] = 0
                    context.rampTarget[ch] = initial
                }
            },
            unprepare: nil,
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap,
                    numberFrames,
                    bufferListInOut,
                    flagsOut,
                    nil,
                    numberFramesOut
                )
                guard status == noErr else { return }

                let storage = MTAudioProcessingTapGetStorage(tap)
                let context = Unmanaged<TapContext>.fromOpaque(storage).takeUnretainedValue()
                guard context.formatOK else { return }
                if let fresh = context.state.trySnapshot(targets: context.targets) {
                    context.snapshot = fresh
                }
                let snap = context.snapshot
                let applied = context.applied
                let rampRemaining = context.rampRemaining
                let rampTarget = context.rampTarget
                let rampFrames = context.rampFrames
                let targets = context.targets
                let levels = context.levels
                // Rampa pendente: ainda terminando a volta a 100% depois de desmutar.
                guard snap.mask != 0 || snap.metering || snap.customGain
                        || ChannelMuteState.hasPendingRamp(applied: applied) else { return }

                // Quadros que vieram de fato (o buffer pode ter espaço sobrando).
                let framesOut = Int(numberFramesOut.pointee)
                var measured = 0

                let buffers = UnsafeMutableAudioBufferListPointer(bufferListInOut)
                if buffers.count > 1 {
                    // Não intercalado: um buffer por canal (formato padrão do tap: Float32)
                    for (ch, buf) in buffers.enumerated() where ch < ChannelMuteState.maxChannels {
                        guard let ptr = buf.mData else { continue }
                        let count = min(Int(buf.mDataByteSize) / MemoryLayout<Float>.size, framesOut)
                        guard count > 0 else { continue }
                        let samples = ptr.assumingMemoryBound(to: Float.self)
                        let target = targets[ch]
                        let needsLimit = ChannelMuteState.shouldSoftLimit(applied: applied[ch], target: target)
                        ChannelMuteState.applyGain(
                            applied: applied,
                            rampRemaining: rampRemaining,
                            rampTarget: rampTarget,
                            rampFrames: rampFrames,
                            channel: ch,
                            target: target,
                            samples: samples,
                            stride: 1,
                            frames: count
                        )
                        if needsLimit { ChannelMuteState.softLimit(samples, stride: 1, frames: count) }
                        if snap.metering {
                            var rms: Float = 0
                            vDSP_rmsqv(samples, 1, &rms, vDSP_Length(count))
                            levels[ch] = rms
                            measured = ch + 1
                        }
                    }
                } else if let buf = buffers.first, let raw = buf.mData {
                    // Intercalado (Float32)
                    let chCount = max(Int(buf.mNumberChannels), context.channelCount)
                    guard chCount > 0 else { return }
                    let floatCount = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                    let samples = raw.assumingMemoryBound(to: Float.self)
                    let frames = min(floatCount / chCount, framesOut)
                    guard frames > 0 else { return }
                    for ch in 0..<min(chCount, ChannelMuteState.maxChannels) {
                        let target = targets[ch]
                        let needsLimit = ChannelMuteState.shouldSoftLimit(applied: applied[ch], target: target)
                        ChannelMuteState.applyGain(
                            applied: applied,
                            rampRemaining: rampRemaining,
                            rampTarget: rampTarget,
                            rampFrames: rampFrames,
                            channel: ch,
                            target: target,
                            samples: samples + ch,
                            stride: chCount,
                            frames: frames
                        )
                        if needsLimit { ChannelMuteState.softLimit(samples + ch, stride: chCount, frames: frames) }
                        if snap.metering {
                            var rms: Float = 0
                            vDSP_rmsqv(samples + ch, vDSP_Stride(chCount), &rms, vDSP_Length(frames))
                            levels[ch] = rms
                            measured = ch + 1
                        }
                    }
                }
                if measured > 0 {
                    context.state.tryPublishLevels(levels, count: measured)
                }
            }
        )

        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        guard err == noErr, let tap else {
            // Criação falhou: devolve a referência guardada do contexto.
            Unmanaged<TapContext>.fromOpaque(callbacks.clientInfo!).release()
            return nil
        }

        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}
