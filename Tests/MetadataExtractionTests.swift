import AVFoundation
import UIKit
import XCTest
@testable import Drive71Player

final class MetadataExtractionTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OctoMetadataTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func be32(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
    }

    private func le32(_ value: Int) -> [UInt8] {
        [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF)
        ]
    }

    private func flacBlock(type: UInt8, isLast: Bool, body: [UInt8]) -> [UInt8] {
        let len = body.count
        let header: [UInt8] = [
            (isLast ? 0x80 : 0x00) | (type & 0x7F),
            UInt8((len >> 16) & 0xFF),
            UInt8((len >> 8) & 0xFF),
            UInt8(len & 0xFF)
        ]
        return header + body
    }

    private func flacVorbisCommentBlock(comments: [(String, String)], isLast: Bool) -> [UInt8] {
        let vendor = Array("OctoTests".utf8)
        var body = le32(vendor.count) + vendor + le32(comments.count)
        for (k, v) in comments {
            let entry = Array("\(k)=\(v)".utf8)
            body += le32(entry.count) + entry
        }
        return flacBlock(type: 4, isLast: isLast, body: body)
    }

    private func flacPictureBlock(
        pictureType: Int,
        mime: String = "image/png",
        data: [UInt8],
        isLast: Bool
    ) -> [UInt8] {
        let mimeBytes = Array(mime.utf8)
        let body = be32(pictureType)
            + be32(mimeBytes.count) + mimeBytes
            + be32(0)
            + [UInt8](repeating: 0, count: 16)
            + be32(data.count) + data
        return flacBlock(type: 6, isLast: isLast, body: body)
    }

    private func writeSilentAACFile(at url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096)!
        buffer.frameLength = 4_096
        try file.write(from: buffer)
    }

    private func makeTestImageData(side: CGFloat = 800, color: UIColor = .systemBlue) -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let image = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        return image.pngData()!
    }

    func testFLACTagReaderSkipsExtraPictureBlocksAfterFrontCover() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let frontBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x01, 0x02, 0x03, 0x04]
        let backBytes: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0xAA, 0xBB, 0xCC, 0xDD]
        let leafletBytes: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05]

        let flac1URL = dir.appendingPathComponent("01-front-first.flac")
        let flac1Data = Data(
            Array("fLaC".utf8)
                + flacPictureBlock(pictureType: 3, data: frontBytes, isLast: false)
                + flacPictureBlock(pictureType: 4, data: backBytes, isLast: false)
                + flacVorbisCommentBlock(
                    comments: [
                        ("TITLE", "Faixa 1"),
                        ("ARTIST", "Artista A"),
                        ("ALBUM", "Álbum A"),
                        ("TRACKNUMBER", "1/10"),
                        ("DISCNUMBER", "2/2")
                    ],
                    isLast: true
                )
        )
        try flac1Data.write(to: flac1URL)

        let tags1 = FLACTagReader.read(url: flac1URL)
        XCTAssertNotNil(tags1)
        XCTAssertEqual(tags1?.picture, Data(frontBytes))
        XCTAssertEqual(tags1?.title, "Faixa 1")
        XCTAssertEqual(tags1?.artist, "Artista A")
        XCTAssertEqual(tags1?.album, "Álbum A")
        XCTAssertEqual(tags1?.trackNumber, 1)
        XCTAssertEqual(tags1?.discNumber, 2)

        let flac2URL = dir.appendingPathComponent("02-back-then-front.flac")
        let flac2Data = Data(
            Array("fLaC".utf8)
                + flacPictureBlock(pictureType: 4, data: backBytes, isLast: false)
                + flacPictureBlock(pictureType: 3, data: frontBytes, isLast: false)
                + flacPictureBlock(pictureType: 5, data: leafletBytes, isLast: false)
                + flacVorbisCommentBlock(comments: [("TITLE", "Faixa 2")], isLast: true)
        )
        try flac2Data.write(to: flac2URL)

        let tags2 = FLACTagReader.read(url: flac2URL)
        XCTAssertEqual(tags2?.picture, Data(frontBytes))
        XCTAssertEqual(tags2?.title, "Faixa 2")
    }

    func testFormatSummarySkipsDec3ReaderForNonEAC3MP4() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let m4aURL = dir.appendingPathComponent("stereo-aac.m4a")
        try writeSilentAACFile(at: m4aURL)

        var dec3Calls = 0
        let summary = await MetadataExtractor.formatSummary(for: m4aURL) { _ in
            dec3Calls += 1
            return [0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 16]
        }

        XCTAssertEqual(dec3Calls, 0)
        XCTAssertEqual(summary.channels, 2)
        XCTAssertEqual(summary.isAtmos, false)
    }

    private final class LockedCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func increment() {
            lock.lock()
            count += 1
            lock.unlock()
        }

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    @MainActor
    func testDeferredArtworkCompressionRunsOncePerAlbum() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Documents", isDirectory: true)
        let supportDir = dir.appendingPathComponent("AppSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let manager = OfflineManager(
            documentsDir: docsDir,
            appSupportDir: supportDir,
            scanOnInit: false
        )
        defer { manager.flushIndex() }

        let artworkDir = supportDir.appendingPathComponent("Artwork", isDirectory: true)
        let rawPNG = makeTestImageData(side: 800, color: .systemBlue)
        let rawBytes = [UInt8](rawPNG)
        let compressionCalls = LockedCounter()
        var filenames: [String] = []
        var trackURLs: [URL] = []
        var items: [DriveItem] = []

        for trackNumber in 1...3 {
            let flacURL = dir.appendingPathComponent("0\(trackNumber) Faixa.flac")
            let flacData = Data(
                Array("fLaC".utf8)
                    + flacVorbisCommentBlock(
                        comments: [
                            ("TITLE", "Faixa \(trackNumber)"),
                            ("ARTIST", "Artista A"),
                            ("ALBUM", "Álbum A"),
                            ("TRACKNUMBER", "\(trackNumber)")
                        ],
                        isLast: false
                    )
                    + flacPictureBlock(pictureType: 3, data: rawBytes, isLast: true)
            )
            try flacData.write(to: flacURL)
            trackURLs.append(flacURL)

            let meta = await MetadataExtractor.extract(from: flacURL)
            XCTAssertEqual(meta.title, "Faixa \(trackNumber)")
            XCTAssertEqual(meta.artworkData, rawPNG, "extract(from:) deve devolver os bytes brutos sem comprimir")

            let item = DriveItem(
                id: "track-\(trackNumber)",
                name: flacURL.lastPathComponent,
                mimeType: "audio/flac",
                size: Int64(flacData.count),
                folderName: "Álbum A"
            )
            items.append(item)

            let enriched = await manager.enrichWithMetadata(item: item, fileURL: flacURL) { data in
                compressionCalls.increment()
                return MetadataExtractor.compressArtwork(data)
            }
            XCTAssertEqual(enriched.metaTitle, "Faixa \(trackNumber)")
            let filename = try XCTUnwrap(enriched.artworkFilename)
            filenames.append(filename)
            XCTAssertEqual(compressionCalls.value, 1)
        }

        XCTAssertEqual(compressionCalls.value, 1)
        XCTAssertEqual(Set(filenames).count, 1)

        let artURL = artworkDir.appendingPathComponent(filenames[0])
        let savedData = try Data(contentsOf: artURL)
        let savedImage = UIImage(data: savedData)
        XCTAssertNotNil(savedImage)
        XCTAssertEqual(Int(savedImage?.size.width ?? 0), 600)
        XCTAssertEqual(Int(savedImage?.size.height ?? 0), 600)

        try FileManager.default.removeItem(at: artURL)
        let restored = await manager.enrichWithMetadata(item: items[0], fileURL: trackURLs[0]) { data in
            compressionCalls.increment()
            return MetadataExtractor.compressArtwork(data)
        }
        XCTAssertEqual(compressionCalls.value, 2)
        XCTAssertEqual(restored.artworkFilename, filenames[0])
        XCTAssertTrue(FileManager.default.fileExists(atPath: artURL.path))
    }

    @MainActor
    func testMultiAlbumFixtureExtractionAndCompressionCounts() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Documents", isDirectory: true)
        let supportDir = dir.appendingPathComponent("AppSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let manager = OfflineManager(
            documentsDir: docsDir,
            appSupportDir: supportDir,
            scanOnInit: false
        )
        defer { manager.flushIndex() }

        let coverA = makeTestImageData(side: 800, color: .systemRed)
        let coverB = makeTestImageData(side: 800, color: .systemGreen)

        let flacSpecs: [(name: String, album: String, artist: String, track: Int, cover: Data)] = [
            ("a1.flac", "Álbum 1", "Banda 1", 1, coverA),
            ("a2.flac", "Álbum 1", "Banda 1", 2, coverA),
            ("a3.flac", "Álbum 1", "Banda 1", 3, coverA),
            ("b1.flac", "Álbum 2", "Banda 2", 1, coverB),
            ("b2.flac", "Álbum 2", "Banda 2", 2, coverB)
        ]

        let compressionCalls = LockedCounter()
        var filenames: Set<String> = []
        for spec in flacSpecs {
            let url = dir.appendingPathComponent(spec.name)
            let data = Data(
                Array("fLaC".utf8)
                    + flacVorbisCommentBlock(
                        comments: [
                            ("TITLE", "Track \(spec.track)"),
                            ("ARTIST", spec.artist),
                            ("ALBUM", spec.album),
                            ("TRACKNUMBER", "\(spec.track)")
                        ],
                        isLast: false
                    )
                    + flacPictureBlock(pictureType: 3, data: [UInt8](spec.cover), isLast: true)
            )
            try data.write(to: url)

            let meta = await MetadataExtractor.extract(from: url)
            XCTAssertEqual(meta.album, spec.album)
            XCTAssertEqual(meta.artworkData, spec.cover)

            let item = DriveItem(
                id: spec.name,
                name: spec.name,
                mimeType: "audio/flac",
                size: Int64(data.count),
                folderName: spec.album
            )
            let enriched = await manager.enrichWithMetadata(item: item, fileURL: url) { raw in
                compressionCalls.increment()
                return MetadataExtractor.compressArtwork(raw)
            }
            XCTAssertEqual(enriched.metaAlbum, spec.album)
            filenames.insert(try XCTUnwrap(enriched.artworkFilename))
        }

        XCTAssertEqual(compressionCalls.value, 2)
        XCTAssertEqual(filenames.count, 2)

        var dec3Calls = 0
        for idx in 1...2 {
            let m4aURL = dir.appendingPathComponent("aac-\(idx).m4a")
            try writeSilentAACFile(at: m4aURL)
            let summary = await MetadataExtractor.formatSummary(for: m4aURL) { _ in
                dec3Calls += 1
                return nil
            }
            XCTAssertEqual(summary.channels, 2)
            XCTAssertEqual(summary.isAtmos, false)
        }
        XCTAssertEqual(dec3Calls, 0)
    }
}
