import AVFoundation
import Foundation
import XCTest
@testable import Octo

@MainActor
private final class SpyAudioSession: AudioSessionControlling {
    enum Event: Equatable {
        case setCategory(AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.RouteSharingPolicy)
        case setSupportsMultichannelContent(Bool)
        case setActive(Bool)
    }

    var category: AVAudioSession.Category = .ambient
    var mode: AVAudioSession.Mode = .default
    var routeSharingPolicy: AVAudioSession.RouteSharingPolicy = .default
    var supportsMultichannelContent: Bool = false

    private(set) var events: [Event] = []

    func resetEvents() {
        events.removeAll()
    }

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        policy: AVAudioSession.RouteSharingPolicy
    ) throws {
        self.category = category
        self.mode = mode
        self.routeSharingPolicy = policy
        events.append(.setCategory(category, mode, policy))
    }

    func setSupportsMultichannelContent(_ inValue: Bool) throws {
        self.supportsMultichannelContent = inValue
        events.append(.setSupportsMultichannelContent(inValue))
    }

    func setActive(_ active: Bool) throws {
        events.append(.setActive(active))
    }
}

@MainActor
private final class SpyLifecycleParticipant: AudioSessionLifecycleParticipant {
    private(set) var interruptionBeganCount = 0
    private(set) var interruptionEndedShouldResume: [Bool] = []
    private(set) var routeChangeReasons: [AVAudioSession.RouteChangeReason?] = []
    private(set) var mediaResetCount = 0
    private(set) var secondaryAudioHints: [Bool] = []

    func audioSessionInterruptionDidBegin() {
        interruptionBeganCount += 1
    }

    func audioSessionInterruptionDidEnd(shouldResume: Bool) {
        interruptionEndedShouldResume.append(shouldResume)
    }

    func audioSessionRouteDidChange(reason: AVAudioSession.RouteChangeReason?) {
        routeChangeReasons.append(reason)
    }

    func audioSessionMediaServicesWereReset() {
        mediaResetCount += 1
    }

    func audioSessionSecondaryAudioHintDidChange(shouldSilence: Bool) {
        secondaryAudioHints.append(shouldSilence)
    }
}

@MainActor
final class AudioSessionLifecycleTests: XCTestCase {
    private static let sessionKey = "playerSession.v1"
    private static let fixturesFolder = "TestFixtures-AudioSessionLifecycle"

