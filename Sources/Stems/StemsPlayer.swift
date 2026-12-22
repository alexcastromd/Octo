import AVFoundation
import Foundation
import Observation
import UIKit

/// Player das músicas em stems. Separado do AudioPlayerManager (como o do 7.1.4): lá cada
/// item tem uma faixa de áudio e o tap do Palco; aqui o arquivo tem uma faixa por stem, todas
/// postas numa AVMutableComposition e tocadas juntas, com o volume de cada uma no AVAudioMix.
/// Assim a sincronia é a do próprio arquivo e avançar/voltar não desalinha nada.
@MainActor
@Observable
final class StemsPlayer: PlaybackEngine, AudioSessionLifecycleParticipant, PlaybackLifecycleClient {
    /// Pacote atômico de tudo que pertence a uma música em stems pronta para tocar.
    struct LoadedStems {
        let track: StemsTrack
        let manifest: StemsManifest
        let compositionTracks: [Int: AVMutableCompositionTrack]
        let duration: Double
        let item: AVPlayerItem
        let warning: String?

        init(
            track: StemsTrack,
            manifest: StemsManifest,
            compositionTracks: [Int: AVMutableCompositionTrack],
            duration: Double,
            item: AVPlayerItem,
            warning: String? = nil
        ) {
            self.track = track
            self.manifest = manifest
            self.compositionTracks = compositionTracks
            self.duration = duration
            self.item = item
            self.warning = warning
        }
    }

    /// Ciclo de vida explícito do carregamento: evita item, manifesto ou faixas antigas
    /// ficarem ativos enquanto outra música ainda está sendo aberta.
    enum LoadState {
        case idle
        case loading(StemsTrack)
        case ready(LoadedStems)
        case failed(StemsTrack, String)
    }

    typealias AssetLoader = @MainActor (StemsTrack) async throws -> LoadedStems
    typealias SeekHandler = @MainActor (CMTime, CMTime, CMTime, @escaping (Bool) -> Void) -> Void
    static let maxChaseSeekRetries = 3

