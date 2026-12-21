import AVFoundation
import Foundation
import Observation
import UIKit

extension Notification.Name {
    /// The 7.1.4 area is about to play: the main player pauses.
    static let surround714WillPlay = Notification.Name("Octo.surround714WillPlay")
    /// The main player is about to play: the 7.1.4 area pauses.
    static let mainPlayerWillPlay = Notification.Name("Octo.mainPlayerWillPlay")
}

/// Receives the lock-screen / headphone commands while the 7.1.4 area owns playback.
@MainActor
protocol RemoteCommandTarget: AnyObject {
    func remotePlay()
    func remotePause()
    func remoteToggle()
    func remoteNext()
    func remotePrevious()
    func remoteSeek(to seconds: Double)
}

/// Player of the 7.1.4 area. Independent of AudioPlayerManager, which stays as it was:
/// it uses AVAudioEngine so the 12 channels can be placed around the listener.
@MainActor
@Observable
final class Surround714Player: RemoteCommandTarget, AudioSessionLifecycleParticipant, PlaybackLifecycleClient {
    enum Mode: String, CaseIterable, Identifiable {
        /// The 12 channels placed around the listener by the app's own 3D renderer (headphones).
        case headphones3D
        /// The 12 channels handed to iOS with a 7.1.4 layout; the system downmixes or spatializes.
        case system
        var id: String { rawValue }
        var label: String { self == .headphones3D ? "3D nos fones" : "Sistema" }
    }

