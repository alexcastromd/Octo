import AVFoundation
import XCTest
@testable import Octo

/// Leitura do formato real: Dolby Atmos, nomes dos canais e o par 7.1.4.
final class AudioFormatTests: XCTestCase {

    // MARK: - Dolby Atmos (caixa dec3)

    func testDec3TellsAtmosFromCommonEAC3() {
        XCTAssertEqual(AudioFormatInspector.parseDec3([0, 0, 0, 0, 0, 1, 16])?.isJOC, true)
        XCTAssertEqual(AudioFormatInspector.parseDec3([0, 0, 0, 0, 0, 1, 16])?.complexity, 16)
        XCTAssertEqual(AudioFormatInspector.parseDec3([0, 0, 0, 0, 0, 0, 16])?.isJOC, false)
        XCTAssertEqual(AudioFormatInspector.parseDec3([0, 0, 0, 0, 0])?.isJOC, false)
        XCTAssertNil(AudioFormatInspector.parseDec3([0, 0]))
    }

    func testFindDec3TagInMagicCookieAndEdgeCases() {
        let tag: [UInt8] = [0x64, 0x65, 0x63, 0x33] // "dec3"
        let atmosPayload: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 16]

        // Tag precedida por cabeçalho de caixa no magic cookie.
        let cookieWithHeader: [UInt8] = [0x00, 0x00, 0x00, 0x0F] + tag + atmosPayload
        let offset = AudioFormatInspector.find(tag, in: cookieWithHeader)
        XCTAssertEqual(offset, 4)
        if let offset {
            let extracted = Array(cookieWithHeader[(offset + 4)...])
            let parsed = AudioFormatInspector.parseDec3(extracted)
            XCTAssertEqual(parsed?.isJOC, true)
            XCTAssertEqual(parsed?.complexity, 16)
        }

        // Tag no início (índice 0) e no fim exato do buffer.
        XCTAssertEqual(AudioFormatInspector.find(tag, in: tag + [0xAA]), 0)
        XCTAssertEqual(AudioFormatInspector.find(tag, in: [0x01, 0x02] + tag), 2)

        // Múltiplas ocorrências devolvem a primeira.
        XCTAssertEqual(AudioFormatInspector.find(tag, in: [0xFF] + tag + [0x00] + tag), 1)

        // Ausente, needle vazia, haystack vazio ou needle maior que haystack.
        XCTAssertNil(AudioFormatInspector.find(tag, in: [0x64, 0x65, 0x63, 0x34, 0x00]))
        XCTAssertNil(AudioFormatInspector.find([], in: cookieWithHeader))
        XCTAssertNil(AudioFormatInspector.find([], in: []))
        XCTAssertNil(AudioFormatInspector.find(tag, in: []))
        XCTAssertNil(AudioFormatInspector.find(tag, in: [0x64, 0x65, 0x63]))
    }

    private func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8((body.count + 8) >> $0 & 0xFF) } + Array(type.utf8) + body
    }

    /// Lê um MP4 mínimo em memória como se fossem pedidos de trecho (Range) ao servidor.
    private func dec3(entry: [UInt8]) async -> [UInt8]? {
        let stsd = box("stsd", [0, 0, 0, 0, 0, 0, 0, 1] + entry)
        let trak = box("trak", box("mdia", box("minf", box("stbl", stsd))))
        let file = box("ftyp", Array("M4A ".utf8)) + box("moov", trak)
        return await MP4Dec3Reader.findDec3 { start, end in
            guard start < file.count else { return nil }
            return (Array(file[start...min(end, file.count - 1)]), file.count)
        }
    }

    func testFindsDec3InsideMP4() async {
        let header = [UInt8](repeating: 0, count: 28)
        let atmos: [UInt8] = [0, 0, 0, 0, 0, 1, 16]
        let found = await dec3(entry: box("ec-3", header + box("dec3", atmos)))
        XCTAssertEqual(found, atmos)
        let missing = await dec3(entry: box("mp4a", header))
        XCTAssertNil(missing)
    }

    // MARK: - Nomes dos canais

    /// `size` menor que o declarado simula um arquivo truncado: ler além do fim derrubaria o app.
    private func labels(tag: AudioChannelLayoutTag, bitmap: UInt32 = 0, descriptions: [UInt32] = [], size: Int? = nil, count: Int) -> [String]? {
        let stride = MemoryLayout<AudioChannelDescription>.stride
        let header = 12
        var bytes = [UInt8](repeating: 0, count: header + max(descriptions.count, 1) * stride)
        func put(_ value: UInt32, at offset: Int) {
            withUnsafeBytes(of: value) { for (i, b) in $0.enumerated() { bytes[offset + i] = b } }
        }
        put(tag, at: 0)
        put(bitmap, at: 4)
        put(UInt32(descriptions.count), at: 8)
        for (i, label) in descriptions.enumerated() { put(label, at: header + i * stride) }
        let byteSize = size ?? header + descriptions.count * stride
        return bytes.withUnsafeBytes { raw in
            AudioFormatInspector.channelLabels(
                for: raw.baseAddress!.assumingMemoryBound(to: AudioChannelLayout.self),
                byteSize: byteSize,
                count: count
            )
        }
    }

    func testChannelLabelsFromTagBitmapAndDescriptions() {
        let surround51 = ["L", "R", "C", "LFE", "Ls", "Rs"]
        XCTAssertEqual(labels(tag: kAudioChannelLayoutTag_UseChannelDescriptions, descriptions: [1, 2, 3, 4, 5, 6], count: 6), surround51)
        XCTAssertEqual(labels(tag: kAudioChannelLayoutTag_UseChannelBitmap, bitmap: 0x3F, count: 6), surround51)
        XCTAssertEqual(labels(tag: kAudioChannelLayoutTag_Atmos_5_1_4, count: 10), surround51 + ["Ltf", "Rtf", "Ltb", "Rtb"])
    }

    func testTruncatedChannelLayoutIsRejected() {
        let full = 12 + 6 * MemoryLayout<AudioChannelDescription>.stride
        for size in [-1, 0, 11, full - 1] {
            XCTAssertNil(labels(tag: kAudioChannelLayoutTag_UseChannelDescriptions, descriptions: [1, 2, 3, 4, 5, 6], size: size, count: 6))
        }
    }

    // MARK: - Selo do Sinal

    func testVerdictForStereoMultichannelAndAtmos() {
        func info(_ source: Int, _ output: Int, atmos: Bool = false, spatial: Bool = false) -> AudioStreamInfo {
            var info = AudioStreamInfo()
            info.isInspected = true
            info.sourceChannels = source
            info.outputChannels = output
            info.isAtmosJOC = atmos
            info.isSpatialAudioEnabled = spatial
            info.appSpatialOff = false
            return info
        }
        XCTAssertEqual(AudioStreamInfo().verdictLevel, .loading)
        XCTAssertEqual(info(2, 2).verdictLevel, .stereo)
        XCTAssertEqual(info(8, 8).verdictLevel, .trueMultichannel)
        XCTAssertEqual(info(6, 2, atmos: true, spatial: true).verdictLevel, .spatialVirtualized)
        // O iOS às vezes informa 0 ou 2 canais para Atmos: não pode virar "estéreo" nem "multicanal real".
        XCTAssertEqual(info(0, 2, atmos: true).verdictLevel, .downmixed)
        XCTAssertEqual(info(2, 2, atmos: true).verdictLevel, .downmixed)
    }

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
