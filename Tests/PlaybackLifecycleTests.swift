import AVFoundation
import os
import UIKit
import XCTest
@testable import Octo

final class PlaybackLifecycleTests: XCTestCase {
    private var tempURLs: [URL] = []
    private var savedMode: String?
    private var savedCrashFlag = false
    private var savedVolumeBoostDB: Any?
    private var savedSessionData: Data?

    override func setUp() {
        super.setUp()
        savedMode = UserDefaults.standard.string(forKey: "s714.mode")
        savedCrashFlag = UserDefaults.standard.bool(forKey: "s714.connecting3D")
        savedVolumeBoostDB = UserDefaults.standard.object(forKey: "volumeBoostDB")
        savedSessionData = UserDefaults.standard.data(forKey: "playerSession.v1")
        UserDefaults.standard.set(Surround714Player.Mode.system.rawValue, forKey: "s714.mode")
        UserDefaults.standard.set(false, forKey: "s714.connecting3D")
        UserDefaults.standard.set(0, forKey: "volumeBoostDB")
    }

    override func tearDown() {
        for url in tempURLs {
            try? FileManager.default.removeItem(at: url)
        }
        tempURLs.removeAll()
        if let savedMode {
            UserDefaults.standard.set(savedMode, forKey: "s714.mode")
        } else {
            UserDefaults.standard.removeObject(forKey: "s714.mode")
        }
        UserDefaults.standard.set(savedCrashFlag, forKey: "s714.connecting3D")
        if let savedVolumeBoostDB {
            UserDefaults.standard.set(savedVolumeBoostDB, forKey: "volumeBoostDB")
        } else {
            UserDefaults.standard.removeObject(forKey: "volumeBoostDB")
        }
        if let savedSessionData {
            UserDefaults.standard.set(savedSessionData, forKey: "playerSession.v1")
        } else {
            UserDefaults.standard.removeObject(forKey: "playerSession.v1")
        }
        super.tearDown()
    }

    // MARK: - Helpers

    @MainActor
    private final class MockLifecycleClient: PlaybackLifecycleClient {
        var backgroundCount = 0
        var foregroundCount = 0

        func handleAppDidEnterBackground() {
            backgroundCount += 1
        }

        func handleAppWillEnterForeground() {
            foregroundCount += 1
        }
    }