    private(set) var current: Surround714Pair?
    private(set) var isPlaying = false {
        didSet { if oldValue != isPlaying { syncMetering() } }
    }
    private(set) var duration: Double = 0
    private(set) var mutedChannels: Set<Int> = []
    private(set) var gains: [Float] = Array(repeating: 1, count: 12)
    /// Predefinição aplicada (some ao mexer num canal à mão).
    private(set) var activePresetID: String?
    /// Esta área é a que toca agora (tocou por último): o mini player do app mostra ela.
    private(set) var isFrontmost = false
    var errorMessage: String?
    var mode: Mode {
        didSet {
            guard mode != oldValue else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: "s714.mode")
            rebuildGraph()
        }
    }
    /// A previous launch died while connecting the 3D renderer: it was switched to "Sistema".
    private(set) var fellBackFrom3D = false

    let clock = PlaybackClock()
    let meter = ChannelMeter()
    let labels = Surround714Pair.channelLabels

    @ObservationIgnored weak var mainPlayer: AudioPlayerManager?
    @ObservationIgnored weak var offline: OfflineManager?

    @ObservationIgnored private var queue: [Surround714Pair] = []
    @ObservationIgnored private var index = 0
    @ObservationIgnored private var soloChannel: Int?
    @ObservationIgnored private var artwork: UIImage?
    @ObservationIgnored private var position: Double = 0
    @ObservationIgnored private var sampleRate: Double?
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var currentReader: Merged714Reader?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var pendingAutoplay = false

    @ObservationIgnored private var engine: AVAudioEngine
    @ObservationIgnored private var playerNode: AVAudioPlayerNode
    @ObservationIgnored private var environment: AVAudioEnvironmentNode
    @ObservationIgnored private var decoder: Surround714Decoder
    @ObservationIgnored private var connectedRate: Double?
    @ObservationIgnored private var connectedMode: Mode?

    @ObservationIgnored private let sessionCoordinator: AudioSessionCoordinator
    @ObservationIgnored private let lifecycle: PlaybackLifecycleCoordinator
    @ObservationIgnored private var meteringClients = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pendingConfigChangeTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var engineConfigObserver: NSObjectProtocol?

    /// Hooks opcionais usados nos testes unitários.
    @ObservationIgnored var engineStarter: ((AVAudioEngine) throws -> Void)?
    @ObservationIgnored var onNowPlayingUpdated: (() -> Void)?
    @ObservationIgnored var onPushGainsForTesting: (() -> Void)?
    var connectedRateForTesting: Double? { connectedRate }
    var hasActiveTimerForTesting: Bool { timer != nil }
    var isMeteringActiveForTesting: Bool { shouldMeter }
    var audioEngineObjectIDForTesting: ObjectIdentifier { ObjectIdentifier(engine) }
    var decoderForTesting: Surround714Decoder { decoder }
    #if DEBUG
    var positionForTesting: Double { position }
    var currentIndexForTesting: Int { index }

    func setPositionForTesting(_ seconds: Double) {
        position = seconds
        clock.update(seconds)
    }

    func setQueueForTesting(_ pairs: [Surround714Pair], index: Int) {
        queue = pairs
        self.index = index
        if pairs.indices.contains(index) {
            current = pairs[index]
        }
    }

    func refreshNowPlayingForTesting() {
        updateNowPlaying()
    }
    #endif

    private static let crashFlagKey = "s714.connecting3D"

    init(
        sessionCoordinator: AudioSessionCoordinator = .shared,
        lifecycle: PlaybackLifecycleCoordinator = .shared
    ) {
        self.sessionCoordinator = sessionCoordinator
        self.lifecycle = lifecycle
        var initialMode = Mode(rawValue: UserDefaults.standard.string(forKey: "s714.mode") ?? "") ?? .headphones3D
        var fellBack = false
        if UserDefaults.standard.bool(forKey: Self.crashFlagKey) {
            // A última tentativa de conectar o renderizador 3D travou o app: volta para "Sistema".
            UserDefaults.standard.set(false, forKey: Self.crashFlagKey)
            UserDefaults.standard.set(Mode.system.rawValue, forKey: "s714.mode")
            initialMode = .system
            fellBack = true
        }
        mode = initialMode
        fellBackFrom3D = fellBack
        let initialEngine = AVAudioEngine()
        let initialPlayerNode = AVAudioPlayerNode()
        let initialEnvironment = AVAudioEnvironmentNode()
        engine = initialEngine
        playerNode = initialPlayerNode
        environment = initialEnvironment
        decoder = Surround714Decoder(playerNode: initialPlayerNode)
        attachAndBindCurrentGraph()
        observe()
        lifecycle.register(self)
    }

    deinit {
        loadTask?.cancel()
        pendingConfigChangeTask?.cancel()
        timer?.invalidate()
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
        if let engineConfigObserver {
            center.removeObserver(engineConfigObserver)
        }
    }

    // MARK: - Playback

    func play(_ pair: Surround714Pair, in list: [Surround714Pair]) {
        queue = list.contains(pair) ? list : [pair]
        index = queue.firstIndex(of: pair) ?? 0
        load(queue[index], autoplay: true)
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard let pair = current else { return }
        if loadTask != nil {
            pendingAutoplay = true
            return
        }
        if sampleRate == nil {
            load(pair, autoplay: true)
            return
        }
        // Assume a posse antes de notificar os outros players para evitar desativação
        // indevida da sessão durante a transição entre players internos.
        sessionCoordinator.setActiveOwner(self)
        NotificationCenter.default.post(name: .surround714WillPlay, object: nil)
        mainPlayer?.remoteOverride = self
        isFrontmost = true
        if let mainPlayer {
            mainPlayer.ensureAudioSessionActive()
        } else {
            try? sessionCoordinator.activateForPlayback()
        }
        let restartFromZero = duration > 0 && position >= duration - 0.3
        if restartFromZero { position = 0 }
        let needsReconnect = (connectedRate != sampleRate || connectedMode != mode)
        guard prepareGraph(autoplay: needsReconnect) else { return }
        if !needsReconnect {
            if restartFromZero {
                decoder.start(at: 0, play: true)
            } else {
                decoder.resume()
            }
        }
        isPlaying = true
        startTimer()
        updateNowPlaying()
    }

    func pause() {
        performPause(scheduleSessionDeactivation: true)
    }

    private func performPause(scheduleSessionDeactivation: Bool) {
        cancelPendingConfigChange()
        updateClock()
        pendingAutoplay = false
        decoder.pause()
        // Um engine rodando toca silêncio para sempre: o iOS nunca suspenderia o app em
        // segundo plano (bateria). Pausar mantém os buffers na fila; resume() retoma.
        if engine.isRunning { engine.pause() }
        isPlaying = false
        stopTimer()
        meter.reset()
        updateNowPlaying()
        if scheduleSessionDeactivation {
            sessionCoordinator.scheduleDeactivation(for: self)
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count {
            index += 1
            let shouldAutoplay = isPlaying || pendingAutoplay
            load(queue[index], autoplay: shouldAutoplay)
        } else {
            performPause(scheduleSessionDeactivation: false)
            seek(to: 0)
            sessionCoordinator.deactivateImmediately(for: self)
        }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if livePosition() > 3 || index == 0 {
            seek(to: 0)
        } else {
            index -= 1
            let shouldAutoplay = isPlaying || pendingAutoplay
            load(queue[index], autoplay: shouldAutoplay)
        }
    }

    func seek(to seconds: Double) {
        guard let rate = sampleRate else { return }
        cancelPendingConfigChange()
        position = max(0, min(seconds, duration))
        clock.update(position)
        if isPlaying {
            let needsReconnect = (connectedRate != rate || connectedMode != mode)
            guard prepareGraph(autoplay: needsReconnect) else { return }
            if !needsReconnect {
                decoder.start(at: AVAudioFramePosition(position * rate), play: true)
            }
        } else {
            decoder.start(at: AVAudioFramePosition(position * rate), play: false)
        }
        updateNowPlaying()
    }

    func skip(by seconds: Double) {
        seek(to: livePosition() + seconds)
    }

    /// O par vai ser apagado: para se estiver carregado e remove da fila.
    func forget(_ pair: Surround714Pair) {
        // Por id dos arquivos: depois de reler a biblioteca o mesmo par deixa de ser `==`
        // (tags/capa mudam) e os arquivos podiam ser apagados tocando.
        if pair.isSame(as: current) {
            cancelPendingConfigChange()
            loadGeneration += 1
            loadTask?.cancel()
            loadTask = nil
            pendingAutoplay = false
            if isPlaying { performPause(scheduleSessionDeactivation: false) }
            decoder.unload()
            if engine.isRunning { engine.pause() }
            currentReader = nil
            current = nil
            sampleRate = nil
            duration = 0
            position = 0
            clock.update(0)
            isFrontmost = false
            // Nothing left here: the lock screen goes back to the main player.
            NowPlayingCenterHelper.clearIfOwned(by: self, mainPlayer: mainPlayer)
            sessionCoordinator.relinquishOwnership(for: self)
        }
        if let i = queue.firstIndex(where: { $0.isSame(as: pair) }) {
            queue.remove(at: i)
            if i < index || index >= queue.count { index = max(0, index - 1) }
        }
    }

    /// Every local file is about to be deleted ("Apagar todas as músicas locais").
    func forgetAll() {
        if let current {
            forget(current)
        } else {
            sessionCoordinator.relinquishOwnership(for: self)
        }
        queue.removeAll()
        index = 0
    }

    // MARK: - Mixer (same gestures as the main Palco)

    func toggleMute(channel: Int) {
        activePresetID = nil
        soloChannel = nil
        if mutedChannels.contains(channel) { mutedChannels.remove(channel) } else { mutedChannels.insert(channel) }
        pushGains()
    }

    func solo(channel: Int) {
        activePresetID = nil
        if soloChannel == channel {
            soloChannel = nil
            mutedChannels.removeAll()
        } else {
            soloChannel = channel
            mutedChannels = Set(labels.indices.filter { $0 != channel })
        }
        pushGains()
    }

    func setGain(_ gain: Float, channel: Int) {
        guard gains.indices.contains(channel) else { return }
        activePresetID = nil
        gains[channel] = gain
        pushGains()
    }

    func resetMixer() {
        activePresetID = nil
        soloChannel = nil
        mutedChannels.removeAll()
        gains = Array(repeating: 1, count: 12)
        pushGains()
    }

    /// Predefinição do mixer (mesmos nomes de canal do player principal).
    func applyPreset(_ preset: ChannelPreset) {
        soloChannel = nil
        let mix = preset.apply(to: labels)
        mutedChannels = mix.muted
        gains = labels.indices.map { mix.gains[$0] ?? 1 }
        activePresetID = preset.id
        pushGains()
    }

    var isMixerTouched: Bool { !mutedChannels.isEmpty || gains.contains { $0 != 1 } }

    private func pushGains() {
        // Mesmo reforço de volume do player principal (Mixer → Reforço de volume).
        let boost = AudioPlayerManager.boostGain(db: UserDefaults.standard.integer(forKey: "volumeBoostDB"))
        var g = gains.map { $0 * boost }
        for c in mutedChannels { g[c] = 0 }
        decoder.setGains(g)
        onPushGainsForTesting?()
    }

    // MARK: - Medidor por canal

    /// Chame quando o painel Palco ficar visível e `endMetering()` ao sair dele.
    func beginMetering() {
        meteringClients += 1
        syncMetering()
    }

    func endMetering() {
        meteringClients = max(0, meteringClients - 1)
        syncMetering()
    }

    private var shouldMeter: Bool {
        meteringClients > 0 && isPlaying && lifecycle.isForeground
    }

    private func syncMetering() {
        let active = shouldMeter
        decoder.setMeteringEnabled(active)
        if !active {
            meter.reset()
        }
    }

    // MARK: - RemoteCommandTarget

    func remotePlay() { if !isPlaying { resume() } }
    func remotePause() { if isPlaying { pause() } }
    func remoteToggle() { togglePlayPause() }
    func remoteNext() { next() }
    func remotePrevious() { previous() }
    func remoteSeek(to seconds: Double) { seek(to: seconds) }

    // MARK: - Loading

    private func load(_ pair: Surround714Pair, autoplay: Bool) {
        loadGeneration += 1
        let generation = loadGeneration
        loadTask?.cancel()
        loadTask = nil
        pendingAutoplay = autoplay
        errorMessage = nil

        decoder.stop()
        if engine.isRunning { engine.pause() }
        isPlaying = false
        stopTimer()
        meter.reset()
        currentReader = nil
        sampleRate = nil
        current = pair
        artwork = offline?.artworkImage(for: pair.base.artworkFilename)
        duration = 0
        position = 0
        clock.update(0)

        guard let offline else { return }
        guard let baseURL = offline.localURL(for: pair.base) else {
            failLoading(pair, Surround714Error.missingFile(pair.base.name).localizedDescription)
            return
        }
        guard let heightsURL = offline.localURL(for: pair.heights) else {
            failLoading(pair, Surround714Error.missingFile(pair.heights.name).localizedDescription)
            return
        }

        let chunk = Surround714Decoder.chunk
        // Abre os dois FLACs fora da @MainActor para não travar a interface ao trocar de faixa.
        loadTask = Task { [weak self] in
            let result: Result<Merged714Reader, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try Merged714Reader(base: baseURL, heights: heightsURL, chunk: chunk))
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self, self.loadGeneration == generation, !Task.isCancelled else { return }
            self.loadTask = nil

            switch result {
            case .failure(let error):
                self.failLoading(pair, "Não foi possível abrir o par: \(error.localizedDescription)")
            case .success(let reader):
                let shouldPlay = self.pendingAutoplay
                self.pendingAutoplay = false
                self.finishLoading(pair, reader: reader, autoplay: shouldPlay)
            }
        }
    }

    /// Conclui o carregamento na `@MainActor` depois que o `Merged714Reader` foi aberto em segundo plano.
    func finishLoading(_ pair: Surround714Pair, reader: Merged714Reader, autoplay: Bool) {
        guard reader.sampleRate.isFinite, reader.sampleRate > 0 else {
            failLoading(pair, Surround714Error.badFile("Taxa de amostragem inválida no arquivo.").localizedDescription)
            return
        }
        currentReader = reader
        decoder.setReader(reader)
        pushGains()
        current = pair
        artwork = offline?.artworkImage(for: pair.base.artworkFilename)
        sampleRate = reader.sampleRate
        duration = Double(reader.length) / reader.sampleRate
        position = 0
        clock.update(0)
        meter.reset()

        if autoplay {
            isPlaying = false // resume() liga de novo depois que o grafo estiver pronto
            resume()
        } else {
            updateNowPlaying()
        }
    }

    /// O par não pôde ser aberto: para em vez de parecer que continua tocando
    /// (o nó da faixa anterior ficaria "tocando" silêncio). Play tenta abrir o par novamente.
    private func failLoading(_ pair: Surround714Pair, _ message: String) {
        cancelPendingConfigChange()
        pendingAutoplay = false
        currentReader = nil
        decoder.unload()
        if engine.isRunning { engine.pause() }
        isPlaying = false
        stopTimer()
        meter.reset()
        current = pair
        artwork = offline?.artworkImage(for: pair.base.artworkFilename)
        sampleRate = nil
        duration = 0
        position = 0
        clock.update(0)
        errorMessage = message
        updateNowPlaying()
        sessionCoordinator.deactivateImmediately(for: self)
    }

    // MARK: - Graph

    private func attachAndBindCurrentGraph() {
        engine.attach(playerNode)
        engine.attach(environment)

        let activeDecoder = decoder
        activeDecoder.setMeteringEnabled(shouldMeter)
        activeDecoder.onLevels = { [weak self] levels in
            Task { @MainActor in
                guard let self, self.decoder === activeDecoder, self.shouldMeter else { return }
                self.meter.update(levels)
            }
        }
        activeDecoder.onFinished = { [weak self] gen in
            Task { @MainActor in
                // Ignora término antigo (após seek, troca de faixa ou reset do grafo).
                guard let self, self.decoder === activeDecoder, activeDecoder.isCurrent(gen) else { return }
                self.trackFinished()
            }
        }
        activeDecoder.onError = { [weak self] message in
            Task { @MainActor in
                guard let self, self.decoder === activeDecoder else { return }
                self.errorMessage = message
                if self.isPlaying { self.pause() }
            }
        }

        if let engineConfigObserver {
            NotificationCenter.default.removeObserver(engineConfigObserver)
            self.engineConfigObserver = nil
        }
        engineConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // A saída mudou (ex.: AirPods conectados ou removidos): adia brevemente para dar
                // tempo de `.oldDeviceUnavailable` ou `.interruption (.began)` pausar antes de religar.
                self?.scheduleConfigChangeRebuild()
            }
        }
    }

    private func scheduleConfigChangeRebuild() {
        pendingConfigChangeTask?.cancel()
        connectedRate = nil
        guard isPlaying, current != nil, sampleRate != nil else { return }
        pendingConfigChangeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.pendingConfigChangeTask = nil
            guard self.isPlaying else { return }
            self.rebuildGraph()
        }
    }

    private func cancelPendingConfigChange() {
        pendingConfigChangeTask?.cancel()
        pendingConfigChangeTask = nil
    }

    /// Descarta engine/nós antigos após reset de serviços de mídia do iOS e cria um grafo novo.
    func handleMediaServicesReset() {
        cancelPendingConfigChange()
        updateClock()
        pendingAutoplay = false
        resumeAfterInterruption = false
        decoder.onLevels = nil
        decoder.onFinished = nil
        decoder.onError = nil
        decoder.stop()
        if engine.isRunning { engine.stop() }
        isPlaying = false
        stopTimer()
        meter.reset()
        connectedRate = nil
        connectedMode = nil

        engine = AVAudioEngine()
        playerNode = AVAudioPlayerNode()
        environment = AVAudioEnvironmentNode()
        decoder = Surround714Decoder(playerNode: playerNode)
        attachAndBindCurrentGraph()

        if let currentReader {
            decoder.setReader(currentReader)
            pushGains()
        }
        updateNowPlaying()
    }

    private func startEngine() throws {
        if let engineStarter {
            try engineStarter(engine)
        } else {
            try engine.start()
        }
    }

    private func rollbackFailedStart() {
        decoder.stop()
        connectedRate = nil
        isPlaying = false
        stopTimer()
        meter.reset()
        updateNowPlaying()
    }

    /// Conecta o grafo para o modo e a taxa atuais (somente quando mudaram) e inicia o engine antes de agendar buffers.
    @discardableResult
    private func prepareGraph(autoplay: Bool = false) -> Bool {
        guard let rate = sampleRate else { return false }
        let needsReconnect = (connectedRate != rate || connectedMode != mode)
        if needsReconnect {
            decoder.stop()
            engine.stop()
            engine.disconnectNodeOutput(playerNode)
            engine.disconnectNodeOutput(environment)

            guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Atmos_7_1_4) else {
                errorMessage = "O layout 7.1.4 não está disponível neste iOS."
                rollbackFailedStart()
                return false
            }
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
            decoder.setFormat(format)

            switch mode {
            case .headphones3D:
                // Se conectar travar o app, na próxima abertura volta para "Sistema".
                UserDefaults.standard.set(true, forKey: Self.crashFlagKey)
                playerNode.renderingAlgorithm = .auto
                playerNode.sourceMode = .ambienceBed
                environment.outputType = .headphones
                environment.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
                engine.connect(playerNode, to: environment, format: format)
                engine.connect(environment, to: engine.mainMixerNode, format: nil)
                UserDefaults.standard.set(false, forKey: Self.crashFlagKey)
            case .system:
                engine.connect(playerNode, to: engine.mainMixerNode, format: format)
            }
            engine.prepare()
            connectedRate = rate
            connectedMode = mode
        }

        if !engine.isRunning {
            do {
                try startEngine()
            } catch {
                errorMessage = "Não foi possível iniciar o áudio: \(error.localizedDescription)"
                rollbackFailedStart()
                return false
            }
        }

        if needsReconnect {
            // O engine já está ativo: agenda e (se pedido) inicia a partir da posição salva.
            decoder.start(at: AVAudioFramePosition(position * rate), play: autoplay)
        }
        return true
    }

    /// Modo ou dispositivo de saída mudou: reconecta e continua de onde estava em um único `decoder.start`.
    func rebuildGraph() {
        guard current != nil, sampleRate != nil else { return }
        updateClock()
        let wasPlaying = isPlaying
        connectedRate = nil
        if wasPlaying {
            _ = prepareGraph(autoplay: true)
        }
    }

    private func trackFinished() {
        // Pausado e arrastado até o fim (slider): fica lá; play recomeça a faixa.
        guard isPlaying else {
            position = duration
            clock.update(duration)
            return
        }
        if index + 1 < queue.count {
            index += 1
            load(queue[index], autoplay: true)
        } else {
            isPlaying = false
            pendingAutoplay = false
            decoder.pause()
            if engine.isRunning { engine.pause() }
            stopTimer()
            position = duration
            clock.update(duration)
            meter.reset()
            updateNowPlaying()
            sessionCoordinator.deactivateImmediately(for: self)
        }
    }

    #if DEBUG
    func simulateTrackFinishedForTesting() {
        trackFinished()
    }
    #endif

    // MARK: - Clock / now playing

    private func startTimer() {
        guard isPlaying, lifecycle.isForeground else {
            stopTimer()
            return
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateClock() }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - PlaybackLifecycleClient

    var isPlaybackActiveForLifecycle: Bool {
        isPlaying || pendingAutoplay || loadTask != nil
    }

    func handleAppDidEnterBackground() {
        stopTimer()
        syncMetering()
    }

    func handleAppWillEnterForeground() {
        updateClock()
        if isPlaying {
            startTimer()
        }
        syncMetering()
    }

    // MARK: - AudioSessionLifecycleParticipant

    // Interrupções, mudanças de rota e resets do servidor de mídia já são observados diretamente
    // em `observe()` para limpar `connectedRate` mesmo quando este player não é o dono ativo.
    func audioSessionInterruptionDidBegin() {}
    func audioSessionInterruptionDidEnd(shouldResume: Bool) {}
    func audioSessionRouteDidChange(reason: AVAudioSession.RouteChangeReason?) {}
    func audioSessionMediaServicesWereReset() {}

    func audioSessionSecondaryAudioHintDidChange(shouldSilence: Bool) {
        if shouldSilence, isPlaying {
            pause()
        }
    }

    /// Retorna a posição atualizada a partir do `decoder` (em segundo plano o timer periódico
    /// fica suspenso, mantendo `position` congelada até ser sincronizada sob demanda).
    func livePosition() -> Double {
        updateClock()
        return position
    }

    private func updateClock() {
        guard isPlaying, let rate = sampleRate, let frame = decoder.currentFrame() else { return }
        let seconds = Double(frame) / rate
        if seconds.isFinite, seconds >= 0 {
            position = min(seconds, duration)
            clock.update(position)
        }
    }

    private func updateNowPlaying() {
        onNowPlayingUpdated?()
        // Somente enquanto esta área controla a tela bloqueada: quando o player principal assume,
        // esta área pausa DEPOIS dele e acabaria recolocando a própria faixa na tela bloqueada.
        guard let pair = current, mainPlayer?.remoteOverride === self else { return }
        NowPlayingCenterHelper.publish(
            title: pair.title,
            artist: pair.artist,
            album: pair.album.isEmpty ? "7.1.4" : pair.album,
            elapsed: livePosition(),
            duration: duration,
            isPlaying: isPlaying,
            artwork: artwork
        )
    }

    // MARK: - System events

    private func observe() {
        let center = NotificationCenter.default
        // O reforço de volume mudou no Mixer: vale aqui também, sem reagir a chaves não relacionadas.
        observers.append(center.addObserver(forName: .volumeBoostDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pushGains()
            }
        })
        // O player principal ou o de stems vai tocar: este pausa e devolve a tela bloqueada.
        for name in [Notification.Name.mainPlayerWillPlay, .stemsWillPlay] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.pendingAutoplay = false
                    if self.isPlaying { self.performPause(scheduleSessionDeactivation: false) }
                    if self.mainPlayer?.remoteOverride === self { self.mainPlayer?.remoteOverride = nil }
                    self.sessionCoordinator.relinquishOwnership(for: self)
                    self.isFrontmost = false
                }
            })
        }
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self else { return }
                if type == .began {
                    // O sistema parou o engine: limpa connectedRate mesmo pausado ou quando outro
                    // player está com remoteOverride, para reconectar limpo na próxima reprodução.
                    self.cancelPendingConfigChange()
                    self.connectedRate = nil
                    guard self.mainPlayer?.remoteOverride === self else { return }
                    if self.isPlaying {
                        self.performPause(scheduleSessionDeactivation: false)
                        self.resumeAfterInterruption = true
                    }
                } else {
                    guard self.mainPlayer?.remoteOverride === self else { return }
                    if self.resumeAfterInterruption {
                        self.resumeAfterInterruption = false
                        if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
                            self.resume()
                        } else {
                            self.sessionCoordinator.scheduleDeactivation(for: self)
                        }
                    }
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor in
                // Fone desconectado / AirPods removidos: cancela qualquer rebuild pendente e pausa.
                guard let self else { return }
                self.cancelPendingConfigChange()
                if self.isPlaying { self.pause() }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                // O servidor de mídia do iOS reiniciou: recria engine, nós e decoder para retomar depois.
                self?.handleMediaServicesReset()
            }
        })
    }
}
