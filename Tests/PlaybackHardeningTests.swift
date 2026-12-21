import AVFoundation
import Foundation
import XCTest
@testable import Octo

@MainActor
final class PlaybackHardeningTests: XCTestCase {
    private static let sessionKey = "playerSession.v1"
    private static let fixturesFolder = "TestFixtures-PlaybackHardening"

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

    private func makeSilentWAVTrack(
        id: String,
        filename: String,
        durationSeconds: Double = 3.0
    ) throws -> (DriveItem, URL) {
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

    private static func silentWAVData(
        durationSeconds: Double,
        sampleRate: UInt32 = 44_100,
        channels: UInt16 = 2
    ) -> Data {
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

    private func waitUntil(
        timeoutMilliseconds: Int = 2000,
        condition: () -> Bool
    ) async throws -> Bool {
        let steps = max(1, timeoutMilliseconds / 20)
        for _ in 0..<steps {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Espera o AVQueuePlayer realmente tocar e os eventos KVO pendentes (`timeControlStatus`
    /// → `.playing`) serem processados. Sem isso, o `.playing` chegava DEPOIS do stall simulado
    /// e cancelava o watchdog antes do timeout, e os testes falhavam no simulador do CI.
    private func waitForSteadyPlayback() async throws {
        let playing = try await waitUntil(timeoutMilliseconds: 2000) {
            self.player.activePlayerRateForTesting > 0 && !self.player.isWaitingForDeferredPlayForTesting
        }
        XCTAssertTrue(playing, "O player não começou a tocar (rate=\(player.activePlayerRateForTesting))")
        try await Task.sleep(for: .milliseconds(150))
    }

    /// Estado do player para as mensagens de falha (ajuda a diagnosticar no log do CI).
    private var playerStateDescription: String {
        "isPlaying=\(player.isPlaying) rate=\(player.activePlayerRateForTesting) " +
        "deferred=\(player.isWaitingForDeferredPlayForTesting) error=\(player.errorMessage ?? "nil") " +
        "watchdog=\(player.hasActiveStallWatchdogForTesting) track=\(player.currentTrack?.id ?? "nil")"
    }

    // MARK: - Stall watchdog

    func testStallWatchdogTriggersBoundedReloadOnStallNotification() async throws {
        let (track, _) = try makeSilentWAVTrack(id: "stall-1", filename: "stall1.wav")
        await player.playInOrder(list: [track])
        try await waitForSteadyPlayback()

        player.stallWatchdogTimeoutForTesting = .milliseconds(60)
        player.forceStallWatchdogTimeoutExecutionForTesting = true
        player.setStreamTokenExpiryForTesting(Date().addingTimeInterval(1800))
        player.setCurrentTimeForTesting(42.0)

        let expectedGeneration = player.currentLoadGenerationForTesting
        var reloadCalls = 0
        var capturedResumeAt: Double?
        var capturedPlay: Bool?
        var capturedGeneration: Int?

        player.reloadStreamOverrideForTesting = { resumeAt, play, generation in
            reloadCalls += 1
            capturedResumeAt = resumeAt
            capturedPlay = play
            capturedGeneration = generation
            return true
        }

        let item = try XCTUnwrap(player.activePlayerItemForTesting)
        NotificationCenter.default.post(name: .AVPlayerItemPlaybackStalled, object: item)

        let reloaded = try await waitUntil(timeoutMilliseconds: 1000) { reloadCalls == 1 }
        XCTAssertTrue(reloaded, playerStateDescription)
        XCTAssertEqual(capturedResumeAt, 42.0)
        XCTAssertEqual(capturedPlay, true)
        XCTAssertEqual(capturedGeneration, expectedGeneration)
        XCTAssertTrue(player.isPlaying)
        XCTAssertNil(player.errorMessage)
    }

    func testStallWatchdogCancelsImmediatelyOnUserPause() async throws {
        let (track, _) = try makeSilentWAVTrack(id: "stall-cancel", filename: "stall_cancel.wav")
        await player.playInOrder(list: [track])

        player.stallWatchdogTimeoutForTesting = .milliseconds(120)
        player.forceStallWatchdogTimeoutExecutionForTesting = true
        player.setStreamTokenExpiryForTesting(Date().addingTimeInterval(1800))

        var reloadCalls = 0
        player.reloadStreamOverrideForTesting = { _, _, _ in
            reloadCalls += 1
            return true
        }

        let item = try XCTUnwrap(player.activePlayerItemForTesting)
        NotificationCenter.default.post(name: .AVPlayerItemPlaybackStalled, object: item)

        let started = try await waitUntil(timeoutMilliseconds: 500) {
            self.player.hasActiveStallWatchdogForTesting
        }
        XCTAssertTrue(started)

        player.togglePlayPause()
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.hasActiveStallWatchdogForTesting)

        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(reloadCalls, 0)
    }

    func testStallWatchdogFallsThroughToFailureAfterRetryCap() async throws {
        let (track, _) = try makeSilentWAVTrack(id: "stall-cap", filename: "stall_cap.wav")
        await player.playInOrder(list: [track])
        try await waitForSteadyPlayback()

        player.stallWatchdogTimeoutForTesting = .milliseconds(40)
        player.maxStallRecoveryAttemptsForTesting = 1
        player.forceStallWatchdogTimeoutExecutionForTesting = true
        player.setStreamTokenExpiryForTesting(Date().addingTimeInterval(1800))
        player.setCurrentTimeForTesting(10.0)

        var reloadCalls = 0
        player.reloadStreamOverrideForTesting = { _, _, _ in
            reloadCalls += 1
            return true
        }

        let item = try XCTUnwrap(player.activePlayerItemForTesting)
        // Tentativa 1: dentro do limite, recupera via reloadStream.
        NotificationCenter.default.post(name: .AVPlayerItemPlaybackStalled, object: item)
        let firstRecovered = try await waitUntil(timeoutMilliseconds: 1000) { reloadCalls == 1 }
        XCTAssertTrue(firstRecovered, playerStateDescription)
        XCTAssertTrue(player.isPlaying)

        // Tentativa 2 no mesmo ponto: excede o limite e cai em handlePlaybackFailure -> failCurrentTrack.
        NotificationCenter.default.post(name: .AVPlayerItemPlaybackStalled, object: item)
        let failed = try await waitUntil(timeoutMilliseconds: 1000) {
            !self.player.isPlaying && self.player.errorMessage != nil
        }
        XCTAssertTrue(failed, playerStateDescription)
        XCTAssertEqual(reloadCalls, 1)
        XCTAssertFalse(player.isPlaying)
        XCTAssertNotNil(player.errorMessage)
    }

    // MARK: - Unexpected pause reconciliation

    func testUnexpectedPauseReconcilesPlayingState() async throws {
        let (track, _) = try makeSilentWAVTrack(id: "unexpected-pause", filename: "unexpected_pause.wav")
        await player.playInOrder(list: [track])

        let ready = try await waitUntil(timeoutMilliseconds: 2000) {
            self.player.activePlayerItemForTesting?.status == .readyToPlay
        }
        XCTAssertTrue(ready)
        XCTAssertTrue(player.isPlaying)

        player.unexpectedPauseGraceForTesting = .milliseconds(40)
        player.pauseUnderlyingPlayerForTesting()

        let reconciled = try await waitUntil(timeoutMilliseconds: 1500) { !self.player.isPlaying }
        XCTAssertTrue(reconciled)
        XCTAssertFalse(player.isPlaying)
    }

    func testAudioSessionInterruptionResumesWithoutUnexpectedPauseConflict() async throws {
        let (track, _) = try makeSilentWAVTrack(id: "interruption-1", filename: "interruption1.wav")
        await player.playInOrder(list: [track])

        let ready = try await waitUntil(timeoutMilliseconds: 2000) {
            self.player.activePlayerItemForTesting?.status == .readyToPlay
        }
        XCTAssertTrue(ready)
        player.unexpectedPauseGraceForTesting = .milliseconds(120)

        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue
            ]
        )
        let pausedForInterruption = try await waitUntil(timeoutMilliseconds: 1000) { !self.player.isPlaying }
        XCTAssertTrue(pausedForInterruption)

        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue
            ]
        )
        let resumed = try await waitUntil(timeoutMilliseconds: 1000) { self.player.isPlaying }
        XCTAssertTrue(resumed)
    }