    private func makeFormat(channels: AVAudioChannelCount, sampleRate: Double) throws -> AVAudioFormat {
        let tag: AudioChannelLayoutTag
        switch channels {
        case 2: tag = kAudioChannelLayoutTag_Stereo
        case 4: tag = kAudioChannelLayoutTag_Quadraphonic
        case 8: tag = kAudioChannelLayoutTag_MPEG_7_1_A
        case 12: tag = kAudioChannelLayoutTag_Atmos_7_1_4
        default: tag = kAudioChannelLayoutTag_DiscreteInOrder | channels
        }
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: tag))
        return AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
    }

    private func makeTempAudioFile(
        channels: AVAudioChannelCount,
        sampleRate: Double = 48_000,
        frames: AVAudioFrameCount = 2048,
        amplitude: Float = 0.25
    ) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lifecycle-test-\(UUID().uuidString).caf")
        tempURLs.append(url)
        let format = try makeFormat(channels: channels, sampleRate: sampleRate)
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
            throw NSError(domain: "PlaybackLifecycleTests", code: 1)
        }
        buffer.frameLength = frames
        if let channelData = buffer.floatChannelData {
            for c in 0..<Int(channels) {
                for i in 0..<Int(frames) {
                    channelData[c][i] = amplitude
                }
            }
        }
        try file.write(from: buffer)
        return url
    }

    private func makeValid714Reader(sampleRate: Double = 48_000, frames: AVAudioFrameCount = 4096) throws -> Merged714Reader {
        let baseURL = try makeTempAudioFile(channels: 8, sampleRate: sampleRate, frames: frames)
        let heightsURL = try makeTempAudioFile(channels: 4, sampleRate: sampleRate, frames: frames)
        return try Merged714Reader(base: baseURL, heights: heightsURL, chunk: 2048)
    }

    private func make714Pair() -> Surround714Pair {
        let base = DriveItem(id: "base-lc", name: "Track [7.1.4 base].flac", mimeType: "audio/flac", size: 1024, folderName: nil)
        let heights = DriveItem(id: "heights-lc", name: "Track [7.1.4 alturas].flac", mimeType: "audio/flac", size: 512, folderName: nil)
        return Surround714Pair(key: "Track", base: base, heights: heights)
    }

    private func makeLoadedStems(for track: StemsTrack, duration: Double = 120) -> StemsPlayer.LoadedStems {
        let composition = AVMutableComposition()
        var tracks: [Int: AVMutableCompositionTrack] = [:]
        if let compTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            tracks[0] = compTrack
        }
        let stem = StemsManifest.Stem(id: "stem-0", nome: "Voz", faixa: 0, db: nil)
        let manifest = StemsManifest(versao: 1, grupos: [StemsManifest.Group(nome: "Voz", stems: [stem])], descartados: nil)
        return StemsPlayer.LoadedStems(
            track: track,
            manifest: manifest,
            compositionTracks: tracks,
            duration: duration,
            item: AVPlayerItem(asset: composition)
        )
    }

    @MainActor
    private func waitUntil(
        timeoutMilliseconds: Int = 1500,
        condition: () -> Bool
    ) async throws -> Bool {
        let steps = max(1, timeoutMilliseconds / 20)
        for _ in 0..<steps {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    // MARK: - PlaybackLifecycleCoordinator

    @MainActor
    func testCoordinatorNotifiesClientsOnSystemNotificationsAndTestSeam() {
        let center = NotificationCenter()
        let coordinator = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: center)
        var client: MockLifecycleClient? = MockLifecycleClient()
        coordinator.register(client!)

        XCTAssertTrue(coordinator.isForeground)

        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertFalse(coordinator.isForeground)
        XCTAssertEqual(client?.backgroundCount, 1)
        XCTAssertEqual(client?.foregroundCount, 0)

        // Transição repetida é idempotente.
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(client?.backgroundCount, 1)

        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertTrue(coordinator.isForeground)
        XCTAssertEqual(client?.foregroundCount, 1)

        // Seam de teste direto.
        coordinator.setForeground(false)
        XCTAssertEqual(client?.backgroundCount, 2)
        coordinator.setForeground(true)
        XCTAssertEqual(client?.foregroundCount, 2)

        // Cliente desalocado é descartado sem ciclo de retenção.
        client = nil
        coordinator.setForeground(false)
        coordinator.setForeground(true)
        XCTAssertTrue(coordinator.isForeground)
    }

    // MARK: - AudioPlayerManager

    @MainActor
    func testAudioPlayerManagerSuspendsTimeObserverInBackgroundAndResyncsOnForeground() async throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let manager = AudioPlayerManager(lifecycle: coordinator)
        let url = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 96_000)
        let track = DriveItem(id: "track-lc-1", name: "Teste.caf", mimeType: "audio/x-caf", size: 1024, folderName: nil)
        let avPlayer = AVQueuePlayer(items: [AVPlayerItem(url: url)])

        manager.attachPlayerForTesting(avPlayer, track: track, duration: 2.0)
        XCTAssertTrue(manager.hasActiveTimeObserverForTesting)

        coordinator.setForeground(false)
        XCTAssertFalse(manager.hasActiveTimeObserverForTesting)

        // Simula avanço do AVQueuePlayer em segundo plano sem observer periódico.
        _ = await avPlayer.seek(to: CMTime(seconds: 1.0, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        manager.setCurrentTimeForTesting(0.0)

        coordinator.setForeground(true)
        XCTAssertTrue(manager.hasActiveTimeObserverForTesting)
        XCTAssertEqual(manager.currentTime, 1.0, accuracy: 0.1)
    }

    @MainActor
    func testAudioPlayerManagerSaveSessionRefreshesTimeFromPlayerInBackground() async throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: false, notificationCenter: NotificationCenter())
        let manager = AudioPlayerManager(lifecycle: coordinator)
        let url = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 96_000)
        let track = DriveItem(id: "track-lc-save", name: "Save.caf", mimeType: "audio/x-caf", size: 1024, folderName: nil)
        let avPlayer = AVQueuePlayer(items: [AVPlayerItem(url: url)])

        manager.attachPlayerForTesting(avPlayer, track: track, duration: 2.0)
        XCTAssertFalse(manager.hasActiveTimeObserverForTesting)

        _ = await avPlayer.seek(to: CMTime(seconds: 1.25, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        manager.setCurrentTimeForTesting(0.0)

        manager.saveSession()
        XCTAssertEqual(manager.currentTime, 1.25, accuracy: 0.1)

        struct DecodedSession: Decodable {
            let time: Double
        }
        let data = try XCTUnwrap(UserDefaults.standard.data(forKey: "playerSession.v1"))
        let saved = try JSONDecoder().decode(DecodedSession.self, from: data)
        XCTAssertEqual(saved.time, 1.25, accuracy: 0.1)
    }

    @MainActor
    func testAudioPlayerManagerMeteringFollowsLifecycleAndPauseAndSetsTimerTolerance() throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let manager = AudioPlayerManager(lifecycle: coordinator)
        let url = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 96_000)
        let track = DriveItem(id: "track-lc-meter", name: "Meter.caf", mimeType: "audio/x-caf", size: 1024, folderName: nil)
        let item = AVPlayerItem(url: url)
        item.audioMix = AVMutableAudioMix()
        let installedMix = try XCTUnwrap(item.audioMix)
        let avPlayer = AVQueuePlayer(items: [item])

        manager.attachPlayerForTesting(avPlayer, track: track, duration: 2.0)
        defer {
            if manager.isPlaying { manager.togglePlayPause() }
            manager.endMetering()
        }

        // Pausado em primeiro plano: abrir tela medidora não liga o DSP nem o timer.
        manager.beginMetering()
        XCTAssertFalse(manager.isPlaying)
        XCTAssertFalse(manager.isMeteringEnabledForTesting)
        XCTAssertFalse(manager.hasActiveMeterTimerForTesting)
        XCTAssertNil(manager.meterTimerToleranceForTesting)

        // Ao iniciar reprodução em primeiro plano com cliente medidor: liga DSP e timer com tolerância.
        manager.togglePlayPause()
        XCTAssertTrue(manager.isPlaying)
        XCTAssertTrue(manager.isMeteringEnabledForTesting)
        XCTAssertTrue(manager.hasActiveMeterTimerForTesting)
        let activeTolerance = try XCTUnwrap(manager.meterTimerToleranceForTesting)
        XCTAssertGreaterThan(activeTolerance, 0)
        XCTAssertEqual(activeTolerance, 0.01, accuracy: 0.0001)

        // Simula níveis publicados antes de ir para segundo plano.
        manager.meter.update([0.5, 0.75])
        manager.publishMuteLevelsForTesting([0.5, 0.75])
        XCTAssertEqual(manager.readMuteLevelsForTesting(count: 2), [0.5, 0.75])

        // Segundo plano: desliga DSP, para o timer, limpa níveis e mantém o audioMix intacto (sem soluço).
        coordinator.setForeground(false)
        XCTAssertTrue(manager.isPlaying)
        XCTAssertFalse(manager.isMeteringEnabledForTesting)
        XCTAssertFalse(manager.hasActiveMeterTimerForTesting)
        XCTAssertNil(manager.meterTimerToleranceForTesting)
        XCTAssertTrue(manager.meter.levels.isEmpty)
        XCTAssertEqual(manager.readMuteLevelsForTesting(count: 2), [0, 0])
        XCTAssertTrue(manager.activePlayerItemForTesting?.audioMix === installedMix)

        // Volta ao primeiro plano: reativa DSP e timer com tolerância, mantendo o audioMix intacto.
        coordinator.setForeground(true)
        XCTAssertTrue(manager.isMeteringEnabledForTesting)
        XCTAssertTrue(manager.hasActiveMeterTimerForTesting)
        XCTAssertEqual(try XCTUnwrap(manager.meterTimerToleranceForTesting), 0.01, accuracy: 0.0001)
        XCTAssertTrue(manager.activePlayerItemForTesting?.audioMix === installedMix)

        // Pausar em primeiro plano: desliga DSP, para o timer e limpa níveis.
        manager.meter.update([0.4, 0.6])
        manager.publishMuteLevelsForTesting([0.4, 0.6])
        manager.togglePlayPause()
        XCTAssertFalse(manager.isPlaying)
        XCTAssertFalse(manager.isMeteringEnabledForTesting)
        XCTAssertFalse(manager.hasActiveMeterTimerForTesting)
        XCTAssertTrue(manager.meter.levels.isEmpty)
        XCTAssertEqual(manager.readMuteLevelsForTesting(count: 2), [0, 0])

        // Retomar em primeiro plano e depois fechar tela medidora (`endMetering`).
        manager.togglePlayPause()
        XCTAssertTrue(manager.isMeteringEnabledForTesting)
        XCTAssertTrue(manager.hasActiveMeterTimerForTesting)

        manager.meter.update([0.3, 0.3])
        manager.publishMuteLevelsForTesting([0.3, 0.3])
        manager.endMetering()
        XCTAssertFalse(manager.isMeteringEnabledForTesting)
        XCTAssertFalse(manager.hasActiveMeterTimerForTesting)
        XCTAssertTrue(manager.meter.levels.isEmpty)
        XCTAssertEqual(manager.readMuteLevelsForTesting(count: 2), [0, 0])
    }

    @MainActor
    func testAudioPlayerManagerBeginMeteringInBackgroundStaysDisabledUntilForeground() throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: false, notificationCenter: NotificationCenter())
        let manager = AudioPlayerManager(lifecycle: coordinator)
        let url = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 96_000)
        let track = DriveItem(id: "track-lc-bg-meter", name: "BgMeter.caf", mimeType: "audio/x-caf", size: 1024, folderName: nil)
        let avPlayer = AVQueuePlayer(items: [AVPlayerItem(url: url)])

        manager.attachPlayerForTesting(avPlayer, track: track, duration: 2.0)
        defer {
            if manager.isPlaying { manager.togglePlayPause() }
            manager.endMetering()
        }

        // Tocando em segundo plano: beginMetering mantém DSP e timer desligados.
        manager.togglePlayPause()
        XCTAssertTrue(manager.isPlaying)
        manager.beginMetering()
        XCTAssertFalse(manager.isMeteringEnabledForTesting)
        XCTAssertFalse(manager.hasActiveMeterTimerForTesting)

        // Ao entrar em primeiro plano: ativa DSP e timer com tolerância configurada.
        coordinator.setForeground(true)
        XCTAssertTrue(manager.isMeteringEnabledForTesting)
        XCTAssertTrue(manager.hasActiveMeterTimerForTesting)
        XCTAssertGreaterThan(try XCTUnwrap(manager.meterTimerToleranceForTesting), 0)
    }

    @MainActor
    func testAudioPlayerManagerPreviousTrackInBackgroundRestartsCurrentTrackUsingLiveTime() async throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: false, notificationCenter: NotificationCenter())
        let manager = AudioPlayerManager(lifecycle: coordinator)
        let url = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 240_000)
        let track1 = DriveItem(id: "track-lc-prev-1", name: "Track1.caf", mimeType: "audio/x-caf", size: 1024, folderName: nil)
        let track2 = DriveItem(id: "track-lc-prev-2", name: "Track2.caf", mimeType: "audio/x-caf", size: 1024, folderName: nil)
        let avPlayer = AVQueuePlayer(items: [AVPlayerItem(url: url)])

        manager.attachPlayerForTesting(avPlayer, track: track2, duration: 5.0, queue: [track1, track2], currentIndex: 1)
        XCTAssertFalse(manager.hasActiveTimeObserverForTesting)

        _ = await avPlayer.seek(to: CMTime(seconds: 4.0, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        manager.setCurrentTimeForTesting(0.0)

        await manager.previousTrack()

        XCTAssertEqual(manager.currentIndex, 1)
        XCTAssertEqual(manager.currentTrack?.id, track2.id)
        XCTAssertEqual(manager.currentTime, 0.0, accuracy: 0.1)
        XCTAssertFalse(manager.hasActiveTimeObserverForTesting)
    }

    @MainActor
    func testAudioPlayerManagerProactiveTokenRefreshInBackgroundUsesLiveTime() async throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: false, notificationCenter: NotificationCenter())
        let manager = AudioPlayerManager(lifecycle: coordinator)
        let url = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 240_000)
        let track = DriveItem(id: "track-lc-token", name: "Token.caf", mimeType: "audio/x-caf", size: 1024, folderName: nil)
        let avPlayer = AVQueuePlayer(items: [AVPlayerItem(url: url)])

        manager.attachPlayerForTesting(avPlayer, track: track, duration: 5.0)
        manager.setIsPlayingForTesting(true)
        XCTAssertFalse(manager.hasActiveTimeObserverForTesting)

        _ = await avPlayer.seek(to: CMTime(seconds: 3.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        manager.setCurrentTimeForTesting(0.0)
        manager.proactiveTokenRefreshMarginForTesting = 180

        var capturedResumeAt: Double?
        manager.reloadStreamOverrideForTesting = { resumeAt, _, _ in
            capturedResumeAt = resumeAt
            manager.setStreamTokenExpiryForTesting(Date().addingTimeInterval(3600))
            return true
        }

        manager.setStreamTokenExpiryForTesting(Date().addingTimeInterval(180.05))
        let refreshed = try await waitUntil { capturedResumeAt != nil }

        XCTAssertTrue(refreshed)
        XCTAssertEqual(capturedResumeAt ?? -1, 3.5, accuracy: 0.15)
        XCTAssertEqual(manager.currentTime, 3.5, accuracy: 0.15)
        XCTAssertFalse(manager.hasActiveTimeObserverForTesting)
    }

    @MainActor
    func testAudioPlayerManagerStallWatchdogInBackgroundUsesLiveTimeAndUpdatesRecoveryPositions() async throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: false, notificationCenter: NotificationCenter())
        let manager = AudioPlayerManager(lifecycle: coordinator)
        let url = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 240_000)
        let track = DriveItem(id: "track-lc-stall", name: "Stall.caf", mimeType: "audio/x-caf", size: 1024, folderName: nil)
        let avPlayer = AVQueuePlayer(items: [AVPlayerItem(url: url)])

        manager.attachPlayerForTesting(avPlayer, track: track, duration: 5.0)
        manager.setIsPlayingForTesting(true)
        manager.stallWatchdogTimeoutForTesting = .milliseconds(40)
        manager.forceStallWatchdogTimeoutExecutionForTesting = true
        manager.setStreamTokenExpiryForTesting(Date().addingTimeInterval(1800))

        _ = await avPlayer.seek(to: CMTime(seconds: 3.25, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        manager.setCurrentTimeForTesting(0.0)

        var capturedResumeAt: Double?
        manager.reloadStreamOverrideForTesting = { resumeAt, _, _ in
            capturedResumeAt = resumeAt
            return true
        }

        manager.triggerStallWatchdogForTesting()
        let reloaded = try await waitUntil { capturedResumeAt != nil }

        XCTAssertTrue(reloaded)
        XCTAssertEqual(capturedResumeAt ?? -1, 3.25, accuracy: 0.15)
        XCTAssertEqual(manager.lastStallRecoveryPositionForTesting ?? -1, 3.25, accuracy: 0.15)
        XCTAssertEqual(manager.streamRecoveryPositionForTesting ?? -1, 3.25, accuracy: 0.15)
        XCTAssertFalse(manager.hasActiveTimeObserverForTesting)
    }

    @MainActor
    func testAudioPlayerManagerPlaybackFailureInBackgroundUsesLiveTimeForGuardAndReload() async throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: false, notificationCenter: NotificationCenter())
        let manager = AudioPlayerManager(lifecycle: coordinator)
        let url = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 144_000)
        let track = DriveItem(id: "track-lc-fail", name: "Fail.caf", mimeType: "audio/x-caf", size: 1024, folderName: nil)
        let avPlayer = AVQueuePlayer(items: [AVPlayerItem(url: url)])

        manager.attachPlayerForTesting(avPlayer, track: track, duration: 3.0)
        manager.setIsPlayingForTesting(true)
        manager.setStreamTokenExpiryForTesting(Date().addingTimeInterval(1800))
        // Guarda de 30 s: 0.0 <= -29 + 30 (1.0), mas o tempo real 2.0 > 1.0 permite recuperação.
        manager.setStreamRecoveryPositionForTesting(-29.0)

        _ = await avPlayer.seek(to: CMTime(seconds: 2.0, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        manager.setCurrentTimeForTesting(0.0)

        var reloadCalls = 0
        var capturedResumeAt: Double?
        manager.reloadStreamOverrideForTesting = { resumeAt, _, _ in
            reloadCalls += 1
            capturedResumeAt = resumeAt
            return true
        }

        await manager.triggerPlaybackFailureForTesting("Erro transitório")

        XCTAssertEqual(reloadCalls, 1)
        XCTAssertEqual(capturedResumeAt ?? -1, 2.0, accuracy: 0.15)
        XCTAssertEqual(manager.streamRecoveryPositionForTesting ?? -1, 2.0, accuracy: 0.15)

        // Com tempo em cache artificialmente alto mas tempo real ainda em 2.0 s, a guarda de 30 s bloqueia novo reload.
        manager.setCurrentTimeForTesting(50.0)
        await manager.triggerPlaybackFailureForTesting("Erro repetido")

        XCTAssertEqual(reloadCalls, 1)
        XCTAssertFalse(manager.isPlaying)
        XCTAssertEqual(manager.errorMessage, "Erro repetido")
    }

    @MainActor
    func testAudioPlayerManagerMediaServicesResetInBackgroundSavesLiveTimeAndPreservesCachedWithoutPlayer() async throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: false, notificationCenter: NotificationCenter())
        let manager = AudioPlayerManager(lifecycle: coordinator)
        let url = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 144_000)
        let track = DriveItem(id: "track-lc-reset", name: "Reset.caf", mimeType: "audio/x-caf", size: 1024, folderName: nil)
        let avPlayer = AVQueuePlayer(items: [AVPlayerItem(url: url)])

        manager.attachPlayerForTesting(avPlayer, track: track, duration: 3.0)
        _ = await avPlayer.seek(to: CMTime(seconds: 1.75, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        manager.setCurrentTimeForTesting(0.0)

        manager.audioSessionMediaServicesWereReset()

        XCTAssertFalse(manager.hasActivePlayerForTesting)
        XCTAssertEqual(manager.pendingResumeTimeForTesting ?? -1, 1.75, accuracy: 0.15)
        XCTAssertEqual(manager.currentTime, 1.75, accuracy: 0.15)
        XCTAssertEqual(manager.livePlaybackTime(), 1.75, accuracy: 0.15)

        struct DecodedSession: Decodable {
            let time: Double
        }
        let data = try XCTUnwrap(UserDefaults.standard.data(forKey: "playerSession.v1"))
        let saved = try JSONDecoder().decode(DecodedSession.self, from: data)
        XCTAssertEqual(saved.time, 1.75, accuracy: 0.15)
    }

    // MARK: - Surround714Player & Surround714Decoder

    @MainActor
    func testSurround714SuspendsTimerInBackgroundAndRestoresInForeground() throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let player = Surround714Player(lifecycle: coordinator)
        player.engineStarter = { _ in }

        let reader = try makeValid714Reader()
        player.finishLoading(make714Pair(), reader: reader, autoplay: true)

        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.hasActiveTimerForTesting)

        coordinator.setForeground(false)
        XCTAssertTrue(player.isPlaying)
        XCTAssertFalse(player.hasActiveTimerForTesting)

        coordinator.setForeground(true)
        XCTAssertTrue(player.hasActiveTimerForTesting)
    }

    @MainActor
    func testSurround714TimerSetsToleranceForEnergyCoalescing() throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let player = Surround714Player(lifecycle: coordinator)
        player.engineStarter = { _ in }

        let reader = try makeValid714Reader()
        player.finishLoading(make714Pair(), reader: reader, autoplay: true)
        defer { player.pause() }

        let tolerance = try XCTUnwrap(player.timerToleranceForTesting)
        XCTAssertGreaterThan(tolerance, 0)
        XCTAssertEqual(tolerance, 0.05, accuracy: 0.0001)

        coordinator.setForeground(false)
        XCTAssertNil(player.timerToleranceForTesting)

        coordinator.setForeground(true)
        XCTAssertEqual(try XCTUnwrap(player.timerToleranceForTesting), 0.05, accuracy: 0.0001)
    }

    @MainActor
    func testSurround714MeteringRequiresClientPlayingAndForeground() throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let player = Surround714Player(lifecycle: coordinator)
        player.engineStarter = { _ in }

        let reader = try makeValid714Reader()
        player.finishLoading(make714Pair(), reader: reader, autoplay: true)

        // Sem painel Palco aberto (`meteringClients == 0`), a medição permanece desligada.
        XCTAssertFalse(player.isMeteringActiveForTesting)
        XCTAssertFalse(player.decoderForTesting.isMeteringEnabled)

        // Ao abrir o Palco tocando em primeiro plano, ativa a medição.
        player.beginMetering()
        XCTAssertTrue(player.isMeteringActiveForTesting)
        XCTAssertTrue(player.decoderForTesting.isMeteringEnabled)

        // Segundo plano desliga e limpa o medidor.
        player.meter.update(Array(repeating: 0.5, count: 12))
        coordinator.setForeground(false)
        XCTAssertFalse(player.isMeteringActiveForTesting)
        XCTAssertFalse(player.decoderForTesting.isMeteringEnabled)
        XCTAssertTrue(player.meter.levels.isEmpty)

        // Volta ao primeiro plano com Palco ainda visível: reativa.
        coordinator.setForeground(true)
        XCTAssertTrue(player.isMeteringActiveForTesting)
        XCTAssertTrue(player.decoderForTesting.isMeteringEnabled)

        // Trocar para Capa (`endMetering`) desliga novamente.
        player.endMetering()
        XCTAssertFalse(player.isMeteringActiveForTesting)
        XCTAssertFalse(player.decoderForTesting.isMeteringEnabled)
    }

    @MainActor
    func testSurround714DecoderSkipsRMSWhenMeteringDisabledAndComputesWhenEnabled() async throws {
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)

        let format = try makeFormat(channels: 12, sampleRate: 48_000)
        engine.connect(node, to: engine.mainMixerNode, format: format)

        let decoder = Surround714Decoder(playerNode: node)
        let reader = try makeValid714Reader(frames: 4096)
        decoder.setFormat(format)
        decoder.setReader(reader)

        let rmsCount = OSAllocatedUnfairLock(initialState: 0)
        let levelsCount = OSAllocatedUnfairLock(initialState: 0)
        decoder.onRMSComputed = { rmsCount.withLock { $0 += 1 } }
        decoder.onLevels = { _ in levelsCount.withLock { $0 += 1 } }

        // Desligado por padrão: zero RMS e zero callbacks de níveis.
        decoder.setMeteringEnabled(false)
        decoder.start(at: 0, play: false)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(rmsCount.withLock { $0 }, 0)
        XCTAssertEqual(levelsCount.withLock { $0 }, 0)

        // Ligado: calcula RMS ao agendar os buffers.
        decoder.setMeteringEnabled(true)
        decoder.start(at: 0, play: false)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertGreaterThan(rmsCount.withLock { $0 }, 0)
    }

    @MainActor
    func testSurround714IgnoresUnrelatedUserDefaultsAndUpdatesOnVolumeBoostChange() async throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let mainPlayer = AudioPlayerManager(lifecycle: coordinator)
        let surround = Surround714Player(lifecycle: coordinator)

        var pushGainsCalls = 0
        surround.onPushGainsForTesting = { pushGainsCalls += 1 }

        // Escritas não relacionadas no UserDefaults não devem disparar pushGains().
        let unrelatedKey = "test.unrelated.key.\(UUID().uuidString)"
        UserDefaults.standard.set("valor", forKey: unrelatedKey)
        defer { UserDefaults.standard.removeObject(forKey: unrelatedKey) }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(pushGainsCalls, 0)

        // Alterar volumeBoostDB no AudioPlayerManager dispara pushGains() imediatamente.
        mainPlayer.volumeBoostDB = 6
        XCTAssertEqual(pushGainsCalls, 1)

        // Atribuir o mesmo valor não dispara notificação duplicada.
        mainPlayer.volumeBoostDB = 6
        XCTAssertEqual(pushGainsCalls, 1)
    }

    // MARK: - StemsPlayer

    @MainActor
    func testStemsPlayerSuspendsTimeObserverInBackgroundAndRestoresInForeground() async {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let item = DriveItem(id: "stems-lc-1", name: "Musica [stems].m4a", mimeType: "audio/mp4", size: 1024, folderName: nil)
        let track = StemsTrack(item: item)
        let loaded = makeLoadedStems(for: track)

        let player = StemsPlayer(lifecycle: coordinator) { _ in loaded }
        XCTAssertFalse(player.hasActiveTimeObserverForTesting)

        player.play(track, in: [track])
        await Task.yield()
        await Task.yield()

        XCTAssertTrue(player.isReady)
        XCTAssertTrue(player.hasActiveTimeObserverForTesting)

        coordinator.setForeground(false)
        XCTAssertFalse(player.hasActiveTimeObserverForTesting)

        coordinator.setForeground(true)
        XCTAssertTrue(player.hasActiveTimeObserverForTesting)
    }

    // MARK: - ComparePlayer

    @MainActor
    func testComparePlayerSuspendsClockInBackgroundKeepsEndObserversAndStopsAtEnd() async throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let compare = ComparePlayer(lifecycle: coordinator)
        let shortURL = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 48_000)
        let longURL = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 96_000)

        await compare.load(urls: [shortURL, longURL])
        XCTAssertTrue(compare.hasActiveClockObserverForTesting)
        XCTAssertTrue(compare.hasActiveBoundaryObserverForTesting)
        XCTAssertEqual(compare.endObserverCountForTesting, 2)

        compare.togglePlay()
        XCTAssertTrue(compare.isPlaying)

        // Em segundo plano: remove o polling periódico, mantém detecção de fim ativa.
        coordinator.setForeground(false)
        XCTAssertFalse(compare.hasActiveClockObserverForTesting)
        XCTAssertTrue(compare.hasActiveBoundaryObserverForTesting)
        XCTAssertEqual(compare.endObserverCountForTesting, 2)

        // Troca de lado em segundo plano mantém o boundary observer no novo player audível sem religar o relógio.
        compare.select(1)
        XCTAssertFalse(compare.hasActiveClockObserverForTesting)
        XCTAssertTrue(compare.hasActiveBoundaryObserverForTesting)

        // Fim da faixa em segundo plano para ambos os players.
        let audibleItem = try XCTUnwrap(compare.audibleItemForTesting)
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: audibleItem)
        XCTAssertFalse(compare.isPlaying)
        XCTAssertEqual(compare.currentTime, compare.duration, accuracy: 0.01)

        // Ao voltar ao primeiro plano, o relógio periódico é reanexado.
        coordinator.setForeground(true)
        XCTAssertTrue(compare.hasActiveClockObserverForTesting)

        compare.stop()
        XCTAssertFalse(compare.hasActiveClockObserverForTesting)
        XCTAssertFalse(compare.hasActiveBoundaryObserverForTesting)
        XCTAssertEqual(compare.endObserverCountForTesting, 0)
    }

    @MainActor
    func testComparePlayerTogglePlayAndMediaServicesResetInBackgroundUseLiveTime() async throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: false, notificationCenter: NotificationCenter())
        let compare = ComparePlayer(lifecycle: coordinator)
        defer { compare.stop() }
        let urlA = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 96_000)
        let urlB = try makeTempAudioFile(channels: 2, sampleRate: 48_000, frames: 96_000)

        await compare.load(urls: [urlA, urlB])
        XCTAssertFalse(compare.hasActiveClockObserverForTesting)

        let audible = try XCTUnwrap(compare.audiblePlayerForTesting)
        _ = await audible.seek(to: CMTime(seconds: 1.8, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        compare.setCurrentTimeForTesting(0.0)

        compare.togglePlay()
        XCTAssertTrue(compare.isPlaying)
        XCTAssertEqual(compare.currentTime, 0.0, accuracy: 0.05)
        XCTAssertFalse(compare.hasActiveClockObserverForTesting)

        compare.togglePlay()
        XCTAssertFalse(compare.isPlaying)
        _ = await audible.seek(to: CMTime(seconds: 1.25, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        compare.setCurrentTimeForTesting(0.0)

        compare.audioSessionMediaServicesWereReset()
        XCTAssertFalse(compare.isPlaying)
        XCTAssertTrue(compare.playerObjectIDsForTesting.isEmpty)
        XCTAssertEqual(compare.currentTime, 1.25, accuracy: 0.15)
        XCTAssertEqual(compare.livePlaybackTime(), 1.25, accuracy: 0.15)
    }
}
