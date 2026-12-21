import AVFoundation
import CoreMedia
import UIKit
import XCTest
@testable import Octo

final class BoundedConcurrencyTests: XCTestCase {
    private final class ConcurrencyTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var active = 0
        private var maxActive = 0
        private var total = 0

        func enter() {
            lock.lock()
            active += 1
            total += 1
            if active > maxActive { maxActive = active }
            lock.unlock()
        }

        func leave() {
            lock.lock()
            active -= 1
            lock.unlock()
        }

        var snapshot: (maxConcurrent: Int, totalCalls: Int) {
            lock.lock()
            defer { lock.unlock() }
            return (maxActive, total)
        }
    }

    private func makeTempDir(_ prefix: String = "OctoConcurrencyTests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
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

    private func synchsafe32(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F)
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

    private func makeFLACData(
        title: String,
        artist: String,
        album: String,
        albumArtist: String? = nil,
        trackNumber: String? = nil,
        discNumber: String? = nil,
        picture: Data? = nil
    ) -> Data {
        var comments: [(String, String)] = [
            ("TITLE", title),
            ("ARTIST", artist),
            ("ALBUM", album)
        ]
        if let albumArtist { comments.append(("ALBUMARTIST", albumArtist)) }
        if let trackNumber { comments.append(("TRACKNUMBER", trackNumber)) }
        if let discNumber { comments.append(("DISCNUMBER", discNumber)) }

        let vendor = Array("OctoTests".utf8)
        var vorbisBody = le32(vendor.count) + vendor + le32(comments.count)
        for (k, v) in comments {
            let entry = Array("\(k)=\(v)".utf8)
            vorbisBody += le32(entry.count) + entry
        }

        var bytes = Array("fLaC".utf8)
        bytes += flacBlock(type: 4, isLast: picture == nil, body: vorbisBody)
        if let picture {
            let mimeBytes = Array("image/png".utf8)
            let picBytes = [UInt8](picture)
            let picBody = be32(3)
                + be32(mimeBytes.count) + mimeBytes
                + be32(0)
                + [UInt8](repeating: 0, count: 16)
                + be32(picBytes.count) + picBytes
            bytes += flacBlock(type: 6, isLast: true, body: picBody)
        }
        return Data(bytes)
    }

    private func makeTestImage(width: CGFloat, height: CGFloat, color: UIColor = .systemBlue) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private func makeMP3WithID3v23(
        title: String,
        artist: String,
        album: String,
        albumArtist: String,
        track: String,
        disc: String,
        artworkPNG: Data
    ) -> Data {
        func textFrame(_ id: String, _ text: String) -> [UInt8] {
            var payload: [UInt8] = [0x01, 0xFF, 0xFE]
            for unit in text.utf16 {
                payload.append(UInt8(unit & 0xFF))
                payload.append(UInt8((unit >> 8) & 0xFF))
            }
            return Array(id.utf8) + be32(payload.count) + [0x00, 0x00] + payload
        }

        func apicFrame(_ png: Data) -> [UInt8] {
            var payload: [UInt8] = [0x00]
            payload += Array("image/png".utf8) + [0x00]
            payload.append(0x03) // Front cover
            payload.append(0x00) // Empty description
            payload += [UInt8](png)
            return Array("APIC".utf8) + be32(payload.count) + [0x00, 0x00] + payload
        }

        var frames: [UInt8] = []
        frames += textFrame("TIT2", title)
        frames += textFrame("TPE1", artist)
        frames += textFrame("TALB", album)
        frames += textFrame("TPE2", albumArtist)
        frames += textFrame("TRCK", track)
        frames += textFrame("TPOS", disc)
        frames += apicFrame(artworkPNG)

        let id3Header: [UInt8] = Array("ID3".utf8) + [0x03, 0x00, 0x00] + synchsafe32(frames.count)
        // MPEG-1 Layer 3, 128 kbps, 44.1 kHz, stereo: 417 bytes por quadro (~26 ms).
        var mp3Frame = [UInt8](repeating: 0, count: 417)
        mp3Frame[0] = 0xFF
        mp3Frame[1] = 0xFB
        mp3Frame[2] = 0x90
        mp3Frame[3] = 0x00

        var audio: [UInt8] = []
        audio.reserveCapacity(417 * 20)
        for _ in 0..<20 {
            audio += mp3Frame
        }
        return Data(id3Header + frames + audio)
    }

    private func writeTaggedM4A(
        to outputURL: URL,
        title: String,
        artist: String,
        album: String,
        albumArtist: String,
        trackNumber: Int,
        discNumber: Int,
        artworkPNG: Data
    ) async throws {
        let rawURL = outputURL.deletingLastPathComponent().appendingPathComponent("raw-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: rawURL) }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ]
        let file = try AVAudioFile(forWriting: rawURL, settings: settings)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096)!
        buffer.frameLength = 4_096
        try file.write(from: buffer)

        let asset = AVURLAsset(url: rawURL)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            XCTFail("Não foi possível criar AVAssetExportSession para M4A")
            return
        }

        func stringItem(_ id: AVMetadataIdentifier, _ value: String) -> AVMutableMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = id
            item.value = value as NSString
            return item
        }

        let trackItem = AVMutableMetadataItem()
        trackItem.identifier = .iTunesMetadataTrackNumber
        trackItem.value = Data([0, 0, UInt8((trackNumber >> 8) & 0xFF), UInt8(trackNumber & 0xFF), 0, 12, 0, 0]) as NSData

        let discItem = AVMutableMetadataItem()
        discItem.identifier = .iTunesMetadataDiscNumber
        discItem.value = Data([0, 0, UInt8((discNumber >> 8) & 0xFF), UInt8(discNumber & 0xFF), 0, 2, 0, 0]) as NSData

        let artItem = AVMutableMetadataItem()
        artItem.identifier = .commonIdentifierArtwork
        artItem.value = artworkPNG as NSData
        artItem.dataType = kCMMetadataBaseDataType_PNG as String

        export.metadata = [
            stringItem(.commonIdentifierTitle, title),
            stringItem(.commonIdentifierArtist, artist),
            stringItem(.commonIdentifierAlbumName, album),
            stringItem(.iTunesMetadataAlbumArtist, albumArtist),
            trackItem,
            discItem,
            artItem
        ]
        try await export.export(to: outputURL, as: .m4a)
    }

    // MARK: - LinkedFoldersManager bounded concurrency

    @MainActor
    func testLinkedFoldersImportFilesUsesBoundedConcurrencyAndAggregatesPtBRErrors() async throws {
        let root = try makeTempDir("OctoLinkedImport")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = root.appendingPathComponent("iCloudAlbum", isDirectory: true)
        let docsDir = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let entries: [LinkedEntry] = try (1...10).map { idx in
            let name = String(format: "%02d.flac", idx)
            let fileURL = sourceDir.appendingPathComponent(name)
            try Data("track-\(idx)".utf8).write(to: fileURL)
            return LinkedEntry(relativePath: name, name: name, isFolder: false, size: 8, isCloudOnly: false)
        }

        let manager = LinkedFoldersManager(
            storeURL: root.appendingPathComponent("linked.json"),
            documentsDir: docsDir
        )
        manager.link(sourceDir)
        let folder = try XCTUnwrap(manager.folders.first)

        let tracker = ConcurrencyTracker()
        let failingNames: Set<String> = ["02.flac", "04.flac", "06.flac", "08.flac"]
        enum SimulatedCopyError: Error { case failed }

        let imported = await manager.importFiles(entries, from: folder) { src, dst in
            tracker.enter()
            defer { tracker.leave() }
            Thread.sleep(forTimeInterval: 0.06)
            if failingNames.contains(src.lastPathComponent) {
                throw SimulatedCopyError.failed
            }
            try LinkedFoldersManager.coordinatedCopy(from: src, to: dst)
        }

        let stats = tracker.snapshot
        XCTAssertEqual(imported, 6)
        XCTAssertEqual(stats.totalCalls, 10)
        XCTAssertGreaterThanOrEqual(stats.maxConcurrent, 2)
        XCTAssertLessThanOrEqual(stats.maxConcurrent, LinkedFoldersManager.maxConcurrentImports)
        XCTAssertNil(manager.progress)
        XCTAssertEqual(
            manager.errorMessage,
            "Não foi possível importar: 02.flac, 04.flac, 06.flac e mais 1."
        )
    }

    // MARK: - Concurrent artwork deduplication

    @MainActor
    func testConcurrentEnrichWithMetadataDeduplicatesArtworkOncePerAlbum() async throws {
        let dir = try makeTempDir("OctoArtworkDedup")
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Documents", isDirectory: true)
        let supportDir = dir.appendingPathComponent("AppSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let manager = OfflineManager(documentsDir: docsDir, appSupportDir: supportDir, scanOnInit: false)
        defer { manager.flushIndex() }

        let coverPNG = try XCTUnwrap(makeTestImage(width: 800, height: 800, color: .systemPurple).pngData())
        var pairs: [(DriveItem, URL)] = []
        for idx in 1...6 {
            let url = docsDir.appendingPathComponent("0\(idx) Faixa.flac")
            let data = makeFLACData(
                title: "Faixa \(idx)",
                artist: "Artista Concorrente",
                album: "Álbum Concorrente",
                trackNumber: "\(idx)",
                picture: coverPNG
            )
            try data.write(to: url)
            let item = DriveItem(
                id: "concurrent-\(idx)",
                name: url.lastPathComponent,
                mimeType: "audio/flac",
                size: Int64(data.count),
                folderName: "Álbum Concorrente"
            )
            pairs.append((item, url))
        }

        let tracker = ConcurrencyTracker()
        let enriched = await withTaskGroup(of: DriveItem.self) { group -> [DriveItem] in
            for (item, url) in pairs {
                group.addTask {
                    await manager.enrichWithMetadata(item: item, fileURL: url) { raw in
                        tracker.enter()
                        defer { tracker.leave() }
                        Thread.sleep(forTimeInterval: 0.05)
                        return MetadataExtractor.compressArtwork(raw)
                    }
                }
            }
            var out: [DriveItem] = []
            for await track in group { out.append(track) }
            return out
        }

        XCTAssertEqual(tracker.snapshot.totalCalls, 1)
        let filenames = Set(enriched.compactMap(\.artworkFilename))
        XCTAssertEqual(enriched.count, 6)
        XCTAssertEqual(filenames.count, 1)
        let artFile = try XCTUnwrap(filenames.first)
        let artURL = supportDir.appendingPathComponent("Artwork", isDirectory: true).appendingPathComponent(artFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: artURL.path))
    }

    // MARK: - performScan, resetEdits, importExternalFiles

    @MainActor
    func testPerformScanAndResetEditsWorkAcrossMultipleTracks() async throws {
        let dir = try makeTempDir("OctoScanReset")
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Documents", isDirectory: true)
        let supportDir = dir.appendingPathComponent("AppSupport", isDirectory: true)
        let album1Dir = docsDir.appendingPathComponent("Album1", isDirectory: true)
        let album2Dir = docsDir.appendingPathComponent("Album2", isDirectory: true)
        try FileManager.default.createDirectory(at: album1Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: album2Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let cover1 = try XCTUnwrap(makeTestImage(width: 600, height: 600, color: .systemRed).pngData())
        let cover2 = try XCTUnwrap(makeTestImage(width: 600, height: 600, color: .systemTeal).pngData())

        for idx in 1...4 {
            try makeFLACData(title: "A\(idx)", artist: "Banda 1", album: "Álbum 1", trackNumber: "\(idx)", picture: cover1)
                .write(to: album1Dir.appendingPathComponent("0\(idx).flac"))
            try makeFLACData(title: "B\(idx)", artist: "Banda 2", album: "Álbum 2", trackNumber: "\(idx)", picture: cover2)
                .write(to: album2Dir.appendingPathComponent("0\(idx).flac"))
        }

        let manager = OfflineManager(documentsDir: docsDir, appSupportDir: supportDir, scanOnInit: false)
        defer { manager.flushIndex() }

        await manager.scanDocumentsFolder()
        XCTAssertEqual(manager.downloadedTracks.count, 8)
        XCTAssertEqual(Set(manager.downloadedTracks.compactMap(\.artworkFilename)).count, 2)

        let allIDs = Set(manager.downloadedTracks.map(\.id))
        manager.applyEdits(TrackEdits(album: "Álbum Editado"), to: allIDs)
        XCTAssertTrue(manager.downloadedTracks.allSatisfy { $0.displayAlbum == "Álbum Editado" })

        await manager.resetEdits(for: allIDs)
        XCTAssertTrue(manager.downloadedTracks.allSatisfy { $0.userEdits == nil })
        XCTAssertEqual(Set(manager.downloadedTracks.map(\.displayAlbum)), ["Álbum 1", "Álbum 2"])
    }

    @MainActor
    func testImportExternalFilesTraversesNestedFoldersInBackground() async throws {
        let dir = try makeTempDir("OctoExternalImport")
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Documents", isDirectory: true)
        let supportDir = dir.appendingPathComponent("AppSupport", isDirectory: true)
        let externalAlbum = dir.appendingPathComponent("ExternalAlbum", isDirectory: true)
        let cd1 = externalAlbum.appendingPathComponent("CD 1", isDirectory: true)
        let cd2 = externalAlbum.appendingPathComponent("CD 2", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cd1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cd2, withIntermediateDirectories: true)

        for idx in 1...3 {
            try makeFLACData(title: "CD1-\(idx)", artist: "Artista", album: "Duplo", trackNumber: "\(idx)", discNumber: "1")
                .write(to: cd1.appendingPathComponent("0\(idx).flac"))
            try makeFLACData(title: "CD2-\(idx)", artist: "Artista", album: "Duplo", trackNumber: "\(idx)", discNumber: "2")
                .write(to: cd2.appendingPathComponent("0\(idx).flac"))
        }
        try Data("ignorar".utf8).write(to: cd1.appendingPathComponent("notas.txt"))

        let manager = OfflineManager(documentsDir: docsDir, appSupportDir: supportDir, scanOnInit: false)
        defer { manager.flushIndex() }

        await manager.importExternalFiles([externalAlbum])
        XCTAssertEqual(manager.downloadedTracks.count, 6)
        XCTAssertEqual(manager.importNotice?.kind, .done)
        XCTAssertTrue(FileManager.default.fileExists(atPath: docsDir.appendingPathComponent("Importadas/ExternalAlbum/CD 1/01.flac").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: docsDir.appendingPathComponent("Importadas/ExternalAlbum/CD 2/03.flac").path))
    }

    // MARK: - Background deletion & custom artwork offload

    @MainActor
    func testDeleteAndDeleteAllUpdateStateImmediatelyAndCleanDiskAsynchronously() async throws {
        let dir = try makeTempDir("OctoBackgroundDelete")
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Documents", isDirectory: true)
        let supportDir = dir.appendingPathComponent("AppSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let coverA = try XCTUnwrap(makeTestImage(width: 600, height: 600, color: .systemOrange).pngData())
        let coverB = try XCTUnwrap(makeTestImage(width: 600, height: 600, color: .systemGreen).pngData())

        let a1URL = docsDir.appendingPathComponent("a1.flac")
        let a2URL = docsDir.appendingPathComponent("a2.flac")
        let b1URL = docsDir.appendingPathComponent("b1.flac")
        try makeFLACData(title: "A1", artist: "Art A", album: "Alb A", picture: coverA).write(to: a1URL)
        try makeFLACData(title: "A2", artist: "Art A", album: "Alb A", picture: coverA).write(to: a2URL)
        try makeFLACData(title: "B1", artist: "Art B", album: "Alb B", picture: coverB).write(to: b1URL)

        let manager = OfflineManager(documentsDir: docsDir, appSupportDir: supportDir, scanOnInit: false)
        defer { manager.flushIndex() }
        await manager.scanDocumentsFolder()
        XCTAssertEqual(manager.downloadedTracks.count, 3)

        let trackA1 = try XCTUnwrap(manager.downloadedTracks.first { $0.displayTitle == "A1" })
        let artAFile = try XCTUnwrap(trackA1.artworkFilename)
        let artDir = supportDir.appendingPathComponent("Artwork", isDirectory: true)

        manager.delete(trackA1)
        // Estado em memória atualizado imediatamente na @MainActor.
        XCTAssertEqual(manager.downloadedTracks.count, 2)
        await manager.waitForBackgroundCleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: a1URL.path))
        // Capa compartilhada por A2 permanece no disco.
        XCTAssertTrue(FileManager.default.fileExists(atPath: artDir.appendingPathComponent(artAFile).path))

        manager.deleteAll()
        XCTAssertTrue(manager.downloadedTracks.isEmpty)
        await manager.waitForBackgroundCleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: a2URL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: b1URL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: artDir.path))
    }

    @MainActor
    func testApplyEditsWithCustomArtworkOffloads1200pxResizeAndCleansUnusedFiles() async throws {
        let dir = try makeTempDir("OctoCustomArt")
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Documents", isDirectory: true)
        let supportDir = dir.appendingPathComponent("AppSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let trackURL = docsDir.appendingPathComponent("01.flac")
        try makeFLACData(title: "Original", artist: "Artista", album: "Álbum").write(to: trackURL)

        let manager = OfflineManager(documentsDir: docsDir, appSupportDir: supportDir, scanOnInit: false)
        defer { manager.flushIndex() }
        await manager.scanDocumentsFolder()
        let track = try XCTUnwrap(manager.downloadedTracks.first)

        let firstImage = makeTestImage(width: 2000, height: 1600, color: .systemPink)
        await manager.applyEdits(TrackEdits(title: "Editada"), to: [track.id], artwork: firstImage)

        let updated = try XCTUnwrap(manager.downloadedTracks.first)
        XCTAssertEqual(updated.displayTitle, "Editada")
        let firstFilename = try XCTUnwrap(updated.artworkFilename)
        XCTAssertTrue(firstFilename.hasPrefix("custom-"))

        let artDir = supportDir.appendingPathComponent("Artwork", isDirectory: true)
        let firstData = try Data(contentsOf: artDir.appendingPathComponent(firstFilename))
        let savedFirst = try XCTUnwrap(UIImage(data: firstData))
        XCTAssertEqual(Int(savedFirst.size.width), 1200)
        XCTAssertEqual(Int(savedFirst.size.height), 960)

        let secondImage = makeTestImage(width: 1000, height: 1000, color: .systemIndigo)
        await manager.applyEdits(TrackEdits(), to: [track.id], artwork: secondImage)
        await manager.waitForBackgroundCleanup()

        let secondFilename = try XCTUnwrap(manager.downloadedTracks.first?.artworkFilename)
        XCTAssertNotEqual(secondFilename, firstFilename)
        XCTAssertTrue(FileManager.default.fileExists(atPath: artDir.appendingPathComponent(secondFilename).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: artDir.appendingPathComponent(firstFilename).path))
    }

    // MARK: - MetadataExtractor accuracy across FLAC, M4A, and MP3

    func testMetadataExtractorReadsFLACM4AAndMP3Accurately() async throws {
        let dir = try makeTempDir("OctoMetadataFormats")
        defer { try? FileManager.default.removeItem(at: dir) }

        let coverPNG = try XCTUnwrap(makeTestImage(width: 300, height: 300, color: .systemYellow).pngData())

        // 1. FLAC
        let flacURL = dir.appendingPathComponent("sample.flac")
        try makeFLACData(
            title: "Faixa FLAC",
            artist: "Artista FLAC",
            album: "Álbum FLAC",
            albumArtist: "Artista do Álbum FLAC",
            trackNumber: "4/12",
            discNumber: "2/2",
            picture: coverPNG
        ).write(to: flacURL)

        let flacMeta = await MetadataExtractor.extract(from: flacURL)
        XCTAssertEqual(flacMeta.title, "Faixa FLAC")
        XCTAssertEqual(flacMeta.artist, "Artista FLAC")
        XCTAssertEqual(flacMeta.album, "Álbum FLAC")
        XCTAssertEqual(flacMeta.albumArtist, "Artista do Álbum FLAC")
        XCTAssertEqual(flacMeta.trackNumber, 4)
        XCTAssertEqual(flacMeta.discNumber, 2)
        XCTAssertEqual(flacMeta.artworkData, coverPNG)

        // 2. MP3 (ID3v2.3)
        let mp3URL = dir.appendingPathComponent("sample.mp3")
        try makeMP3WithID3v23(
            title: "Faixa MP3",
            artist: "Artista MP3",
            album: "Álbum MP3",
            albumArtist: "Artista do Álbum MP3",
            track: "5/10",
            disc: "2/3",
            artworkPNG: coverPNG
        ).write(to: mp3URL)

        let mp3Meta = await MetadataExtractor.extract(from: mp3URL)
        XCTAssertEqual(mp3Meta.title, "Faixa MP3")
        XCTAssertEqual(mp3Meta.artist, "Artista MP3")
        XCTAssertEqual(mp3Meta.album, "Álbum MP3")
        XCTAssertEqual(mp3Meta.albumArtist, "Artista do Álbum MP3")
        XCTAssertEqual(mp3Meta.trackNumber, 5)
        XCTAssertEqual(mp3Meta.discNumber, 2)
        XCTAssertNotNil(mp3Meta.artworkData)
        XCTAssertEqual(mp3Meta.channelCount, 2)
        XCTAssertEqual(mp3Meta.isAtmos, false)
        XCTAssertGreaterThan(mp3Meta.durationSeconds ?? 0, 0)

        // 3. M4A (iTunes atoms)
        let m4aURL = dir.appendingPathComponent("sample.m4a")
        try await writeTaggedM4A(
            to: m4aURL,
            title: "Faixa M4A",
            artist: "Artista M4A",
            album: "Álbum M4A",
            albumArtist: "Artista do Álbum M4A",
            trackNumber: 7,
            discNumber: 2,
            artworkPNG: coverPNG
        )

        let m4aMeta = await MetadataExtractor.extract(from: m4aURL)
        XCTAssertEqual(m4aMeta.title, "Faixa M4A")
        XCTAssertEqual(m4aMeta.artist, "Artista M4A")
        XCTAssertEqual(m4aMeta.album, "Álbum M4A")
        XCTAssertEqual(m4aMeta.albumArtist, "Artista do Álbum M4A")
        XCTAssertEqual(m4aMeta.trackNumber, 7)
        XCTAssertEqual(m4aMeta.discNumber, 2)
        XCTAssertNotNil(m4aMeta.artworkData)
        XCTAssertEqual(m4aMeta.channelCount, 2)
        XCTAssertEqual(m4aMeta.isAtmos, false)
        XCTAssertGreaterThan(m4aMeta.durationSeconds ?? 0, 0)
    }
}