    private enum LoadError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self {
            case .message(let text): return text
            }
        }
    }

    private(set) var loadState: LoadState = .idle
    private(set) var isPlaying = false
    /// Mistura da música atual (lembrada por música).
    private(set) var mix = StemsMix()
    /// Esta área é a que toca agora (tocou por último): o mini player mostra ela.
    private(set) var isFrontmost = false

    var current: StemsTrack? {
        switch loadState {
        case .idle: return nil
        case .loading(let track): return track
        case .ready(let loaded): return loaded.track
        case .failed(let track, _): return track
        }
    }

    var manifest: StemsManifest? {
        if case .ready(let loaded) = loadState { return loaded.manifest }
        return nil
    }

    var isLoading: Bool {
        if case .loading = loadState { return true }
        return false
    }

    var isReady: Bool {
        if case .ready = loadState { return true }
        return false
    }

    var duration: Double {
        if case .ready(let loaded) = loadState { return loaded.duration }
        return 0
    }

    var errorMessage: String? {
        if case .failed(_, let message) = loadState { return message }
        return nil
    }

    var warningMessage: String? {
        if case .ready(let loaded) = loadState { return loaded.warning }
        return nil
    }

    var hasPlayerItem: Bool { player.currentItem != nil }
    var isSeekInProgressForTesting: Bool { isSeekInProgress }
    var hasChaseTimeForTesting: Bool { chaseTime.isValid }

    let clock = PlaybackClock()

    /// Player principal: dá acesso ao `router` (quem tem a vez) e à sessão de áudio.
    @ObservationIgnored weak var mainPlayer: AudioPlayerManager? {
        didSet { mainPlayer?.router.register(self) }
    }
    @ObservationIgnored weak var offline: OfflineManager?

    @ObservationIgnored private var queue: [StemsTrack] = []
    @ObservationIgnored private var index = 0
    /// Capa da faixa aberta: a mesma na tela cheia, no mini player e na tela bloqueada.
    var artwork: UIImage? { cover.image }
    @ObservationIgnored private let cover = StudioArtwork()
    @ObservationIgnored nonisolated(unsafe) private var player: AVPlayer
    @ObservationIgnored private let sessionCoordinator: AudioSessionCoordinator
    @ObservationIgnored nonisolated(unsafe) private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var customAssetLoader: AssetLoader?
    /// Controle de seek em andamento (padrão "chase"): evita empilhar vários seeks
    /// simultâneos em 20–30 faixas AAC e impede o relógio de voltar para a posição antiga.
    @ObservationIgnored private var isSeekInProgress = false
    @ObservationIgnored private var isRestartSeekInProgress = false
    @ObservationIgnored private var chaseTime: CMTime = .invalid
    @ObservationIgnored private var seekGeneration = 0
    @ObservationIgnored private var chaseSeekRetries = 0
    /// Incrementado a cada troca ou limpeza de item para descartar callbacks obsoletos.
    @ObservationIgnored private var loadGeneration = 0
    /// Preserva a intenção de tocar automaticamente durante `.loading` ao pular faixas rápido.
    @ObservationIgnored private var pendingAutoplay = false
    @ObservationIgnored var seekHandlerForTesting: SeekHandler?
    @ObservationIgnored var onPlayForTesting: (() -> Void)?
    @ObservationIgnored var currentTimeForTesting: (() -> Double)?
    /// Limita reconstruções do AVMutableAudioMix durante arrasto contínuo (~30 Hz).
    private static let mixApplyInterval: TimeInterval = 1.0 / 30.0
    /// Ganhos transitórios durante o arrasto dos sliders: atualizam o áudio sem mutar `mix`
    /// (@Observable), evitando redesenhar todas as linhas a cada frame de toque.
    @ObservationIgnored private var liveGroupGains: [String: Float] = [:]
    @ObservationIgnored private var liveStemGains: [String: Float] = [:]
    @ObservationIgnored private var mixDirty = false
    @ObservationIgnored private var audioMixPending = false
    @ObservationIgnored private var lastAudioMixApplyTime: TimeInterval = 0
    @ObservationIgnored nonisolated(unsafe) private var pendingAudioMixTask: Task<Void, Never>?
    @ObservationIgnored private let lifecycle: PlaybackLifecycleCoordinator
    @ObservationIgnored nonisolated(unsafe) private var timeObserver: Any?
    @ObservationIgnored nonisolated(unsafe) private var timeControlObservation: NSKeyValueObservation?
    @ObservationIgnored nonisolated(unsafe) private var itemStatusObservation: NSKeyValueObservation?
    @ObservationIgnored nonisolated(unsafe) private var endObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var failObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var reloadingAfterReset = false
    @ObservationIgnored private var pendingAutoplayAfterReset = false

    init(
        player: AVPlayer = AVPlayer(),
        sessionCoordinator: AudioSessionCoordinator = .shared,
        lifecycle: PlaybackLifecycleCoordinator = .shared,
        assetLoader: AssetLoader? = nil
    ) {
        self.player = player
        self.sessionCoordinator = sessionCoordinator
        self.lifecycle = lifecycle
        self.customAssetLoader = assetLoader
        // Com ~20–30 faixas AAC tocando juntas na AVMutableComposition, deixar o AVPlayer
        // aguardar o buffer dos decodificadores evita engasgos no início e logo após arrastar.
        player.automaticallyWaitsToMinimizeStalling = true
        sessionCoordinator.register(self)
        lifecycle.register(self)
        observeTimeControlStatus()
        observe()
    }

    private func observeTimeControlStatus() {
        timeControlObservation?.invalidate()
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                self?.updateNowPlaying()
            }
        }
    }

    private func attachTimeObserver() {
        guard lifecycle.isForeground, player.currentItem != nil, timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, !self.isSeekInProgress, time.seconds.isFinite else { return }
                self.clock.update(time.seconds)
            }
        }
    }

    private func detachTimeObserver() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
    }

    private func syncClockFromPlayer() {
        guard !isSeekInProgress, player.currentItem != nil else { return }
        let secs = player.currentTime().seconds
        if secs.isFinite && secs >= 0 {
            clock.update(secs)
        }
    }

    // MARK: - PlaybackLifecycleClient

    func handleAppDidEnterBackground() {
        detachTimeObserver()
    }

    func handleAppWillEnterForeground() {
        syncClockFromPlayer()
        attachTimeObserver()
    }

    deinit {
        loadTask?.cancel()
        pendingAudioMixTask?.cancel()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        timeControlObservation?.invalidate()
        itemStatusObservation?.invalidate()
        let center = NotificationCenter.default
        if let endObserver {
            center.removeObserver(endObserver)
        }
        if let failObserver {
            center.removeObserver(failObserver)
        }
        for observer in observers {
            center.removeObserver(observer)
        }
    }

    var position: Double {
        if isSeekInProgress, chaseTime.isValid, chaseTime.seconds.isFinite {
            return chaseTime.seconds
        }
        let seconds = currentPlayerSeconds()
        return seconds.isFinite ? seconds : 0
    }

    // MARK: - Reprodução

    func play(_ track: StemsTrack, in list: [StemsTrack]) {
        queue = list.contains(where: { $0.isSame(as: track) }) ? list : [track]
        index = queue.firstIndex(where: { $0.isSame(as: track) }) ?? 0
        startLoad(queue[index], autoplay: true)
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        if reloadingAfterReset, case .loading = loadState {
            pendingAutoplayAfterReset = true
            return
        }
        guard case .ready(let loaded) = loadState else { return }
        resumeAfterInterruption = false
        takeOverPlayback()
        if !lifecycle.isForeground { syncClockFromPlayer() }
        if isRestartSeekInProgress || (loaded.duration > 0 && position >= loaded.duration - 0.3) {
            // Reinício perto do fim: só inicia o AVPlayer depois que o seek exato para 0 concluir.
            cancelPendingSeek()
            isPlaying = true
            isRestartSeekInProgress = true
            isSeekInProgress = true
            chaseTime = .zero
            clock.update(0)
            updateNowPlaying(elapsed: 0)

            let seekGen = seekGeneration
            let loadGen = loadGeneration
            let item = loaded.item
            performSeek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                Task { @MainActor in
                    guard let self else { return }
                    guard seekGen == self.seekGeneration,
                          loadGen == self.loadGeneration,
                          case .ready(let currentLoaded) = self.loadState,
                          currentLoaded.item === item,
                          self.player.currentItem === item else {
                        return
                    }
                    self.isRestartSeekInProgress = false
                    self.isSeekInProgress = false
                    self.chaseTime = .invalid
                    let landed = self.currentPlayerSeconds()
                    if landed.isFinite {
                        self.clock.update(landed)
                    }
                    guard finished, self.isPlaying else {
                        if !finished {
                            self.isPlaying = false
                        }
                        self.updateNowPlaying()
                        return
                    }
                    self.performPlay()
                    self.updateNowPlaying()
                }
            }
            return
        }
        performPlay()
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        commitMix()
        resumeAfterInterruption = false
        if !lifecycle.isForeground { syncClockFromPlayer() }
        pendingAutoplay = false
        player.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count {
            let autoplay = isPlaying || (isLoading && pendingAutoplay)
            index += 1
            startLoad(queue[index], autoplay: autoplay)
        } else {
            pause()
            seek(to: 0)
        }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if position > 3 || index == 0 {
            seek(to: 0)
        } else {
            let autoplay = isPlaying || (isLoading && pendingAutoplay)
            index -= 1
            startLoad(queue[index], autoplay: autoplay)
        }
    }

    func seek(to seconds: Double) {
        guard case .ready(let loaded) = loadState else { return }
        if isRestartSeekInProgress {
            // Um seek manual cancela o reinício pendente para impedir play() atrasado.
            cancelPendingSeek()
        }
        let target = max(0, min(seconds, loaded.duration))
        clock.update(target)
        updateNowPlaying(elapsed: target)
        guard player.currentItem != nil else { return }
        chaseTime = CMTime(seconds: target, preferredTimescale: 600)
        if !isSeekInProgress {
            chaseSeekRetries = 0
            trySeekToChaseTime()
        }
    }

    private func trySeekToChaseTime() {
        guard chaseTime.isValid, player.currentItem != nil else {
            isSeekInProgress = false
            chaseTime = .invalid
            chaseSeekRetries = 0
            return
        }
        let target = chaseTime
        let generation = seekGeneration
        let loadGen = loadGeneration
        isSeekInProgress = true
        // Tolerância de 50 ms (~2 frames AAC): evita decodificação exata por amostra em
        // todas as 20–30 faixas ao mesmo tempo, mantendo todas sincronizadas na composição.
        let tolerance = CMTime(seconds: 0.05, preferredTimescale: 600)
        performSeek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
            Task { @MainActor in
                guard let self, generation == self.seekGeneration, loadGen == self.loadGeneration else { return }
                guard self.player.currentItem != nil else {
                    self.isSeekInProgress = false
                    self.chaseTime = .invalid
                    self.chaseSeekRetries = 0
                    return
                }
                if CMTimeCompare(target, self.chaseTime) == 0 {
                    if finished {
                        self.isSeekInProgress = false
                        self.chaseTime = .invalid
                        self.chaseSeekRetries = 0
                        let landed = self.currentPlayerSeconds()
                        if landed.isFinite {
                            self.clock.update(landed)
                        }
                        self.updateNowPlaying()
                    } else if self.chaseSeekRetries < Self.maxChaseSeekRetries {
                        // AVPlayer abortou o seek sem novo alvo: tenta novamente até o limite.
                        self.chaseSeekRetries += 1
                        self.trySeekToChaseTime()
                    } else {
                        self.isSeekInProgress = false
                        self.chaseTime = .invalid
                        self.chaseSeekRetries = 0
                        let landed = self.currentPlayerSeconds()
                        if landed.isFinite {
                            self.clock.update(landed)
                        }
                        self.updateNowPlaying()
                    }
                } else {
                    self.chaseSeekRetries = 0
                    self.trySeekToChaseTime()
                }
            }
        }
    }

    private func cancelPendingSeek() {
        seekGeneration += 1
        isRestartSeekInProgress = false
        isSeekInProgress = false
        chaseTime = .invalid
        chaseSeekRetries = 0
        player.currentItem?.cancelPendingSeeks()
    }

    private func performSeek(
        to target: CMTime,
        toleranceBefore: CMTime,
        toleranceAfter: CMTime,
        completion: @escaping (Bool) -> Void
    ) {
        if let seekHandlerForTesting {
            seekHandlerForTesting(target, toleranceBefore, toleranceAfter, completion)
        } else {
            player.seek(to: target, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter, completionHandler: completion)
        }
    }

    private func performPlay() {
        player.play()
        onPlayForTesting?()
    }

    private func currentPlayerSeconds() -> Double {
        if let currentTimeForTesting {
            return currentTimeForTesting()
        }
        return player.currentTime().seconds
    }

    func skip(by seconds: Double) {
        seek(to: position + seconds)
    }

    /// A música vai ser apagada: cancela qualquer carregamento em curso, limpa o player e sai da fila.
    func forget(_ track: StemsTrack) {
        if track.isSame(as: current) {
            cancelLoad()
            clearLoadedPlayback()
            loadState = .idle
            cover.clear()
            isFrontmost = false
            clearNowPlayingIfOwned()
            sessionCoordinator.relinquishOwnership(for: self)
        }
        if let i = queue.firstIndex(where: { $0.isSame(as: track) }) {
            queue.remove(at: i)
            if i < index || index >= queue.count { index = max(0, index - 1) }
        }
    }

    func forgetAll() {
        cancelLoad()
        if let current {
            forget(current)
        } else {
            clearLoadedPlayback()
            loadState = .idle
            cover.clear()
            isFrontmost = false
        }
        queue.removeAll()
        index = 0
    }

    // MARK: - Mistura (mesmos gestos do Palco: toque tira, segurar deixa só ele)

    func isGroupOn(_ group: StemsManifest.Group) -> Bool {
        if let solo = mix.solo { return solo == group.nome }
        return !mix.muted.contains(group.nome)
    }

    func toggleGroup(_ group: StemsManifest.Group) {
        guard case .ready = loadState else { return }
        // Em solo, tocar em qualquer grupo sai do solo (volta todos), como no Palco.
        if mix.solo != nil {
            mix.solo = nil
            mix.muted.removeAll()
        } else if mix.muted.contains(group.nome) {
            mix.muted.remove(group.nome)
        } else {
            mix.muted.insert(group.nome)
        }
        mixChanged()
    }

    func solo(_ group: StemsManifest.Group) {
        guard case .ready = loadState else { return }
        mix.solo = mix.solo == group.nome ? nil : group.nome
        mixChanged()
    }

    func groupGain(_ group: StemsManifest.Group) -> Float {
        mix.groupGains[group.nome] ?? 1
    }

    /// Prévia de ganho durante o arrasto: atualiza o áudio sem mutar `mix` nem disparar `@Observable`.
    func previewGroupGain(_ value: Float, for group: StemsManifest.Group) {
        guard case .ready = loadState else { return }
        let clamped = Self.normalizedGain(value) ?? 1
        let currentEffective = liveGroupGains[group.nome] ?? groupGain(group)
        guard currentEffective != clamped else { return }
        liveGroupGains[group.nome] = clamped
        scheduleApplyMix()
    }

    func setGroupGain(_ value: Float, for group: StemsManifest.Group, persist: Bool = true) {
        guard case .ready = loadState else { return }
        let hadLiveOverride = liveGroupGains.removeValue(forKey: group.nome) != nil
        let next = Self.normalizedGain(value)
        guard mix.groupGains[group.nome] != next else {
            if hadLiveOverride {
                mixChanged(persist: persist)
            } else if persist {
                commitMix()
            }
            return
        }
        mix.groupGains[group.nome] = next
        mixChanged(persist: persist)
    }

    func stemGain(_ stem: StemsManifest.Stem) -> Float {
        mix.stemGains[stem.id] ?? 1
    }

    /// Prévia de ganho durante o arrasto: atualiza o áudio sem mutar `mix` nem disparar `@Observable`.
    func previewStemGain(_ value: Float, for stem: StemsManifest.Stem) {
        guard case .ready = loadState else { return }
        let clamped = Self.normalizedGain(value) ?? 1
        let currentEffective = liveStemGains[stem.id] ?? stemGain(stem)
        guard currentEffective != clamped else { return }
        liveStemGains[stem.id] = clamped
        scheduleApplyMix()
    }

    func setStemGain(_ value: Float, for stem: StemsManifest.Stem, persist: Bool = true) {
        guard case .ready = loadState else { return }
        let hadLiveOverride = liveStemGains.removeValue(forKey: stem.id) != nil
        let next = Self.normalizedGain(value)
        guard mix.stemGains[stem.id] != next else {
            if hadLiveOverride {
                mixChanged(persist: persist)
            } else if persist {
                commitMix()
            }
            return
        }
        mix.stemGains[stem.id] = next
        mixChanged(persist: persist)
    }

    /// Volta os níveis de um grupo (o próprio e os dos stems) para 100%.
    func resetLevels(of group: StemsManifest.Group) {
        guard case .ready = loadState else { return }
        liveGroupGains.removeValue(forKey: group.nome)
        mix.groupGains[group.nome] = nil
        for stem in group.stems {
            liveStemGains.removeValue(forKey: stem.id)
            mix.stemGains[stem.id] = nil
        }
        mixChanged()
    }

    func resetMix() {
        guard case .ready = loadState else { return }
        liveGroupGains.removeAll()
        liveStemGains.removeAll()
        mix = StemsMix()
        mixChanged()
    }

    /// Aplica qualquer ganho pendente do arrasto e grava a mistura uma vez no disco.
    func commitMix() {
        pendingAudioMixTask?.cancel()
        pendingAudioMixTask = nil
        guard case .ready(let loaded) = loadState else {
            liveGroupGains.removeAll()
            liveStemGains.removeAll()
            audioMixPending = false
            mixDirty = false
            return
        }
        var foldedLiveOverrides = false
        if !liveGroupGains.isEmpty {
            for (groupName, gain) in liveGroupGains {
                let next = Self.normalizedGain(gain)
                if mix.groupGains[groupName] != next {
                    mix.groupGains[groupName] = next
                    mixDirty = true
                }
            }
            liveGroupGains.removeAll()
            foldedLiveOverrides = true
        }
        if !liveStemGains.isEmpty {
            for (stemID, gain) in liveStemGains {
                let next = Self.normalizedGain(gain)
                if mix.stemGains[stemID] != next {
                    mix.stemGains[stemID] = next
                    mixDirty = true
                }
            }
            liveStemGains.removeAll()
            foldedLiveOverrides = true
        }
        if audioMixPending || foldedLiveOverrides {
            applyMix(to: loaded)
        }
        guard mixDirty else { return }
        mixDirty = false
        StemsMixStore.save(mix, for: loaded.track.id)
    }

    var hasEdits: Bool { !mix.isEmpty }

    private static func normalizedGain(_ value: Float) -> Float? {
        let clamped = max(0, min(1, value))
        return clamped >= 0.995 ? nil : clamped
    }

    private func mixChanged(persist: Bool = true) {
        guard case .ready(let loaded) = loadState else { return }
        if persist {
            pendingAudioMixTask?.cancel()
            pendingAudioMixTask = nil
            applyMix(to: loaded)
            mixDirty = false
            StemsMixStore.save(mix, for: loaded.track.id)
        } else {
            // Durante arrasto contínuo: atualiza o áudio com throttling (~30 Hz) e grava ao soltar.
            mixDirty = true
            scheduleApplyMix()
        }
    }

    private func scheduleApplyMix() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastAudioMixApplyTime
        if elapsed >= Self.mixApplyInterval {
            pendingAudioMixTask?.cancel()
            pendingAudioMixTask = nil
            if case .ready(let loaded) = loadState {
                applyMix(to: loaded)
            }
        } else {
            audioMixPending = true
            guard pendingAudioMixTask == nil else { return }
            let remaining = max(0, Self.mixApplyInterval - elapsed)
            pendingAudioMixTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.pendingAudioMixTask = nil
                if self.audioMixPending, case .ready(let loaded) = self.loadState {
                    self.applyMix(to: loaded)
                }
            }
        }
    }

    /// Volume final de cada faixa: grupo ligado × nível do grupo × nível do stem.
    private func applyMix(to loaded: LoadedStems) {
        audioMixPending = false
        lastAudioMixApplyTime = ProcessInfo.processInfo.systemUptime
        let audioMix = AVMutableAudioMix()
        var params: [AVMutableAudioMixInputParameters] = []
        var assignedTrackIDs = Set<CMPersistentTrackID>()
        params.reserveCapacity(loaded.compositionTracks.count)
        assignedTrackIDs.reserveCapacity(loaded.compositionTracks.count)

        for group in loaded.manifest.grupos {
            let effectiveGroupGain = liveGroupGains[group.nome] ?? groupGain(group)
            let groupVolume: Float = isGroupOn(group) ? effectiveGroupGain : 0
            for stem in group.stems {
                guard let track = loaded.compositionTracks[stem.faixa],
                      assignedTrackIDs.insert(track.trackID).inserted else { continue }
                let effectiveStemGain = liveStemGains[stem.id] ?? stemGain(stem)
                let p = AVMutableAudioMixInputParameters(track: track)
                p.setVolume(groupVolume * effectiveStemGain, at: .zero)
                params.append(p)
            }
        }

        // Qualquer faixa de áudio da composição não mapeada pelo manifesto recebe volume 0
        // para não vazar áudio em volume cheio.
        for track in loaded.compositionTracks.values where assignedTrackIDs.insert(track.trackID).inserted {
            let p = AVMutableAudioMixInputParameters(track: track)
            p.setVolume(0, at: .zero)
            params.append(p)
        }
        if let composition = loaded.item.asset as? AVComposition {
            for track in composition.tracks where track.mediaType == .audio && assignedTrackIDs.insert(track.trackID).inserted {
                let p = AVMutableAudioMixInputParameters(track: track)
                p.setVolume(0, at: .zero)
                params.append(p)
            }
        }

        audioMix.inputParameters = params
        loaded.item.audioMix = audioMix
    }

    // MARK: - PlaybackEngine (tela bloqueada, via PlaybackRouter)

    func remotePlay() {
        guard case .ready = loadState else { return }
        if !isPlaying { resume() }
    }

    func remotePause() {
        guard case .ready = loadState else { return }
        if isPlaying { pause() }
    }

    func remoteToggle() {
        guard case .ready = loadState else { return }
        togglePlayPause()
    }

    func remoteNext() { next() }
    func remotePrevious() { previous() }

    func remoteSeek(to seconds: Double) {
        guard case .ready = loadState else { return }
        seek(to: seconds)
    }

    // MARK: - Carregar

    private func cancelLoad() {
        loadTask?.cancel()
        loadTask = nil
        pendingAutoplay = false
    }

    private func clearLoadedPlayback(resetClock: Bool = true) {
        pendingAudioMixTask?.cancel()
        pendingAudioMixTask = nil
        liveGroupGains.removeAll()
        liveStemGains.removeAll()
        audioMixPending = false
        mixDirty = false
        pendingAutoplay = false
        loadGeneration += 1
        resumeAfterInterruption = false
        cancelPendingSeek()
        detachTimeObserver()
        player.pause()
        isPlaying = false
        removeItemObservers()
        player.replaceCurrentItem(with: nil)
        mix = StemsMix()
        if resetClock {
            clock.update(0)
        }
    }

    private func removeItemObservers() {
        let center = NotificationCenter.default
        if let endObserver {
            center.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failObserver {
            center.removeObserver(failObserver)
            self.failObserver = nil
        }
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
    }

    private func startLoad(
        _ track: StemsTrack,
        autoplay: Bool,
        resumeAt: Double? = nil,
        commitCurrentMix: Bool = true
    ) {
        if commitCurrentMix {
            commitMix()
        }
        reloadingAfterReset = (resumeAt != nil)
        pendingAutoplayAfterReset = false
        cancelLoad()
        clearLoadedPlayback(resetClock: resumeAt == nil)
        pendingAutoplay = autoplay
        if let resumeAt, resumeAt > 0 {
            clock.update(resumeAt)
        }
        cover.load(track.item.artworkFilename, from: offline) { [weak self] in self?.updateNowPlaying() }
        loadState = .loading(track)
        loadTask = Task { [weak self] in
            await self?.performLoad(track, autoplay: autoplay, resumeAt: resumeAt)
        }
    }

    private func performLoad(_ track: StemsTrack, autoplay: Bool, resumeAt: Double? = nil) async {
        do {
            let loaded: LoadedStems
            if let customAssetLoader {
                loaded = try await customAssetLoader(track)
            } else {
                loaded = try await defaultLoad(track)
            }
            guard !Task.isCancelled else { return }
            commitReady(loaded, autoplay: autoplay, resumeAt: resumeAt)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            fail(error.localizedDescription, for: track)
        }
    }

    private func defaultLoad(_ track: StemsTrack) async throws -> LoadedStems {
        guard let url = offline?.localURL(for: track.item) else {
            throw LoadError.message("O arquivo desta música não está no iPhone.")
        }
        let asset = AVURLAsset(url: url)
        let audioTracks: [AVAssetTrack]
        let assetDuration: CMTime
        do {
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
            try Task.checkCancellation()
            assetDuration = try await asset.load(.duration)
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw LoadError.message("Não foi possível abrir os stems: \(error.localizedDescription)")
        }
        guard !audioTracks.isEmpty else {
            throw LoadError.message("Este arquivo não tem faixas de áudio.")
        }
        let manifest = await StemsManifest.load(from: asset, audioTrackCount: audioTracks.count)
        try Task.checkCancellation()

        // Insere na composição apenas as faixas de áudio referenciadas pelo manifesto validado,
        // evitando decodificar ou vazar áudio de faixas não mapeadas.
        let composition = AVMutableComposition()
        var tracks: [Int: AVMutableCompositionTrack] = [:]
        var failedTrackCount = 0
        let range = CMTimeRange(start: .zero, duration: assetDuration)
        for i in manifest.referencedTrackIndices(audioTrackCount: audioTracks.count) {
            let source = audioTracks[i]
            guard let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                failedTrackCount += 1
                continue
            }
            do {
                try target.insertTimeRange(range, of: source, at: .zero)
                tracks[i] = target
            } catch {
                composition.removeTrack(target)
                failedTrackCount += 1
            }
        }
        let (prunedManifest, failedStems) = manifest.pruning(toAvailableTrackIndices: Set(tracks.keys))
        guard !tracks.isEmpty, !prunedManifest.grupos.isEmpty else {
            throw LoadError.message("Não foi possível montar os stems desta música.")
        }
        let warning = Self.partialLoadWarning(for: failedStems, failedTrackCount: failedTrackCount)

        let resolvedDuration = assetDuration.seconds.isFinite ? assetDuration.seconds : (track.duration ?? 0)
        let item = AVPlayerItem(asset: composition)
        return LoadedStems(
            track: track,
            manifest: prunedManifest,
            compositionTracks: tracks,
            duration: resolvedDuration,
            item: item,
            warning: warning
        )
    }

    static func partialLoadWarning(for failedStems: [StemsManifest.Stem], failedTrackCount: Int) -> String? {
        if !failedStems.isEmpty {
            let count = failedStems.count
            let names = failedStems.prefix(3).map(\.nome).joined(separator: ", ")
            let suffix = count > 3 ? "…" : ""
            if count == 1 {
                return "1 stem não pôde ser carregado e foi ocultado (\(names))."
            }
            return "\(count) stems não puderam ser carregados e foram ocultados (\(names)\(suffix))."
        }
        if failedTrackCount > 0 {
            return failedTrackCount == 1
                ? "1 faixa de áudio não pôde ser carregada."
                : "\(failedTrackCount) faixas de áudio não puderam ser carregadas."
        }
        return nil
    }

    private func commitReady(_ loaded: LoadedStems, autoplay: Bool, resumeAt: Double? = nil) {
        let shouldAutoplay = (autoplay && pendingAutoplay) || pendingAutoplayAfterReset
        pendingAutoplay = false
        reloadingAfterReset = false
        pendingAutoplayAfterReset = false
        loadGeneration += 1
        liveGroupGains.removeAll()
        liveStemGains.removeAll()
        mix = StemsMixStore.load(for: loaded.track.id).sanitized(for: loaded.manifest)
        loadState = .ready(loaded)
        player.replaceCurrentItem(with: loaded.item)
        observeEnd(of: loaded.item)
        applyMix(to: loaded)
        attachTimeObserver()
        loadTask = nil

        if let resumeAt, resumeAt > 0 {
            seek(to: resumeAt)
        }

        if shouldAutoplay {
            resume()
        } else {
            updateNowPlaying()
        }
    }

    private func fail(_ message: String, for track: StemsTrack) {
        reloadingAfterReset = false
        pendingAutoplayAfterReset = false
        clearLoadedPlayback()
        pendingAutoplay = false
        loadState = .failed(track, message)
        loadTask = nil
        clearNowPlayingIfOwned()
    }

    private func clearNowPlayingIfOwned() {
        NowPlayingCenterHelper.clearIfOwned(by: self, mainPlayer: mainPlayer)
    }

    /// Este player assume: os outros pausam e a tela bloqueada passa a comandar aqui.
    private func takeOverPlayback() {
        mainPlayer?.router.activate(self)
        isFrontmost = true
        sessionCoordinator.setActiveOwner(self)
        if let mainPlayer {
            mainPlayer.ensureAudioSessionActive()
        } else {
            try? sessionCoordinator.activateForPlayback()
        }
    }

    private func observeEnd(of item: AVPlayerItem) {
        removeItemObservers()
        let center = NotificationCenter.default
        let generation = loadGeneration
        endObserver = center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item else { return }
                self.trackFinished(for: item, generation: generation)
            }
        }
        failObserver = center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self, weak item] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = error?.localizedDescription
            Task { @MainActor in
                guard let self, let item else { return }
                self.handleItemFailure(item, message: message)
            }
        }
        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            guard observedItem.status == .failed else { return }
            let message = observedItem.error?.localizedDescription
            Task { @MainActor [weak observedItem] in
                guard let self, let observedItem else { return }
                self.handleItemFailure(observedItem, message: message)
            }
        }
    }

    private func handleItemFailure(_ item: AVPlayerItem, message: String?) {
        // O AVPlayer descarta sozinho o item que falha (currentItem vira nil), então comparar só
        // com `player.currentItem` ignorava a falha e deixava o Now Playing preso em "tocando".
        // Também vale o item que acabamos de carregar (`loadState`).
        let isLoadedItem: Bool
        if case .ready(let loaded) = loadState {
            isLoadedItem = loaded.item === item
        } else {
            isLoadedItem = false
        }
        guard item === player.currentItem || isLoadedItem, let track = current else { return }
        let resolvedMessage: String
        if let message, !message.isEmpty {
            resolvedMessage = message
        } else {
            resolvedMessage = "Não foi possível reproduzir os stems desta música."
        }
        fail(resolvedMessage, for: track)
    }

    private func trackFinished(for item: AVPlayerItem, generation: Int) {
        guard case .ready(let loaded) = loadState,
              generation == loadGeneration,
              item === loaded.item,
              player.currentItem === item else {
            return
        }
        if index + 1 < queue.count {
            index += 1
            startLoad(queue[index], autoplay: true)
        } else {
            resumeAfterInterruption = false
            isPlaying = false
            clock.update(duration)
            updateNowPlaying()
        }
    }

    /// Outro player do app vai tocar: cancela carregamento em andamento, pausa e devolve
    /// a tela bloqueada.
    func yieldPlayback() {
        let wasLoading = isLoading
        resumeAfterInterruption = false
        reloadingAfterReset = false
        pendingAutoplayAfterReset = false
        cancelLoad()
        if wasLoading {
            clearLoadedPlayback()
            loadState = .idle
            cover.clear()
        } else if isPlaying {
            pause()
        }
        if mainPlayer?.remoteOverride === self {
            mainPlayer?.remoteOverride = nil
        }
        sessionCoordinator.relinquishOwnership(for: self)
        isFrontmost = false
    }

    // MARK: - Tela bloqueada

    private func updateNowPlaying(elapsed: Double? = nil) {
        // Só enquanto esta área comanda a tela bloqueada (senão ela "voltaria" depois de pausar).
        guard let track = current, mainPlayer?.remoteOverride === self else { return }
        // Só avança o relógio da tela bloqueada quando o AVPlayer está efetivamente tocando
        // (evita o contador correr enquanto os decodificadores dos 20–30 stems fazem buffer).
        let isEffectivelyPlaying = isPlaying && player.timeControlStatus == .playing
        NowPlayingCenterHelper.publish(
            title: track.title,
            artist: track.artist,
            album: track.album.isEmpty ? "Stems" : track.album,
            elapsed: elapsed ?? position,
            duration: duration,
            isPlaying: isEffectivelyPlaying,
            artwork: artwork
        )
    }

    // MARK: - Substituição segura do AVPlayer

    private func replacePlayerInstance() {
        // Remove o timeObserver do AVPlayer antigo ANTES de criar o substituto (requisito do AVFoundation).
        detachTimeObserver()
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        let replacement = AVPlayer()
        replacement.automaticallyWaitsToMinimizeStalling = true
        player = replacement
        observeTimeControlStatus()
        attachTimeObserver()
    }

    // MARK: - AudioSessionLifecycleParticipant

    func audioSessionInterruptionDidBegin() {
        if let mainPlayer, mainPlayer.remoteOverride !== self { return }
        if isPlaying {
            pause()
            resumeAfterInterruption = true
        }
    }

    func audioSessionInterruptionDidEnd(shouldResume: Bool) {
        if let mainPlayer, mainPlayer.remoteOverride !== self { return }
        guard resumeAfterInterruption else { return }
        resumeAfterInterruption = false
        if shouldResume {
            resume()
        }
    }

    func audioSessionRouteDidChange(reason: AVAudioSession.RouteChangeReason?) {
        // Fone desconectado: pausa, como todo player.
        if reason == .oldDeviceUnavailable, isPlaying {
            pause()
        }
    }

    func audioSessionSecondaryAudioHintDidChange(shouldSilence: Bool) {
        guard shouldSilence else { return }
        if isPlaying {
            pause()
        }
    }

    func audioSessionMediaServicesWereReset() {
        let trackToReload: StemsTrack?
        switch loadState {
        case .ready(let loaded):
            trackToReload = loaded.track
        case .loading(let track):
            trackToReload = track
        case .idle, .failed:
            trackToReload = nil
        }
        let currentPos = position
        let savedPosition = max(0, currentPos > 0 ? currentPos : clock.time)

        commitMix()
        cancelLoad()
        cancelPendingSeek()
        resumeAfterInterruption = false
        pendingAutoplayAfterReset = false
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }

        replacePlayerInstance()
        isPlaying = false
        pendingAudioMixTask?.cancel()
        pendingAudioMixTask = nil
        audioMixPending = false
        mixDirty = false

        if let trackToReload {
            startLoad(trackToReload, autoplay: false, resumeAt: savedPosition, commitCurrentMix: false)
        } else {
            updateNowPlaying()
        }
    }

    // MARK: - Eventos do sistema

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                // Se o app for para segundo plano no meio de um arrasto, grava a mistura pendente.
                self?.commitMix()
            }
        })
    }

    #if DEBUG
    var playerObjectIDForTesting: ObjectIdentifier { ObjectIdentifier(player) }
    var hasTimeObserverForTesting: Bool { timeObserver != nil }
    var hasActiveTimeObserverForTesting: Bool { timeObserver != nil }
    #endif
}

