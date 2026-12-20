import UIKit
import XCTest
@testable import Drive71Player

final class ArtworkStoreTests: XCTestCase {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArtworkStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeImageData(side: Int, color: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let image = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        return image.pngData() ?? Data()
    }

    func testCompressArtworkCaps2000PixelCoverTo600Pixels() {
        let raw = makeImageData(side: 2000, color: .systemIndigo)
        let compressed = MetadataExtractor.compressArtwork(raw)
        let decoded = UIImage(data: compressed)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.cgImage?.width, 600)
        XCTAssertEqual(decoded?.cgImage?.height, 600)
    }

    func testNoAlbumSinglesBySameArtistHaveDistinctArtworkKeys() {
        var singleA = DriveItem(
            id: "single-a",
            name: "Single A.flac",
            mimeType: "audio/flac",
            size: 1000,
            folderName: nil
        )
        singleA.metaArtist = "Artista X"

        var singleB = DriveItem(
            id: "single-b",
            name: "Single B.flac",
            mimeType: "audio/flac",
            size: 1000,
            folderName: nil
        )
        singleB.metaArtist = "Artista X"

        XCTAssertEqual(singleA.displayAlbum, DriveItem.noAlbumTitle)
        XCTAssertEqual(singleB.displayAlbum, DriveItem.noAlbumTitle)
        XCTAssertNotEqual(
            OfflineManager.artworkHashKey(for: singleA),
            OfflineManager.artworkHashKey(for: singleB),
            "Singles sem álbum do mesmo artista devem gerar chaves de capa distintas"
        )

        var albumTrack1 = singleA
        albumTrack1.metaAlbum = "Disco 1"
        var albumTrack2 = singleB
        albumTrack2.metaAlbum = "Disco 1"
        XCTAssertEqual(
            OfflineManager.artworkHashKey(for: albumTrack1),
            OfflineManager.artworkHashKey(for: albumTrack2),
            "Faixas do mesmo álbum continuam compartilhando uma única capa"
        )
    }

    func testWriteArtworkDataReturnsFalseOnWriteFailure() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let raw = makeImageData(side: 400, color: .systemTeal)
        let missingParent = dir.appendingPathComponent("nao-existe/capa.jpg")
        let wrote = OfflineManager.writeArtworkData(raw, to: missingParent)
        XCTAssertFalse(wrote)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingParent.path))
    }

    func testArtworkStoreSeparatesPixelTiersAndEvictsOnMemoryWarning() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpeg = MetadataExtractor.compressArtwork(makeImageData(side: 800, color: .systemOrange))
        try jpeg.write(to: dir.appendingPathComponent("cover.jpg"), options: .atomic)

        let center = NotificationCenter()
        let store = ArtworkStore(
            directory: dir,
            costLimit: ArtworkStore.defaultCostLimit,
            notificationCenter: center
        )

        XCTAssertEqual(store.totalCostLimit, ArtworkStore.defaultCostLimit)
        XCTAssertNil(store.cachedImage(for: "cover.jpg", size: .thumb))
        XCTAssertNil(store.cachedImage(for: "cover.jpg", size: .full))

        let thumb = await store.loadImage(for: "cover.jpg", size: .thumb)
        let full = await store.loadImage(for: "cover.jpg", size: .full)

        XCTAssertEqual(thumb?.cgImage?.width, ArtworkSize.thumb.rawValue)
        XCTAssertEqual(full?.cgImage?.width, 600)
        XCTAssertEqual(store.cachedImage(for: "cover.jpg", size: .thumb)?.cgImage?.width, ArtworkSize.thumb.rawValue)
        XCTAssertEqual(store.cachedImage(for: "cover.jpg", size: .full)?.cgImage?.width, 600)

        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertNil(store.cachedImage(for: "cover.jpg", size: .thumb))
        XCTAssertNil(store.cachedImage(for: "cover.jpg", size: .full))
    }

    func testArtworkStoreDeduplicatesConcurrentLoads() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let counter = Counter()
        let sampleData = makeImageData(side: 64, color: .systemPink)
        let store = ArtworkStore(
            directory: dir,
            notificationCenter: NotificationCenter()
        ) { _, _ in
            counter.increment()
            Thread.sleep(forTimeInterval: 0.05)
            guard let img = UIImage(data: sampleData) else { return nil }
            return (img, 64 * 64 * 4)
        }

        let results = await withTaskGroup(of: UIImage?.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    await store.loadImage(for: "shared.jpg", size: .thumb)
                }
            }
            var images: [UIImage?] = []
            for await image in group {
                images.append(image)
            }
            return images
        }

        XCTAssertEqual(counter.count, 1)
        XCTAssertEqual(results.compactMap { $0 }.count, 5)
    }

    func testArtworkStoreRemoveEvictsTargetFilenameOnly() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpegA = MetadataExtractor.compressArtwork(makeImageData(side: 400, color: .systemBlue))
        let jpegB = MetadataExtractor.compressArtwork(makeImageData(side: 400, color: .systemGreen))
        try jpegA.write(to: dir.appendingPathComponent("a.jpg"), options: .atomic)
        try jpegB.write(to: dir.appendingPathComponent("b.jpg"), options: .atomic)

        let store = ArtworkStore(directory: dir, notificationCenter: NotificationCenter())
        _ = await store.loadImage(for: "a.jpg", size: .thumb)
        _ = await store.loadImage(for: "a.jpg", size: .full)
        _ = await store.loadImage(for: "b.jpg", size: .thumb)

        store.remove(filename: "a.jpg")
        XCTAssertNil(store.cachedImage(for: "a.jpg", size: .thumb))
        XCTAssertNil(store.cachedImage(for: "a.jpg", size: .full))
        XCTAssertNotNil(store.cachedImage(for: "b.jpg", size: .thumb))
    }
}
