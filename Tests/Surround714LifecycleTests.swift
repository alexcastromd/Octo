import AVFoundation
import MediaPlayer
import XCTest
@testable import Octo

final class Surround714LifecycleTests: XCTestCase {
    private var tempURLs: [URL] = []
    private var savedMode: String?
    private var savedCrashFlag = false

    override func setUp() {
        super.setUp()
        savedMode = UserDefaults.standard.string(forKey: "s714.mode")
        savedCrashFlag = UserDefaults.standard.bool(forKey: "s714.connecting3D")
        UserDefaults.standard.set(Surround714Player.Mode.system.rawValue, forKey: "s714.mode")
        UserDefaults.standard.set(false, forKey: "s714.connecting3D")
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
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeFormat(channels: AVAudioChannelCount, sampleRate: Double) throws -> AVAudioFormat {
        let tag: AudioChannelLayoutTag
        switch channels {
        case 2: tag = kAudioChannelLayoutTag_Stereo
        case 4: tag = kAudioChannelLayoutTag_Quadraphonic
        case 6: tag = kAudioChannelLayoutTag_MPEG_5_1_A
        case 8: tag = kAudioChannelLayoutTag_MPEG_7_1_A
        default: tag = kAudioChannelLayoutTag_DiscreteInOrder | channels
        }
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: tag))
        return AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
    }

    private func makeTempAudioFile(channels: AVAudioChannelCount, sampleRate: Double, frames: AVAudioFrameCount = 512) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("s714-test-\(UUID().uuidString).caf")
        tempURLs.append(url)
        let format = try makeFormat(channels: channels, sampleRate: sampleRate)
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
            throw NSError(domain: "Surround714LifecycleTests", code: 1)
        }
        buffer.frameLength = frames
        try file.write(from: buffer)
        return url
    }

    private func makeValidReader(sampleRate: Double = 48_000, frames: AVAudioFrameCount = 512) throws -> Merged714Reader {
        let baseURL = try makeTempAudioFile(channels: 8, sampleRate: sampleRate, frames: frames)
        let heightsURL = try makeTempAudioFile(channels: 4, sampleRate: sampleRate, frames: frames)
        return try Merged714Reader(base: baseURL, heights: heightsURL, chunk: 256)
    }

    private func makePair() -> Surround714Pair {
        let base = DriveItem(id: "base-1", name: "Track [7.1.4 base].flac", mimeType: "audio/flac", size: 1024, folderName: nil)
        let heights = DriveItem(id: "heights-1", name: "Track [7.1.4 alturas].flac", mimeType: "audio/flac", size: 512, folderName: nil)
        return Surround714Pair(key: "Track", base: base, heights: heights)
    }

    private func assertThrowsBadFile(_ block: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try block(), file: file, line: line) { error in
            guard case Surround714Error.badFile = error else {
                XCTFail("Esperado Surround714Error.badFile, recebeu \(error)", file: file, line: line)
                return
            }
        }
    }

    // MARK: - Merged714Reader

    func testMerged714ReaderRejectsNonPositiveOrNonFiniteSampleRate() {
        assertThrowsBadFile {
            _ = try Merged714Reader.validateFormats(
                baseChannelCount: 8,
                heightsChannelCount: 4,
                baseSampleRate: 0,
                heightsSampleRate: 0,
                chunk: 2048
            )
        }
        assertThrowsBadFile {
            _ = try Merged714Reader.validateFormats(
                baseChannelCount: 8,
                heightsChannelCount: 4,
                baseSampleRate: -48_000,
                heightsSampleRate: -48_000,
                chunk: 2048
            )
        }
        assertThrowsBadFile {
            _ = try Merged714Reader.validateFormats(
                baseChannelCount: 8,
                heightsChannelCount: 4,
                baseSampleRate: .nan,
                heightsSampleRate: .nan,
                chunk: 2048
            )
        }
    }

    func testMerged714ReaderRejectsZeroChunkWithoutForceUnwrapCrash() throws {
        let baseFormat = try makeFormat(channels: 8, sampleRate: 48_000)
        let heightsFormat = try makeFormat(channels: 4, sampleRate: 48_000)
        assertThrowsBadFile {
            _ = try Merged714Reader.validate(baseFormat: baseFormat, heightsFormat: heightsFormat, chunk: 0)
        }
    }

    func testMerged714ReaderRejectsWrongChannelsAndMismatchedRates() throws {
        let wrongBase = try makeTempAudioFile(channels: 6, sampleRate: 48_000)
        let validHeights = try makeTempAudioFile(channels: 4, sampleRate: 48_000)
        assertThrowsBadFile {
            _ = try Merged714Reader(base: wrongBase, heights: validHeights, chunk: 256)
        }

        let validBase = try makeTempAudioFile(channels: 8, sampleRate: 48_000)
        let wrongHeights = try makeTempAudioFile(channels: 2, sampleRate: 48_000)
        assertThrowsBadFile {
            _ = try Merged714Reader(base: validBase, heights: wrongHeights, chunk: 256)
        }

        let otherRateHeights = try makeTempAudioFile(channels: 4, sampleRate: 44_100)
        assertThrowsBadFile {
            _ = try Merged714Reader(base: validBase, heights: otherRateHeights, chunk: 256)
        }
    }

    func testMerged714ReaderOpensValidPairAndReadsFrames() throws {
        let reader = try makeValidReader(sampleRate: 48_000, frames: 512)
        XCTAssertEqual(reader.sampleRate, 48_000)
        XCTAssertEqual(reader.length, 512)

        var channels = Array(repeating: [Float](repeating: 0, count: 256), count: 12)
        XCTAssertEqual(try reader.read(into: &channels), 256)
        XCTAssertEqual(try reader.read(into: &channels), 256)
        XCTAssertEqual(try reader.read(into: &channels), 0)
    }

    // MARK: - Surround714Decoder

    @MainActor
    func testDecoderDoesNotPlayWhenEngineIsNotRunning() async throws {
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)

        let decoder = Surround714Decoder(playerNode: node)
        var playCalls = 0
        decoder.playNodeHandler = { playCalls += 1 }

        decoder.start(at: 0, play: true)
        decoder.resume()
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertFalse(engine.isRunning)
        XCTAssertEqual(playCalls, 0)
    }

    @MainActor
    func testDecoderCancelsPendingPlayWhenPausedOrStopped() async throws {
        let node = AVAudioPlayerNode()
        let decoder = Surround714Decoder(playerNode: node)
        var playCalls = 0
        decoder.isEngineRunningCheck = { true }
        decoder.playNodeHandler = { playCalls += 1 }

        decoder.start(at: 0, play: true)
        decoder.pause()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(playCalls, 0)

        decoder.start(at: 0, play: true)
        decoder.stop()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(playCalls, 0)
    }

    @MainActor
    func testDecoderRapidStartsOnlyPlayLatestGeneration() async throws {
        let node = AVAudioPlayerNode()
        let decoder = Surround714Decoder(playerNode: node)
        var playCalls = 0
        decoder.isEngineRunningCheck = { true }
        decoder.playNodeHandler = { playCalls += 1 }

        decoder.start(at: 0, play: true)
        decoder.start(at: 100, play: true)
        decoder.start(at: 200, play: true)
        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertEqual(playCalls, 1)
    }

    // MARK: - Surround714Player Lifecycle

    @MainActor
    func testPrepareGraphRollbackOnEngineStartFailure() throws {
        let player = Surround714Player()
        let reader = try makeValidReader()
        let pair = makePair()

        var nowPlayingUpdates = 0
        player.onNowPlayingUpdated = { nowPlayingUpdates += 1 }
        player.engineStarter = { _ in
            throw NSError(domain: "Surround714LifecycleTests", code: 42, userInfo: [NSLocalizedDescriptionKey: "Falha simulada"])
        }

        player.finishLoading(pair, reader: reader, autoplay: false)
        player.meter.update(Array(repeating: 0.5, count: 12))
        XCTAssertFalse(player.meter.levels.isEmpty)

        nowPlayingUpdates = 0
        player.resume()

        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.hasActiveTimerForTesting)
        XCTAssertTrue(player.meter.levels.isEmpty)
        XCTAssertNil(player.connectedRateForTesting)
        XCTAssertGreaterThan(nowPlayingUpdates, 0)
        XCTAssertNotNil(player.errorMessage)
    }

    @MainActor
    func testInterruptionBeganClearsConnectedRateEvenWhenPausedWithoutRemoteOverride() async throws {
        let player = Surround714Player()
        let reader = try makeValidReader()
        let pair = makePair()
        player.engineStarter = { _ in }

        player.finishLoading(pair, reader: reader, autoplay: true)
        XCTAssertEqual(player.connectedRateForTesting, 48_000)

        player.pause()
        XCTAssertFalse(player.isPlaying)
        XCTAssertNil(player.mainPlayer)
        XCTAssertEqual(player.connectedRateForTesting, 48_000)

        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue
            ]
        )
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertNil(player.connectedRateForTesting)
    }

    @MainActor
    func testMediaServicesResetRecreatesAudioGraphAndResumesOnNextPlay() async throws {
        let player = Surround714Player()
        let reader = try makeValidReader()
        let pair = makePair()
        player.engineStarter = { _ in }

        player.finishLoading(pair, reader: reader, autoplay: true)
        let originalEngineID = player.audioEngineObjectIDForTesting
        let originalDecoder = player.decoderForTesting
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.connectedRateForTesting, 48_000)

        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertNotEqual(player.audioEngineObjectIDForTesting, originalEngineID)
        XCTAssertTrue(player.decoderForTesting !== originalDecoder)
        XCTAssertFalse(player.isPlaying)
        XCTAssertNil(player.connectedRateForTesting)

        player.resume()
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.connectedRateForTesting, 48_000)
    }

    @MainActor
    func testRebuildGraphInvokesDecoderStartAtMostOnce() throws {
        let player = Surround714Player()
        let reader = try makeValidReader()
        let pair = makePair()
        player.engineStarter = { _ in }

        player.finishLoading(pair, reader: reader, autoplay: true)
        var startCount = 0
        player.decoderForTesting.onStartInvoked = { startCount += 1 }

        player.rebuildGraph()

        XCTAssertEqual(startCount, 1)
    }

    @MainActor
    func testForgetReleasesRemoteOverrideAndClearsNowPlayingCenter() throws {
        let mainPlayer = AudioPlayerManager()
        let player = Surround714Player()
        let reader = try makeValidReader()
        let pair = makePair()
        player.mainPlayer = mainPlayer
        player.engineStarter = { _ in }
        defer {
            let center = MPNowPlayingInfoCenter.default()
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
        }

        player.finishLoading(pair, reader: reader, autoplay: true)

        XCTAssertTrue(mainPlayer.remoteOverride === player)
        XCTAssertNotNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)

        player.forget(pair)

        XCTAssertNil(mainPlayer.remoteOverride)
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .stopped)
    }

    @MainActor
    func testBackgroundPreviousSkipAndNowPlayingUseLiveDecoderPosition() throws {
        let coordinator = PlaybackLifecycleCoordinator(isForeground: false, notificationCenter: NotificationCenter())
        let mainPlayer = AudioPlayerManager(lifecycle: coordinator)
        let player = Surround714Player(lifecycle: coordinator)
        let reader = try makeValidReader(sampleRate: 48_000, frames: 240_000)
        let pair1 = makePair()
        let pair2 = Surround714Pair(
            key: "Track 2",
            base: DriveItem(id: "base-2", name: "Track 2 [7.1.4 base].flac", mimeType: "audio/flac", size: 1024, folderName: nil),
            heights: DriveItem(id: "heights-2", name: "Track 2 [7.1.4 alturas].flac", mimeType: "audio/flac", size: 512, folderName: nil)
        )
        player.mainPlayer = mainPlayer
        player.engineStarter = { _ in }
        defer {
            let center = MPNowPlayingInfoCenter.default()
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
        }

        player.setQueueForTesting([pair1, pair2], index: 1)
        player.finishLoading(pair2, reader: reader, autoplay: true)

        XCTAssertTrue(player.isPlaying)
        XCTAssertFalse(player.hasActiveTimerForTesting)

        var simulatedFrame: AVAudioFramePosition? = AVAudioFramePosition(4.0 * 48_000)
        player.decoderForTesting.currentFrameOverrideForTesting = { simulatedFrame }
        player.decoderForTesting.onStartInvoked = { simulatedFrame = nil }

        // updateNowPlaying() sincroniza via updateClock() e publica o tempo real do decoder.
        player.setPositionForTesting(0.0)
        player.refreshNowPlayingForTesting()
        let publishedElapsed = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double
        XCTAssertEqual(publishedElapsed ?? -1, 4.0, accuracy: 0.05)
        XCTAssertEqual(player.positionForTesting, 4.0, accuracy: 0.05)

        // skip(by:) calcula o destino a partir da posição real em vez do cache congelado.
        simulatedFrame = AVAudioFramePosition(2.0 * 48_000)
        player.setPositionForTesting(0.0)
        player.skip(by: 1.5)
        XCTAssertEqual(player.positionForTesting, 3.5, accuracy: 0.05)
        XCTAssertEqual(player.clock.time, 3.5, accuracy: 0.05)

        // previous() reinicia a faixa atual quando o tempo real excede 3 s em vez de voltar na fila.
        simulatedFrame = AVAudioFramePosition(4.0 * 48_000)
        player.setPositionForTesting(0.0)
        player.previous()
        XCTAssertEqual(player.currentIndexForTesting, 1)
        XCTAssertEqual(player.positionForTesting, 0.0, accuracy: 0.05)
        XCTAssertFalse(player.hasActiveTimerForTesting)
    }
}