/// Mistura de uma música: grupos desligados, solo e níveis (por nome de grupo e id de stem,
/// que não mudam se o arquivo for gerado de novo).
struct StemsMix: Codable, Equatable {
    var muted: Set<String> = []
    var solo: String?
    var groupGains: [String: Float] = [:]
    var stemGains: [String: Float] = [:]

    var isEmpty: Bool { muted.isEmpty && solo == nil && groupGains.isEmpty && stemGains.isEmpty }

    /// O que mudou, em até duas palavras, para a lista do Estúdio (nil = como veio).
    var shortSummary: String? {
        if let solo { return "Só \(Self.shortName(solo))" }
        if muted.count == 1, let group = muted.first { return "Sem \(Self.shortName(group))" }
        return isEmpty ? nil : "Editada"
    }

    private static func shortName(_ group: String) -> String {
        switch group {
        case "Voz principal": return "voz"
        case "Teclados e synth": return "teclados"
        case "Cordas e sopros": return "cordas"
        default: return group.lowercased()
        }
    }

    /// Remove referências a grupos ausentes no manifesto atual para que um solo órfão
    /// não silencie a música inteira ao carregar.
    func sanitized(for manifest: StemsManifest) -> StemsMix {
        let validGroups = Set(manifest.grupos.map(\.nome))
        var clean = self
        if let solo = clean.solo, !validGroups.contains(solo) {
            clean.solo = nil
        }
        clean.muted.formIntersection(validGroups)
        return clean
    }
}

/// Guarda a mistura de cada música: ao voltar nela, está como você deixou.
/// Mantém cache em memória na main actor para evitar decodificar todo o dicionário a cada acesso.
@MainActor
enum StemsMixStore {
    nonisolated static let key = "stems.mixes.v1"
    /// Permite isolar testes sem alterar as preferências reais do app.
    static var storage: UserDefaults = .standard
    private static var cache: [String: StemsMix]?

    static func load(for trackID: String) -> StemsMix {
        loadedCache()[trackID] ?? StemsMix()
    }

    static func save(_ mix: StemsMix, for trackID: String) {
        var mixes = loadedCache()
        let next: StemsMix? = mix.isEmpty ? nil : mix
        guard mixes[trackID] != next else { return }
        mixes[trackID] = next
        cache = mixes
        if let data = try? JSONEncoder().encode(mixes) {
            storage.set(data, forKey: key)
        }
    }

    private static func loadedCache() -> [String: StemsMix] {
        if let cache { return cache }
        let loaded: [String: StemsMix]
        if let data = storage.data(forKey: key),
           let mixes = try? JSONDecoder().decode([String: StemsMix].self, from: data) {
            loaded = mixes
        } else {
            loaded = [:]
        }
        cache = loaded
        return loaded
    }
}
