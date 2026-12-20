import AVFoundation
import Foundation
import XCTest
@testable import Drive71Player

@MainActor
private final class SpyRemoteCommandTarget: RemoteCommandTarget {
    private(set) var playCount = 0
    private(set) var pauseCount = 0
    private(set) var toggleCount = 0
    private(set) var nextCount = 0
    private(set) var previousCount = 0
    private(set) var seekTargets: [Double] = []

    func remotePlay() { playCount += 1 }
    func remotePause() { pauseCount += 1 }
    func remoteToggle() { toggleCount += 1 }
    func remoteNext() { nextCount += 1 }
    func remotePrevious() { previousCount += 1 }
    func remoteSeek(to seconds: Double) { seekTargets.append(seconds) }
}

@MainActor
final class PlaybackIntentTransportTests: XCTestCase {
    private static let sessionKey = "playerSession.v1"
    private static let fixturesFolder = "TestFixtures-PlaybackIntentTransport"

    private var auth: GoogleAuthService!
    private var offline: OfflineManager!
    private var player: AudioPlayerManager!
    private var savedKeepMixer: Any?

    override func setUpWithError() throws {
        try super.setUpWithError()
        savedKeepMixer = UserDefaults.standard.object(forKey: "keepMixerBetweenTracks")
        UserDefaults.standard.removeObject(forKey: Self.sessionKey)

        auth = GoogleAuthService()
        offline = OfflineManager()
        player = AudioPlayerManager()
        player.bind(auth: auth, offline: offline)
    }

