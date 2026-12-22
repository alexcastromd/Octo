import AVFoundation
import XCTest
@testable import Octo

// Ficava em `Tests/Logica/AudioFormatTests.swift`.
final class Surround714ReaderTests: XCTestCase {
    // MARK: - Par 7.1.4

    private func audioFile(channels: AVAudioChannelCount, rate: Double = 48_000) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("s714-\(UUID().uuidString).caf")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 512))
        buffer.frameLength = 512
        try file.write(from: buffer)
        return url
    }

    func testSurroundReaderReadsPairAndRejectsMismatchedFiles() throws {
        let base = try audioFile(channels: 8)
        let reader = try Merged714Reader(base: base, heights: try audioFile(channels: 4), chunk: 256)
        var channels = Array(repeating: [Float](repeating: 0, count: 256), count: 12)
        XCTAssertEqual(try reader.read(into: &channels), 256)
        XCTAssertEqual(try reader.read(into: &channels), 256)
        XCTAssertEqual(try reader.read(into: &channels), 0)

        XCTAssertThrowsError(try Merged714Reader(base: base, heights: try audioFile(channels: 2), chunk: 256))
        XCTAssertThrowsError(try Merged714Reader(base: base, heights: try audioFile(channels: 4, rate: 44_100), chunk: 256))
    }
}

// Ficava em `Tests/Player/StudioPlayerTests.swift`.
@MainActor
final class Surround714PlayerTests: PlayerTestCase {
    // MARK: - 7.1.4

    func testSurroundEngineFailureStopsAndShowsError() throws {
        func file(channels: AVAudioChannelCount) throws -> URL {
            let url = dir.appendingPathComponent("\(channels).caf")
            let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
            let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 512))
            buffer.frameLength = 512
            try file.write(from: buffer)
            return url
        }
        let reader = try Merged714Reader(base: try file(channels: 8), heights: try file(channels: 4), chunk: 256)
        let pair = Surround714Pair(
            key: "Faixa",
            base: DriveItem(id: "base", name: "Faixa [7.1.4 base].flac", mimeType: "audio/flac", size: 1, folderName: nil),
            heights: DriveItem(id: "alturas", name: "Faixa [7.1.4 alturas].flac", mimeType: "audio/flac", size: 1, folderName: nil)
        )
        let surround = Surround714Player()
        surround.engineStarter = { _ in throw LoadError() }
        surround.finishLoading(pair, reader: reader, autoplay: false)
        surround.resume()

        XCTAssertFalse(surround.isPlaying)
        XCTAssertFalse(surround.hasActiveTimerForTesting)
        XCTAssertNotNil(surround.errorMessage)
    }
}
