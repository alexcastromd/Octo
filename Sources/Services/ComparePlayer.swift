import AVFoundation
import Foundation
import Observation

/// Compara duas versões da mesma música (A/B).
///
/// As duas tocam juntas o tempo todo; só a escolhida tem volume. Assim a troca é
/// instantânea e no mesmo ponto da música, sem recarregar nem voltar ao começo.
/// Vive só enquanto a tela de comparação está aberta.
@MainActor
@Observable
final class ComparePlayer: RemoteCommandTarget, AudioSessionLifecycleParticipant, PlaybackLifecycleClient, PowerAndMemoryClient {
    /// 0 = A, 1 = B (posição na tela).
    private(set) var selected = 0
    private(set) var isPlaying = false {
        didSet {
            if oldValue != isPlaying {
                if isPlaying {
                    powerMonitor.beginPlaybackSession(.compare)
                } else {
                    powerMonitor.endPlaybackSession(.compare)
                }
            }
        }
    }
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    /// Teste cego: A e B são sorteados e os nomes ficam escondidos até revelar.
    private(set) var isBlind = false
    private(set) var isRevealed = true
    /// Para cada lado da tela (A, B), qual das duas faixas ele toca.
    private(set) var mapping = [0, 1]
    private(set) var errorMessage: String?

    @ObservationIgnored private let lifecycle: PlaybackLifecycleCoordinator
    @ObservationIgnored private let powerMonitor: PowerAndMemoryMonitor
    @ObservationIgnored private var activeClockInterval: TimeInterval?
    @ObservationIgnored private var players: [AVPlayer] = []
    @ObservationIgnored private var loadedURLs: [URL] = []
    @ObservationIgnored private var needsRebuildAfterReset = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var timeObserver: Any?
    /// Player que tem o observer do relógio (o que está com som).
    @ObservationIgnored private weak var observerOwner: AVPlayer?
    @ObservationIgnored private var boundaryObserver: Any?
    @ObservationIgnored private weak var boundaryObserverOwner: AVPlayer?
    @ObservationIgnored private var endObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var isScrubbing = false
    /// Um seek de acerto da faixa muda em andamento: não empilha outro.
    @ObservationIgnored private var followerSeekPending = false
    @ObservationIgnored private let sessionCoordinator: AudioSessionCoordinator

    init(
        sessionCoordinator: AudioSessionCoordinator = .shared,
        lifecycle: PlaybackLifecycleCoordinator = .shared,
        powerMonitor: PowerAndMemoryMonitor = .shared
    ) {
        self.sessionCoordinator = sessionCoordinator
        self.lifecycle = lifecycle
        self.powerMonitor = powerMonitor
        sessionCoordinator.register(self)
        lifecycle.register(self)
        powerMonitor.register(self)
    }