    // MARK: - Gapless pre-promotion failure & .initial status on promotion

    func testFailedPreloadedGaplessItemIsCanceledAndObserversCleanedUp() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "gapless-1", filename: "gapless1.wav")
        let (track2, url2) = try makeSilentWAVTrack(id: "gapless-2", filename: "gapless2.wav")
        player.gaplessEnabled = true
        await player.playInOrder(list: [track1, track2])
        try await waitForSteadyPlayback()

        let asset2 = AVURLAsset(url: url2)
        let item2 = AVPlayerItem(asset: asset2)
        player.installGaplessNextForTesting(trackID: track2.id, item: item2, asset: asset2)

        XCTAssertTrue(player.hasGaplessNextForTesting)
        XCTAssertTrue(player.hasGaplessObserversForTesting)

        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: item2,
            userInfo: [
                AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(
                    domain: "OctoTest",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Arquivo ilegível"]
                )
            ]
        )

        let canceled = try await waitUntil(timeoutMilliseconds: 1000) {
            !self.player.hasGaplessNextForTesting && !self.player.hasGaplessObserversForTesting
        }
        XCTAssertTrue(canceled)
        XCTAssertEqual(player.currentTrack?.id, track1.id)
        XCTAssertTrue(player.isPlaying, playerStateDescription)
    }

    func testPromotedItemAlreadyFailedTriggersFailureViaInitialObservation() async throws {
        let (track1, _) = try makeSilentWAVTrack(id: "initial-fail-1", filename: "initial_fail1.wav")
        await player.playInOrder(list: [track1])
        XCTAssertTrue(player.isPlaying)

        // Cria um AVPlayerItem que já está em `.failed` antes de anexar os observadores.
        let missingURL = offline.documentsDir
            .appendingPathComponent(Self.fixturesFolder, isDirectory: true)
            .appendingPathComponent("does-not-exist-\(UUID().uuidString).wav")
        let failedItem = AVPlayerItem(asset: AVURLAsset(url: missingURL))
        let probePlayer = AVPlayer(playerItem: failedItem)

        // Sem `defer` aqui: o `defer` nesta função async derrubava o processo de testes no CI
        // ("freed pointer was not the last allocation", erro do runtime de concorrência).
        // A limpeza já é feita logo abaixo, nos dois caminhos.
        let reachedFailed = (try? await waitUntil(timeoutMilliseconds: 3000) {
            failedItem.status == .failed
        }) ?? false
        probePlayer.replaceCurrentItem(with: nil)
        XCTAssertTrue(reachedFailed)

        player.replaceCurrentItemAndAttachObserversForTesting(with: failedItem)

        let handled = try await waitUntil(timeoutMilliseconds: 1500) {
            !self.player.isPlaying && self.player.errorMessage != nil
        }
        XCTAssertTrue(handled)
        XCTAssertFalse(player.isPlaying)
        XCTAssertNotNil(player.errorMessage)
    }

    // MARK: - Proactive mid-track OAuth token refresh

    func testProactiveTokenRefreshReloadsActiveStreamPreservingPositionMixerAndSpatial() async throws {
        let (track, _) = try makeSilentWAVTrack(id: "proactive-tok-1", filename: "proactive_tok1.wav")
        await player.playInOrder(list: [track])

        let labelsLoaded = try await waitUntil(timeoutMilliseconds: 1500) {
            !self.player.channelLabels.isEmpty
        }
        XCTAssertTrue(labelsLoaded)

        player.toggleMute(channel: 0)
        player.setGain(0.5, channel: 1)
        player.toggleSpatialAB()
        XCTAssertEqual(player.mutedChannels, [0])
        XCTAssertEqual(player.channelGains[1] ?? 0, 0.5, accuracy: 0.001)
        XCTAssertFalse(player.spatialAllowed)

        player.setCurrentTimeForTesting(123.5)
        player.proactiveTokenRefreshMarginForTesting = 180

        let expectedGeneration = player.currentLoadGenerationForTesting
        var reloadCalls = 0
        var capturedResumeAt: Double?
        var capturedPlay: Bool?
        var capturedGeneration: Int?

        player.reloadStreamOverrideForTesting = { [weak self] resumeAt, play, generation in
            reloadCalls += 1
            capturedResumeAt = resumeAt
            capturedPlay = play
            capturedGeneration = generation
            self?.player?.setStreamTokenExpiryForTesting(Date().addingTimeInterval(3600))
            return true
        }

        // Token vence em 180,06s com margem de 180s -> renovação proativa dispara em ~60ms sem pausar.
        player.setStreamTokenExpiryForTesting(Date().addingTimeInterval(180.06))
        XCTAssertTrue(player.hasScheduledTokenRefreshForTesting)

        let refreshed = try await waitUntil(timeoutMilliseconds: 1500) { reloadCalls == 1 }
        XCTAssertTrue(refreshed)
        XCTAssertEqual(capturedResumeAt, 123.5)
        XCTAssertEqual(capturedPlay, true)
        XCTAssertEqual(capturedGeneration, expectedGeneration)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.mutedChannels, [0])
        XCTAssertEqual(player.channelGains[1] ?? 0, 0.5, accuracy: 0.001)
        XCTAssertFalse(player.spatialAllowed)
    }

    func testProactiveTokenRefreshCancelsWhenPaused() async throws {
        let (track, _) = try makeSilentWAVTrack(id: "proactive-tok-pause", filename: "proactive_tok_pause.wav")
        await player.playInOrder(list: [track])

        var reloadCalls = 0
        player.reloadStreamOverrideForTesting = { _, _, _ in
            reloadCalls += 1
            return true
        }

        player.proactiveTokenRefreshMarginForTesting = 180
        player.setStreamTokenExpiryForTesting(Date().addingTimeInterval(180.12))
        XCTAssertTrue(player.hasScheduledTokenRefreshForTesting)

        player.togglePlayPause()
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.hasScheduledTokenRefreshForTesting)

        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(reloadCalls, 0)
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