    override func tearDownWithError() throws {
        if let player, player.isPlaying {
            player.togglePlayPause()
        }
        player = nil
        if let offline {
            let dir = offline.documentsDir.appendingPathComponent(Self.fixturesFolder, isDirectory: true)
            try? FileManager.default.removeItem(at: dir)
        }
        offline = nil
        auth = nil
        UserDefaults.standard.removeObject(forKey: Self.sessionKey)
        if let savedKeepMixer {
            UserDefaults.standard.set(savedKeepMixer, forKey: "keepMixerBetweenTracks")
        } else {
            UserDefaults.standard.removeObject(forKey: "keepMixerBetweenTracks")
        }
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func makeSilentWAVTrack(id: String, filename: String, durationSeconds: Double = 0.25) throws -> (DriveItem, URL) {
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
        data.appendLittleEndian(UInt16(1)) // PCM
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

    private func makeFreshColdLaunchPlayer() -> AudioPlayerManager {
        let fresh = AudioPlayerManager()
        fresh.bind(auth: auth, offline: offline)
        return fresh
    }

    // MARK: - remoteOverride routing

    func testExternalTransportRoutesToRemoteOverrideWithoutPostingMainPlayerWillPlay() async {
        let spy = SpyRemoteCommandTarget()
        player.remoteOverride = spy

        final class Counter: @unchecked Sendable { var count = 0 }
        let mainPlayerWillPlay = Counter()
        let token = NotificationCenter.default.addObserver(
            forName: .mainPlayerWillPlay,
            object: nil,
            queue: .main
        ) { _ in
            mainPlayerWillPlay.count += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }

        await player.handleExternalTogglePlayPause()
        await player.handleExternalNextTrack()
        await player.handleExternalPreviousTrack()

        XCTAssertEqual(spy.toggleCount, 1)
        XCTAssertEqual(spy.nextCount, 1)
        XCTAssertEqual(spy.previousCount, 1)
        XCTAssertEqual(mainPlayerWillPlay.count, 0)
        XCTAssertFalse(player.isPlaying)
        XCTAssertNil(player.currentTrack)
        XCTAssertTrue(player.remoteOverride === spy)
    }

    // MARK: - Deferred playback sequencing & saved mix

    func testPlayInOrderInstallsTapAndStartsPlaybackBeforeReturning() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "wav-1", filename: "track1.wav")
        player.keepMixerBetweenTracks = false

        await player.playInOrder(list: [track1])

        XCTAssertEqual(player.currentTrack?.id, track1.id)
        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.hasActivePlayerForTesting)
        XCTAssertTrue(player.hasInstalledAudioMixForTesting)
        XCTAssertFalse(player.isWaitingForDeferredPlayForTesting)
        XCTAssertGreaterThan(player.activePlayerRateForTesting, 0)
    }

    func testLoadAndPlayCurrentAppliesSavedMixBeforeStartingPlayback() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "wav-mix-1", filename: "mix1.wav")
        let (track2, _) = try makeSilentWAVTrack(id: "wav-mix-2", filename: "mix2.wav")
        player.keepMixerBetweenTracks = true

        await player.playInOrder(list: [track1, track2])

        // Aguarda a fase em segundo plano preencher os rótulos dos canais da faixa 1 para salvar o mix.
        for _ in 0..<40 where player.channelLabels.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(player.channelLabels.isEmpty)

        player.toggleMute(channel: 0)
        XCTAssertEqual(player.mutedChannels, [0])

        await player.play(track: track2, in: [track1, track2])

        // Assim que retorna, o mixer guardado já foi reaplicado, o tap instalado e o play() iniciado.
        XCTAssertEqual(player.currentTrack?.id, track2.id)
        XCTAssertEqual(player.mutedChannels, [0])
        XCTAssertTrue(player.hasInstalledAudioMixForTesting)
        XCTAssertFalse(player.isWaitingForDeferredPlayForTesting)
        XCTAssertGreaterThan(player.activePlayerRateForTesting, 0)
    }

    // MARK: - loadGeneration cancellation

    func testStaleLoadGenerationDoesNotStartPlayback() async throws {
        let (track1, url1) = try makeSilentWAVTrack(id: "wav-gen-1", filename: "gen1.wav")
        let (track2, _) = try makeSilentWAVTrack(id: "wav-gen-2", filename: "gen2.wav")

        await player.playInOrder(list: [track1, track2])
        let staleGeneration = player.currentLoadGenerationForTesting

        await player.nextTrack()
        XCTAssertEqual(player.currentTrack?.id, track2.id)
        XCTAssertGreaterThan(player.currentLoadGenerationForTesting, staleGeneration)

        let staleAsset = AVURLAsset(url: url1)
        let started = await player.invokeStartupPhaseForTesting(
            asset: staleAsset,
            trackID: track1.id,
            generation: staleGeneration
        )
        XCTAssertFalse(started)
        XCTAssertEqual(player.currentTrack?.id, track2.id)
    }

    // MARK: - Cold-launch session restore

    func testColdLaunchExternalTogglePlayPauseRestoresSessionAndStartsPlaybackBeforeReturning() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "wav-cold-1", filename: "cold1.wav")
        let (track2, _) = try makeSilentWAVTrack(id: "wav-cold-2", filename: "cold2.wav")

        await player.playInOrder(list: [track1, track2])
        player.togglePlayPause() // pausa e salva sessão

        let coldPlayer = makeFreshColdLaunchPlayer()
        XCTAssertNil(coldPlayer.currentTrack)
        XCTAssertTrue(coldPlayer.queue.isEmpty)
        XCTAssertFalse(coldPlayer.hasActivePlayerForTesting)

        await coldPlayer.handleExternalTogglePlayPause()
        defer { if coldPlayer.isPlaying { coldPlayer.togglePlayPause() } }

        XCTAssertEqual(coldPlayer.currentTrack?.id, track1.id)
        XCTAssertTrue(coldPlayer.isPlaying)
        XCTAssertTrue(coldPlayer.hasActivePlayerForTesting)
        XCTAssertTrue(coldPlayer.hasInstalledAudioMixForTesting)
        XCTAssertFalse(coldPlayer.isWaitingForDeferredPlayForTesting)
        XCTAssertGreaterThan(coldPlayer.activePlayerRateForTesting, 0)
    }

    func testColdLaunchExternalNextTrackRestoresSessionAdvancesAndStartsPlaybackBeforeReturning() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "wav-next-1", filename: "next1.wav")
        let (track2, _) = try makeSilentWAVTrack(id: "wav-next-2", filename: "next2.wav")

        await player.playInOrder(list: [track1, track2])
        player.togglePlayPause() // salva sessão no índice 0

        let coldPlayer = makeFreshColdLaunchPlayer()
        await coldPlayer.handleExternalNextTrack()
        defer { if coldPlayer.isPlaying { coldPlayer.togglePlayPause() } }

        XCTAssertEqual(coldPlayer.currentIndex, 1)
        XCTAssertEqual(coldPlayer.currentTrack?.id, track2.id)
        XCTAssertTrue(coldPlayer.isPlaying)
        XCTAssertTrue(coldPlayer.hasActivePlayerForTesting)
        XCTAssertFalse(coldPlayer.isWaitingForDeferredPlayForTesting)
        XCTAssertGreaterThan(coldPlayer.activePlayerRateForTesting, 0)
    }

    func testColdLaunchExternalPreviousTrackRestoresSessionRewindsToPreviousTrackAndStartsPlayback() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "wav-prev-1", filename: "prev1.wav")
        let (track2, _) = try makeSilentWAVTrack(id: "wav-prev-2", filename: "prev2.wav")

        await player.play(track: track2, in: [track1, track2])
        player.setCurrentTimeForTesting(0)
        player.togglePlayPause() // salva sessão no índice 1, tempo 0

        let coldPlayer = makeFreshColdLaunchPlayer()
        await coldPlayer.handleExternalPreviousTrack()
        defer { if coldPlayer.isPlaying { coldPlayer.togglePlayPause() } }

        XCTAssertEqual(coldPlayer.currentIndex, 0)
        XCTAssertEqual(coldPlayer.currentTrack?.id, track1.id)
        XCTAssertTrue(coldPlayer.isPlaying)
        XCTAssertTrue(coldPlayer.hasActivePlayerForTesting)
        XCTAssertFalse(coldPlayer.isWaitingForDeferredPlayForTesting)
        XCTAssertGreaterThan(coldPlayer.activePlayerRateForTesting, 0)
    }

    func testColdLaunchExternalPreviousTrackPastThreeSecondsRestartsCurrentTrackAndPlays() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "wav-prev3-1", filename: "prev3_1.wav")
        let (track2, _) = try makeSilentWAVTrack(id: "wav-prev3-2", filename: "prev3_2.wav")

        await player.play(track: track2, in: [track1, track2])
        player.setCurrentTimeForTesting(45)
        player.togglePlayPause() // salva sessão no índice 1, tempo 45s

        let coldPlayer = makeFreshColdLaunchPlayer()
        await coldPlayer.handleExternalPreviousTrack()
        defer { if coldPlayer.isPlaying { coldPlayer.togglePlayPause() } }

        XCTAssertEqual(coldPlayer.currentIndex, 1)
        XCTAssertEqual(coldPlayer.currentTrack?.id, track2.id)
        XCTAssertTrue(coldPlayer.isPlaying)
        XCTAssertTrue(coldPlayer.hasActivePlayerForTesting)
        XCTAssertFalse(coldPlayer.isWaitingForDeferredPlayForTesting)
        XCTAssertGreaterThan(coldPlayer.activePlayerRateForTesting, 0)
    }

    // MARK: - Expired streaming token reload

    func testExternalTogglePlayPauseAwaitsExpiredTokenStreamReloadBeforeReturning() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "wav-tok-1", filename: "tok1.wav")
        await player.playInOrder(list: [track1])
        player.togglePlayPause()
        XCTAssertFalse(player.isPlaying)

        player.setStreamTokenExpiryForTesting(Date().addingTimeInterval(-60))
        var reloadCompleted = false
        var requestedPlay = false
        player.reloadStreamOverrideForTesting = { _, play, _ in
            try? await Task.sleep(for: .milliseconds(50))
            requestedPlay = play
            reloadCompleted = true
            return true
        }

        await player.handleExternalTogglePlayPause()

        XCTAssertTrue(reloadCompleted)
        XCTAssertTrue(requestedPlay)
        XCTAssertTrue(player.isPlaying)
    }

    func testExternalTogglePlayPauseWithFailedExpiredTokenReloadResetsPlayingState() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "wav-tok-fail", filename: "tokfail.wav")
        await player.playInOrder(list: [track1])
        player.togglePlayPause()

        player.setStreamTokenExpiryForTesting(Date().addingTimeInterval(-60))
        player.reloadStreamOverrideForTesting = { _, _, _ in
            try? await Task.sleep(for: .milliseconds(20))
            return false
        }

        await player.handleExternalTogglePlayPause()

        XCTAssertFalse(player.isPlaying)
        XCTAssertNotNil(player.errorMessage)
    }

    // MARK: - Spatial A/B transition guards (cherry-picked from #60)

    func testSpatialSwitchTaskIsCancelledAndVolumeRestoredOnTrackSwitch() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "wav-sp-1", filename: "sp1.wav", durationSeconds: 5.0)
        let (track2, _) = try makeSilentWAVTrack(id: "wav-sp-2", filename: "sp2.wav", durationSeconds: 5.0)

        await player.playInOrder(list: [track1, track2])
        for _ in 0..<40 where !player.isPlayerTimeControlPlayingForTesting {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(player.isPlayerTimeControlPlayingForTesting)

        player.toggleSpatialAB()
        XCTAssertTrue(player.hasSpatialSwitchTaskForTesting)
        try await Task.sleep(for: .milliseconds(40))

        await player.play(track: track2, in: [track1, track2])

        XCTAssertEqual(player.currentTrack?.id, track2.id)
        XCTAssertFalse(player.hasSpatialSwitchTaskForTesting)
        XCTAssertEqual(player.activePlayerVolumeForTesting ?? -1, 1.0, accuracy: 0.001)
        XCTAssertTrue(player.spatialAllowed)

        for _ in 0..<40 where !player.isPlayerTimeControlPlayingForTesting {
            try await Task.sleep(for: .milliseconds(25))
        }
        player.toggleSpatialAB()
        XCTAssertFalse(player.spatialAllowed)
        XCTAssertTrue(player.hasSpatialSwitchTaskForTesting)
    }

    func testSpatialSwitchTaskIsCancelledAndVolumeRestoredOnStreamReload() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "wav-sp-reload", filename: "spreload.wav", durationSeconds: 5.0)

        await player.playInOrder(list: [track1])
        for _ in 0..<40 where !player.isPlayerTimeControlPlayingForTesting {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(player.isPlayerTimeControlPlayingForTesting)

        player.toggleSpatialAB()
        XCTAssertTrue(player.hasSpatialSwitchTaskForTesting)
        try await Task.sleep(for: .milliseconds(40))

        player.togglePlayPause()
        player.setStreamTokenExpiryForTesting(Date().addingTimeInterval(-60))
        player.reloadStreamOverrideForTesting = { _, _, _ in true }

        await player.handleExternalTogglePlayPause()

        XCTAssertFalse(player.hasSpatialSwitchTaskForTesting)
        XCTAssertEqual(player.activePlayerVolumeForTesting ?? -1, 1.0, accuracy: 0.001)
    }

    // MARK: - Studio handoff cancels pending loads (cherry-picked from #60)

    func testSurround714WillPlayCancelsPendingLoadWhileNotPlaying() async throws {
        let pendingTask = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(10))
        }
        defer { pendingTask.cancel() }

        player.setLoadTaskForTesting(pendingTask)
        let generationBefore = player.currentLoadGenerationForTesting
        XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(player.hasActiveLoadTaskForTesting)

        NotificationCenter.default.post(name: .surround714WillPlay, object: nil)
        for _ in 0..<40 where player.hasActiveLoadTaskForTesting {
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertFalse(player.hasActiveLoadTaskForTesting)
        XCTAssertTrue(pendingTask.isCancelled)
        XCTAssertGreaterThan(player.currentLoadGenerationForTesting, generationBefore)
        XCTAssertFalse(player.isLoading)
        XCTAssertFalse(player.isPlaying)
    }

    func testStemsWillPlayCancelsPendingLoadWhileNotPlaying() async throws {
        let pendingTask = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(10))
        }
        defer { pendingTask.cancel() }

        player.setLoadTaskForTesting(pendingTask)
        let generationBefore = player.currentLoadGenerationForTesting
        XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(player.hasActiveLoadTaskForTesting)

        NotificationCenter.default.post(name: .stemsWillPlay, object: nil)
        for _ in 0..<40 where player.hasActiveLoadTaskForTesting {
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertFalse(player.hasActiveLoadTaskForTesting)
        XCTAssertTrue(pendingTask.isCancelled)
        XCTAssertGreaterThan(player.currentLoadGenerationForTesting, generationBefore)
        XCTAssertFalse(player.isLoading)
        XCTAssertFalse(player.isPlaying)
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