    deinit {
        if let observer = timeObserver, let owner = observerOwner {
            owner.removeTimeObserver(observer)
        }
        if let observer = boundaryObserver, let owner = boundaryObserverOwner {
            owner.removeTimeObserver(observer)
        }
        for observer in endObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Fone e tela bloqueada (enquanto a comparação está aberta)

    func remotePlay() { if !isPlaying { togglePlay() } }
    func remotePause() { if isPlaying { togglePlay() } }
    func remoteToggle() { togglePlay() }
    /// Avançar/voltar no fone troca entre A e B.
    func remoteNext() { toggleSide() }
    func remotePrevious() { toggleSide() }
    func remoteSeek(to seconds: Double) { seek(to: seconds) }

    func load(urls: [URL]) async {
        stop()
        guard urls.count == 2 else {
            errorMessage = "Não foi possível abrir uma das versões."
            return
        }
        loadedURLs = urls
        players = Self.makePlayers(from: urls)
        applyVolumes()
        sessionCoordinator.setActiveOwner(self)

        // Duração: a menor das duas (versões podem ter finais diferentes).
        var durations: [Double] = []
        for url in urls {
            let seconds = (try? await AVURLAsset(url: url).load(.duration)).map(CMTimeGetSeconds) ?? 0
            if seconds.isFinite && seconds > 0 { durations.append(seconds) }
        }
        duration = durations.min() ?? 0
        // Saiu da tela enquanto lia as durações: stop() já esvaziou os players.
        guard !Task.isCancelled, players.count == 2 else { return }
        duration = durations.min() ?? 0
        if durations.count < 2 { errorMessage = "Não foi possível abrir uma das versões." }
        attachItemEndObservers()
        attachBoundaryObserver()
        attachClock()
    }

    /// O relógio segue a faixa que está com som apenas em primeiro plano; a outra é mantida em sincronia.
    private func attachClock() {
        guard lifecycle.isForeground, let audible = audiblePlayer else {
            detachClock()
            return
        }
        let targetSeconds = powerMonitor.profile.compareTimeObserverInterval
        guard audible !== observerOwner || activeClockInterval != targetSeconds else { return }
        detachClock()
        timeObserver = audible.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: targetSeconds, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        observerOwner = audible
        activeClockInterval = targetSeconds
    }

    private func detachClock() {
        if let observer = timeObserver, let owner = observerOwner {
            owner.removeTimeObserver(observer)
        }
        timeObserver = nil
        observerOwner = nil
        activeClockInterval = nil
    }

    /// Para as duas faixas no fim da menor duração mesmo em segundo plano, sem polling periódico.
    private func attachBoundaryObserver() {
        guard let audible = audiblePlayer, duration > 0 else {
            detachBoundaryObserver()
            return
        }
        guard audible !== boundaryObserverOwner else { return }
        detachBoundaryObserver()
        let boundarySeconds = duration > 0.05 ? duration - 0.05 : duration
        let boundary = CMTime(seconds: boundarySeconds, preferredTimescale: 600)
        boundaryObserver = audible.addBoundaryTimeObserver(
            forTimes: [NSValue(time: boundary)],
            queue: .main
        ) { [weak self] in
            MainActor.assumeIsolated {
                self?.handleReachedEnd()
            }
        }
        boundaryObserverOwner = audible
    }

    private func detachBoundaryObserver() {
        if let observer = boundaryObserver, let owner = boundaryObserverOwner {
            owner.removeTimeObserver(observer)
        }
        boundaryObserver = nil
        boundaryObserverOwner = nil
    }

    private func attachItemEndObservers() {
        detachItemEndObservers()
        let center = NotificationCenter.default
        for item in players.compactMap(\.currentItem) {
            endObservers.append(
                center.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: item,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleReachedEnd()
                    }
                }
            )
        }
    }

    private func detachItemEndObservers() {
        let center = NotificationCenter.default
        for observer in endObservers {
            center.removeObserver(observer)
        }
        endObservers.removeAll()
    }

    private func handleReachedEnd() {
        guard isPlaying else { return }
        players.forEach { $0.pause() }
        isPlaying = false
        if duration > 0 { currentTime = duration }
    }

    private func syncClockFromPlayer() {
        guard let audible = audiblePlayer, !isScrubbing else { return }
        let now = CMTimeGetSeconds(audible.currentTime())
        if now.isFinite && now >= 0 {
            currentTime = duration > 0 ? min(now, duration) : now
        }
    }

    /// Retorna a posição de reprodução atualizada. Em segundo plano o observador periódico
    /// fica suspenso, então sincroniza sob demanda com o `AVPlayer` audível antes de ler.
    func livePlaybackTime() -> Double {
        if !lifecycle.isForeground {
            syncClockFromPlayer()
        }
        return currentTime
    }

    // MARK: - PlaybackLifecycleClient

    func handleAppDidEnterBackground() {
        detachClock()
    }

    func handleAppWillEnterForeground() {
        syncClockFromPlayer()
        if isPlaying {
            alignFollower()
        }
        attachClock()
    }

    // MARK: - PowerAndMemoryClient

    func powerProfileDidChange(_ profile: PowerProfile) {
        if lifecycle.isForeground, audiblePlayer != nil {
            attachClock()
        }
    }

    func togglePlay() {
        if isPlaying {
            players.forEach { $0.pause() }
            isPlaying = false
        } else {
            let playbackTime = livePlaybackTime()
            rebuildPlayersIfNeeded()
            guard players.count == 2 else { return }
            sessionCoordinator.setActiveOwner(self)
            try? sessionCoordinator.activateForPlayback()
            if duration > 0, playbackTime >= duration - 0.5 { seek(to: 0) }
            alignFollower()
            players.forEach { $0.play() }
            isPlaying = true
        }
    }

    /// Troca para o lado A (0) ou B (1), no mesmo ponto.
    func select(_ side: Int) {
        guard side == 0 || side == 1 else { return }
        if isPlaying {
            alignFollower()
        }
        selected = side
        applyVolumes()
    }

    func toggleSide() { select(selected == 0 ? 1 : 0) }

    func beginScrub() { isScrubbing = true }

    func seek(to seconds: Double) {
        let time = CMTime(seconds: max(0, min(seconds, duration)), preferredTimescale: 600)
        players.forEach { $0.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) }
        currentTime = CMTimeGetSeconds(time)
        isScrubbing = false
    }

    func setBlind(_ on: Bool) {
        isBlind = on
        mapping = on ? [0, 1].shuffled() : [0, 1]
        isRevealed = !on
        applyVolumes()
    }

    func reveal() { isRevealed = true }

    func stop() {
        detachClock()
        detachBoundaryObserver()
        detachItemEndObservers()
        players.forEach { $0.pause() }
        players = []
        loadedURLs = []
        needsRebuildAfterReset = false
        resumeAfterInterruption = false
        isPlaying = false
        currentTime = 0
        duration = 0
        errorMessage = nil
        followerSeekPending = false
        sessionCoordinator.relinquishOwnership(for: self)
    }

    // MARK: - AudioSessionLifecycleParticipant

    func audioSessionInterruptionDidBegin() {
        resumeAfterInterruption = isPlaying
        if isPlaying {
            players.forEach { $0.pause() }
            isPlaying = false
        }
    }

    func audioSessionInterruptionDidEnd(shouldResume: Bool) {
        let shouldResumePlayback = resumeAfterInterruption
        resumeAfterInterruption = false
        if shouldResumePlayback, shouldResume, !isPlaying {
            togglePlay()
        }
    }

    func audioSessionRouteDidChange(reason: AVAudioSession.RouteChangeReason?) {
        // Fone tirado: o iOS pausa os players; o botão não pode seguir dizendo "tocando".
        if reason == .oldDeviceUnavailable, isPlaying {
            togglePlay()
        }
    }

    func audioSessionSecondaryAudioHintDidChange(shouldSilence: Bool) {
        guard shouldSilence, isPlaying else { return }
        players.forEach { $0.pause() }
        isPlaying = false
    }

    func audioSessionMediaServicesWereReset() {
        let savedPosition = livePlaybackTime()
        let savedDuration = duration
        let savedURLs = loadedURLs
        detachClock()
        detachBoundaryObserver()
        detachItemEndObservers()
        players.forEach { $0.pause() }
        players = []
        isPlaying = false
        isScrubbing = false
        followerSeekPending = false
        resumeAfterInterruption = false
        loadedURLs = savedURLs
        duration = savedDuration
        currentTime = savedPosition
        needsRebuildAfterReset = (savedURLs.count == 2)
    }

    // MARK: - Interno

    private static func makePlayers(from urls: [URL]) -> [AVPlayer] {
        urls.map { url in
            let player = AVPlayer(playerItem: AVPlayerItem(url: url))
            player.automaticallyWaitsToMinimizeStalling = false
            return player
        }
    }

    private func rebuildPlayersIfNeeded() {
        guard needsRebuildAfterReset || (players.isEmpty && loadedURLs.count == 2),
              loadedURLs.count == 2 else { return }
        let savedPosition = currentTime
        players = Self.makePlayers(from: loadedURLs)
        needsRebuildAfterReset = false
        attachItemEndObservers()
        applyVolumes()
        if savedPosition > 0 {
            let target = duration > 0 ? min(savedPosition, duration) : savedPosition
            let time = CMTime(seconds: target, preferredTimescale: 600)
            players.forEach { $0.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) }
            currentTime = target
        }
    }

    private var audiblePlayer: AVPlayer? {
        players.count == 2 ? players[mapping[selected]] : nil
    }

    private func applyVolumes() {
        guard players.count == 2 else { return }
        let audible = mapping[selected]
        for (idx, player) in players.enumerated() {
            player.volume = idx == audible ? 1 : 0
        }
        attachBoundaryObserver()
        attachClock()
    }

    private func tick() {
        syncClockFromPlayer()
        if isPlaying {
            alignFollower()
        }
    }

    /// Se a faixa sem volume se afastar mais de 120 ms, reposiciona (ninguém ouve, está muda).
    /// Um seek por vez: o próprio seek demora mais que isso e ficava se cancelando.
    private func alignFollower() {
        guard players.count == 2, let audible = audiblePlayer else { return }
        let follower = players[mapping[selected] == 0 ? 1 : 0]
        let target = audible.currentTime()
        let diff = abs(CMTimeGetSeconds(follower.currentTime()) - CMTimeGetSeconds(target))
        if diff.isFinite, diff > 0.12, !followerSeekPending {
            followerSeekPending = true
            follower.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in self?.followerSeekPending = false }
            }
        }
    }

    #if DEBUG
    var playerObjectIDsForTesting: [ObjectIdentifier] { players.map(ObjectIdentifier.init) }
    var hasClockObserverForTesting: Bool { timeObserver != nil && observerOwner != nil }
    var loadedURLsForTesting: [URL] { loadedURLs }
    var hasActiveClockObserverForTesting: Bool { timeObserver != nil }
    var activeClockIntervalForTesting: TimeInterval? { activeClockInterval }
    var hasActiveBoundaryObserverForTesting: Bool { boundaryObserver != nil }
    var endObserverCountForTesting: Int { endObservers.count }
    var audibleItemForTesting: AVPlayerItem? { audiblePlayer?.currentItem }
    var audiblePlayerForTesting: AVPlayer? { audiblePlayer }

    func setCurrentTimeForTesting(_ seconds: Double) {
        currentTime = seconds
    }
    #endif
}