    private var notificationCenter: NotificationCenter!
    private var spySession: SpyAudioSession!
    private var coordinator: AudioSessionCoordinator!
    private var auth: GoogleAuthService!
    private var offline: OfflineManager!
    private var stemsMixSuiteName: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaults.standard.removeObject(forKey: Self.sessionKey)
        let suiteName = "OctoTests.AudioSessionLifecycleTests.\(UUID().uuidString)"
        stemsMixSuiteName = suiteName
        StemsMixStore.storage = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        notificationCenter = NotificationCenter()
        spySession = SpyAudioSession()
        coordinator = AudioSessionCoordinator(session: spySession, notificationCenter: notificationCenter)
        auth = GoogleAuthService()
        offline = OfflineManager()
    }

    override func tearDownWithError() throws {
        if let offline {
            let dir = offline.documentsDir.appendingPathComponent(Self.fixturesFolder, isDirectory: true)
            try? FileManager.default.removeItem(at: dir)
        }
        offline = nil
        auth = nil
        coordinator = nil
        spySession = nil
        notificationCenter = nil
        StemsMixStore.storage = .standard
        if let stemsMixSuiteName {
            UserDefaults.standard.removePersistentDomain(forName: stemsMixSuiteName)
            self.stemsMixSuiteName = nil
        }
        UserDefaults.standard.removeObject(forKey: Self.sessionKey)
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func makeSilentWAVTrack(id: String, filename: String, durationSeconds: Double = 2.0) throws -> (DriveItem, URL) {
        let dir = offline.documentsDir.appendingPathComponent(Self.fixturesFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let relativePath = "\(Self.fixturesFolder)/\(filename)"
        let url = offline.documentsDir.appendingPathComponent(relativePath)
        try Self.silentWAVData(durationSeconds: durationSeconds).write(to: url, options: .atomic)

        var item = DriveItem(
            id: id,
            name: filename,
            mimeType: "audio/wav",
            size: Int64((try? Data(contentsOf: url).count) ?? 0),
            folderName: nil
        )
        item.localRelativePath = relativePath
        item.isLocalImport = true
        item.durationSeconds = durationSeconds
        return (item, url)
    }

    private static func silentWAVData(durationSeconds: Double, sampleRate: UInt32 = 44_100, channels: UInt16 = 2) -> Data {
        let bitsPerSample: UInt16 = 16
        let bytesPerSample = UInt32(bitsPerSample / 8)
        let frameCount = UInt32(durationSeconds * Double(sampleRate))
        let dataSize = frameCount * UInt32(channels) * bytesPerSample
        let byteRate = sampleRate * UInt32(channels) * bytesPerSample
        let blockAlign = channels * (bitsPerSample / 8)
        let chunkSize = 36 + dataSize

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        data.appendLittleEndian(chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.appendLittleEndian(UInt32(16))
        data.appendLittleEndian(UInt16(1))
        data.appendLittleEndian(channels)
        data.appendLittleEndian(sampleRate)
        data.appendLittleEndian(byteRate)
        data.appendLittleEndian(blockAlign)
        data.appendLittleEndian(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        data.appendLittleEndian(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }

    private func makeStemsTrack(id: String = UUID().uuidString, title: String) -> StemsTrack {
        let item = DriveItem(
            id: id,
            name: "\(title) [stems].m4a",
            mimeType: "audio/mp4",
            size: 1024,
            folderName: nil,
            metaTitle: title,
            metaArtist: "Artista Teste",
            metaAlbum: "Álbum Teste",
            durationSeconds: 180
        )
        return StemsTrack(item: item)
    }

    private func makeLoadedStems(for track: StemsTrack, groupNames: [String], duration: Double = 180) -> StemsPlayer.LoadedStems {
        let composition = AVMutableComposition()
        var tracks: [Int: AVMutableCompositionTrack] = [:]
        var groups: [StemsManifest.Group] = []
        for (i, name) in groupNames.enumerated() {
            if let compTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                tracks[i] = compTrack
            }
            let stem = StemsManifest.Stem(id: "stem-\(i)", nome: name, faixa: i, db: nil)
            groups.append(StemsManifest.Group(nome: name, stems: [stem]))
        }
        let manifest = StemsManifest(versao: 1, grupos: groups, descartados: nil)
        let item = AVPlayerItem(asset: composition)
        return StemsPlayer.LoadedStems(
            track: track,
            manifest: manifest,
            compositionTracks: tracks,
            duration: duration,
            item: item
        )
    }

    private func postInterruption(_ type: AVAudioSession.InterruptionType, shouldResume: Bool = false) {
        var userInfo: [AnyHashable: Any] = [
            AVAudioSessionInterruptionTypeKey: type.rawValue
        ]
        if type == .ended, shouldResume {
            userInfo[AVAudioSessionInterruptionOptionKey] = AVAudioSession.InterruptionOptions.shouldResume.rawValue
        }
        notificationCenter.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: userInfo)
    }

    private func postSecondaryAudioHint(_ type: AVAudioSession.SilenceSecondaryAudioHintType) {
        notificationCenter.post(
            name: AVAudioSession.silenceSecondaryAudioHintNotification,
            object: nil,
            userInfo: [AVAudioSessionSilenceSecondaryAudioHintTypeKey: type.rawValue]
        )
    }

    private func postMediaServicesReset() {
        notificationCenter.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    private func yieldToMainActor() async {
        await Task.yield()
        await Task.yield()
    }

    // MARK: - AudioSessionCoordinator

    func testCoordinatorDoesNotActivateSessionOnInitAndForcesFullReconfigurationAfterReset() throws {
        // Guardrail: inicializar o coordenador não ativa a sessão de áudio.
        XCTAssertTrue(spySession.events.isEmpty)

        try coordinator.activateForPlayback()
        XCTAssertEqual(spySession.events, [
            .setCategory(.playback, .default, .longFormAudio),
            .setSupportsMultichannelContent(true),
            .setActive(true)
        ])

        // Segunda ativação sem reset reaproveita a configuração já aplicada.
        spySession.resetEvents()
        try coordinator.activateForPlayback()
        XCTAssertEqual(spySession.events, [.setActive(true)])

        // Após mediaServicesWereResetNotification, força reaplicação completa antes de setActive(true),
        // mesmo que a sessão ainda reporte categoria e multicanal configurados.
        spySession.resetEvents()
        postMediaServicesReset()
        XCTAssertTrue(coordinator.needsReconfiguration)

        try coordinator.activateForPlayback()
        XCTAssertFalse(coordinator.needsReconfiguration)
        XCTAssertEqual(spySession.events, [
            .setCategory(.playback, .default, .longFormAudio),
            .setSupportsMultichannelContent(true),
            .setActive(true)
        ])
    }

    func testCoordinatorRoutesOwnershipNotificationsAndBroadcastsMediaReset() {
        let owner = SpyLifecycleParticipant()
        let standby = SpyLifecycleParticipant()
        coordinator.register(owner)
        coordinator.register(standby)
        coordinator.setActiveOwner(owner)

        postInterruption(.began)
        postInterruption(.ended, shouldResume: true)
        postSecondaryAudioHint(.begin)
        postMediaServicesReset()

        XCTAssertEqual(owner.interruptionBeganCount, 1)
        XCTAssertEqual(owner.interruptionEndedShouldResume, [true])
        XCTAssertEqual(owner.secondaryAudioHints, [true])
        XCTAssertEqual(owner.mediaResetCount, 1)

        XCTAssertEqual(standby.interruptionBeganCount, 0)
        XCTAssertTrue(standby.interruptionEndedShouldResume.isEmpty)
        XCTAssertTrue(standby.secondaryAudioHints.isEmpty)
        XCTAssertEqual(standby.mediaResetCount, 1)
    }

    // MARK: - AudioPlayerManager

    func testAudioPlayerManagerInterruptionBeganPerformsFullCleanupAndConditionallyResumes() async throws {
        let player = AudioPlayerManager(sessionCoordinator: coordinator)
        player.bind(auth: auth, offline: offline)
        defer { if player.isPlaying { player.togglePlayPause() } }

        let (track, _) = try makeSilentWAVTrack(id: "main-int-1", filename: "main_int.wav", durationSeconds: 2.0)
        await player.playInOrder(list: [track])
        XCTAssertTrue(player.isPlaying)

        player.setCurrentTimeForTesting(1.2)
        player.setLoadingForTesting(true)
        player.setSleepTimer(minutes: 5)
        let spatialTask = Task<Void, Never> { @MainActor in
            _ = try? await Task.sleep(for: .seconds(10))
        }
        player.installSpatialSwitchTaskForTesting(spatialTask)

        UserDefaults.standard.removeObject(forKey: Self.sessionKey)
        postInterruption(.began)

        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.activePlayerRateForTesting, 0)
        XCTAssertFalse(player.isLoading)
        XCTAssertFalse(player.hasSleepTaskForTesting)
        XCTAssertNil(player.sleepTimerEnd)
        XCTAssertFalse(player.hasSpatialSwitchTaskForTesting)
        XCTAssertTrue(spatialTask.isCancelled)
        XCTAssertNotNil(UserDefaults.standard.data(forKey: Self.sessionKey))

        // Interrupção encerrada sem .shouldResume mantém pausado.
        postInterruption(.ended, shouldResume: false)
        XCTAssertFalse(player.isPlaying)

        // Retoma manualmente e testa .ended com .shouldResume.
        player.togglePlayPause()
        XCTAssertTrue(player.isPlaying)
        postInterruption(.began)
        XCTAssertFalse(player.isPlaying)
        postInterruption(.ended, shouldResume: true)
        XCTAssertTrue(player.isPlaying)
    }

    func testAudioPlayerManagerSecondaryAudioHintPausesPlayback() async throws {
        let player = AudioPlayerManager(sessionCoordinator: coordinator)
        player.bind(auth: auth, offline: offline)
        defer { if player.isPlaying { player.togglePlayPause() } }

        let (track, _) = try makeSilentWAVTrack(id: "main-sec-1", filename: "main_sec.wav")
        await player.playInOrder(list: [track])
        XCTAssertTrue(player.isPlaying)

        postSecondaryAudioHint(.begin)

        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.activePlayerRateForTesting, 0)
    }

    func testAudioPlayerManagerMediaServicesResetTearsDownAndRebuildsOnNextPlay() async throws {
        let player = AudioPlayerManager(sessionCoordinator: coordinator)
        player.bind(auth: auth, offline: offline)
        defer { if player.isPlaying { player.togglePlayPause() } }

        let (track, _) = try makeSilentWAVTrack(id: "main-reset-1", filename: "main_reset.wav", durationSeconds: 5.0)
        await player.playInOrder(list: [track])
        let originalPlayerID = try XCTUnwrap(player.activePlayerObjectIDForTesting)
        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.hasInstalledAudioMixForTesting)

        player.setCurrentTimeForTesting(2.5)
        player.setLoadingForTesting(true)
        player.setSleepTimer(minutes: 5)
        let spatialTask = Task<Void, Never> { @MainActor in
            _ = try? await Task.sleep(for: .seconds(10))
        }
        player.installSpatialSwitchTaskForTesting(spatialTask)

        spySession.resetEvents()
        postMediaServicesReset()

        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isLoading)
        XCTAssertFalse(player.hasActivePlayerForTesting)
        XCTAssertFalse(player.hasInstalledAudioMixForTesting)
        XCTAssertFalse(player.hasSleepTaskForTesting)
        XCTAssertFalse(player.hasSpatialSwitchTaskForTesting)
        XCTAssertTrue(spatialTask.isCancelled)
        XCTAssertEqual(player.pendingResumeTimeForTesting ?? -1, 2.5, accuracy: 0.01)

        // Próximo play recria AVQueuePlayer + tap e reaplica configuração completa da AVAudioSession.
        await player.handleExternalTogglePlayPause()

        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.hasActivePlayerForTesting)
        XCTAssertNotEqual(player.activePlayerObjectIDForTesting, originalPlayerID)
        XCTAssertTrue(player.hasInstalledAudioMixForTesting)
        XCTAssertEqual(Array(spySession.events.prefix(3)), [
            .setCategory(.playback, .default, .longFormAudio),
            .setSupportsMultichannelContent(true),
            .setActive(true)
        ])
    }

    // MARK: - StemsPlayer

    func testStemsPlayerMediaServicesResetCommitsMixReplacesPlayerAndReloadsForResume() async {
        let track = makeStemsTrack(title: "Stems Reset")
        var loadCount = 0
        let stemsPlayer = StemsPlayer(sessionCoordinator: coordinator) { [weak self] t in
            loadCount += 1
            guard let self else { throw CancellationError() }
            return self.makeLoadedStems(for: t, groupNames: ["Voz", "Bateria"], duration: 180)
        }
        defer { stemsPlayer.forgetAll() }

        stemsPlayer.play(track, in: [track])
        await yieldToMainActor()
        XCTAssertTrue(stemsPlayer.isReady)
        XCTAssertTrue(stemsPlayer.isPlaying)
        XCTAssertEqual(loadCount, 1)

        // Edição pendente (persist: false) deve ser gravada no StemsMixStore no reset.
        let group = stemsPlayer.manifest!.grupos[0]
        stemsPlayer.setGroupGain(0.45, for: group, persist: false)
        stemsPlayer.seek(to: 42)
        let originalPlayerID = stemsPlayer.playerObjectIDForTesting

        spySession.resetEvents()
        postMediaServicesReset()

        // Substituição do AVPlayer e parada ocorrem imediatamente.
        XCTAssertFalse(stemsPlayer.isPlaying)
        XCTAssertNotEqual(stemsPlayer.playerObjectIDForTesting, originalPlayerID)
        XCTAssertFalse(stemsPlayer.hasTimeObserverForTesting)
        XCTAssertEqual(StemsMixStore.load(for: track.id).groupGains[group.nome] ?? -1, 0.45, accuracy: 0.01)

        // Aguarda o recarregamento em pausa da faixa atual na posição salva.
        await yieldToMainActor()
        XCTAssertEqual(loadCount, 2)
        XCTAssertTrue(stemsPlayer.isReady)
        XCTAssertFalse(stemsPlayer.isPlaying)
        XCTAssertTrue(stemsPlayer.hasPlayerItem)
        XCTAssertTrue(stemsPlayer.hasTimeObserverForTesting)
        XCTAssertEqual(stemsPlayer.clock.time, 42, accuracy: 0.5)

        // Próximo resume() reaplica a sessão de áudio e volta a tocar.
        stemsPlayer.resume()
        XCTAssertTrue(stemsPlayer.isPlaying)
        XCTAssertEqual(spySession.events, [
            .setCategory(.playback, .default, .longFormAudio),
            .setSupportsMultichannelContent(true),
            .setActive(true)
        ])
    }

    func testStemsPlayerInterruptionAndSecondaryAudioHint() async {
        let track = makeStemsTrack(title: "Stems Interrupção")
        let stemsPlayer = StemsPlayer(sessionCoordinator: coordinator) { [weak self] t in
            guard let self else { throw CancellationError() }
            return self.makeLoadedStems(for: t, groupNames: ["Voz", "Baixo"], duration: 120)
        }
        defer { stemsPlayer.forgetAll() }

        stemsPlayer.play(track, in: [track])
        await yieldToMainActor()
        XCTAssertTrue(stemsPlayer.isPlaying)

        postInterruption(.began)
        XCTAssertFalse(stemsPlayer.isPlaying)

        postInterruption(.ended, shouldResume: true)
        XCTAssertTrue(stemsPlayer.isPlaying)

        postSecondaryAudioHint(.begin)
        XCTAssertFalse(stemsPlayer.isPlaying)
    }

    // MARK: - ComparePlayer

    func testComparePlayerInterruptionPausesAndConditionallyResumes() async throws {
        let (_, urlA) = try makeSilentWAVTrack(id: "cmp-a", filename: "cmp_a.wav", durationSeconds: 4.0)
        let (_, urlB) = try makeSilentWAVTrack(id: "cmp-b", filename: "cmp_b.wav", durationSeconds: 4.0)
        let compare = ComparePlayer(sessionCoordinator: coordinator)
        defer { compare.stop() }

        await compare.load(urls: [urlA, urlB])
        compare.togglePlay()
        XCTAssertTrue(compare.isPlaying)

        postInterruption(.began)
        XCTAssertFalse(compare.isPlaying)

        // Sem .shouldResume permanece pausado.
        postInterruption(.ended, shouldResume: false)
        XCTAssertFalse(compare.isPlaying)

        // Com .shouldResume volta a tocar.
        compare.togglePlay()
        XCTAssertTrue(compare.isPlaying)
        postInterruption(.began)
        XCTAssertFalse(compare.isPlaying)
        postInterruption(.ended, shouldResume: true)
        XCTAssertTrue(compare.isPlaying)
    }

    func testComparePlayerSecondaryAudioHintPausesPlayback() async throws {
        let (_, urlA) = try makeSilentWAVTrack(id: "cmp-sec-a", filename: "cmp_sec_a.wav", durationSeconds: 4.0)
        let (_, urlB) = try makeSilentWAVTrack(id: "cmp-sec-b", filename: "cmp_sec_b.wav", durationSeconds: 4.0)
        let compare = ComparePlayer(sessionCoordinator: coordinator)
        defer { compare.stop() }

        await compare.load(urls: [urlA, urlB])
        compare.togglePlay()
        XCTAssertTrue(compare.isPlaying)

        postSecondaryAudioHint(.begin)
        XCTAssertFalse(compare.isPlaying)
    }

    func testComparePlayerMediaServicesResetDiscardsPlayersAndRebuildsBeforeResuming() async throws {
        let (_, urlA) = try makeSilentWAVTrack(id: "cmp-rst-a", filename: "cmp_rst_a.wav", durationSeconds: 5.0)
        let (_, urlB) = try makeSilentWAVTrack(id: "cmp-rst-b", filename: "cmp_rst_b.wav", durationSeconds: 5.0)
        let compare = ComparePlayer(sessionCoordinator: coordinator)
        defer { compare.stop() }

        await compare.load(urls: [urlA, urlB])
        compare.togglePlay()
        compare.setCurrentTimeForTesting(1.8)
        let originalIDs = compare.playerObjectIDsForTesting
        XCTAssertEqual(originalIDs.count, 2)
        XCTAssertTrue(compare.hasClockObserverForTesting)

        spySession.resetEvents()
        postMediaServicesReset()

        XCTAssertFalse(compare.isPlaying)
        XCTAssertFalse(compare.hasClockObserverForTesting)
        XCTAssertTrue(compare.playerObjectIDsForTesting.isEmpty)
        XCTAssertEqual(compare.loadedURLsForTesting, [urlA, urlB])
        XCTAssertEqual(compare.currentTime, 1.8, accuracy: 0.01)

        // Próximo togglePlay() reconstrói os dois AVPlayers, reanexa o relógio e reaplica a sessão.
        compare.togglePlay()

        XCTAssertTrue(compare.isPlaying)
        XCTAssertTrue(compare.hasClockObserverForTesting)
        XCTAssertEqual(compare.playerObjectIDsForTesting.count, 2)
        XCTAssertNotEqual(compare.playerObjectIDsForTesting, originalIDs)
        XCTAssertEqual(spySession.events, [
            .setCategory(.playback, .default, .longFormAudio),
            .setSupportsMultichannelContent(true),
            .setActive(true)
        ])
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
