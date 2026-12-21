import UIKit
import XCTest
@testable import Octo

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

    // MARK: - ArtworkSearch

    private func makeArtworkSearchSession(
        handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> URLSession {
        MockArtworkSearchURLProtocol.reset(handler: handler)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkSearchURLProtocol.self]
        return URLSession(configuration: config)
    }

    func testArtworkSearchClassifiesConnectivityErrors() {
        let offlineCodes: [URLError.Code] = [
            .notConnectedToInternet,
            .networkConnectionLost,
            .timedOut,
            .cannotFindHost,
            .cannotConnectToHost,
            .dnsLookupFailed,
            .dataNotAllowed
        ]
        for code in offlineCodes {
            XCTAssertTrue(
                ArtworkSearch.isConnectivityError(URLError(code)),
                "Código \(code) deveria ser classificado como erro de conectividade"
            )
        }

        XCTAssertFalse(ArtworkSearch.isConnectivityError(URLError(.cancelled)))
        XCTAssertFalse(ArtworkSearch.isConnectivityError(URLError(.badServerResponse)))
        XCTAssertFalse(ArtworkSearch.isConnectivityError(URLError(.cannotDecodeContentData)))
        XCTAssertFalse(ArtworkSearch.isConnectivityError(CancellationError()))
    }

    func testArtworkSearchThrowsOfflineWithoutHeadRequestWhenBothProvidersFailConnectivity() async {
        let session = makeArtworkSearchSession { request in
            if request.url?.host == "itunes.apple.com" {
                throw URLError(.notConnectedToInternet)
            }
            throw URLError(.timedOut)
        }
        defer { MockArtworkSearchURLProtocol.clear() }

        do {
            _ = try await ArtworkSearch.search("Pink Floyd", session: session)
            XCTFail("Era esperado ArtworkSearch.SearchError.offline")
        } catch let error as ArtworkSearch.SearchError {
            XCTAssertEqual(error, .offline)
        } catch {
            XCTFail("Erro inesperado: \(error)")
        }

        let requests = MockArtworkSearchURLProtocol.recordedRequests()
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }

    func testArtworkSearchReturnsPartialResultsWithoutHeadRequestWhenOneProviderFails() async throws {
        let itunesPayload = Data("""
        {
          "results": [
            {
              "collectionId": 42,
              "collectionName": "Wish You Were Here",
              "artistName": "Pink Floyd",
              "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/100x100bb.jpg"
            }
          ]
        }
        """.utf8)

        let session = makeArtworkSearchSession { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if url.host == "itunes.apple.com" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (response, itunesPayload)
            }
            throw URLError(.notConnectedToInternet)
        }
        defer { MockArtworkSearchURLProtocol.clear() }

        let results = try await ArtworkSearch.search("Pink Floyd", session: session)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.source, "Apple")
        XCTAssertEqual(results.first?.title, "Wish You Were Here")

        let requests = MockArtworkSearchURLProtocol.recordedRequests()
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }

    func testArtworkSearchReturnsEmptyWithoutOfflineErrorWhenOneProviderSucceedsEmpty() async throws {
        let emptyITunesPayload = Data(#"{"results":[]}"#.utf8)
        let session = makeArtworkSearchSession { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if url.host == "itunes.apple.com" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (response, emptyITunesPayload)
            }
            throw URLError(.cannotConnectToHost)
        }
        defer { MockArtworkSearchURLProtocol.clear() }

        let results = try await ArtworkSearch.search("Album Inexistente", session: session)
        XCTAssertTrue(results.isEmpty)

        let requests = MockArtworkSearchURLProtocol.recordedRequests()
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }
}

private final class MockArtworkSearchURLProtocol: URLProtocol {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
        var requests: [URLRequest] = []
    }

    private static let state = State()

    static func reset(handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        state.lock.lock()
        state.handler = handler
        state.requests = []
        state.lock.unlock()
    }

    static func clear() {
        state.lock.lock()
        state.handler = nil
        state.requests = []
        state.lock.unlock()
    }

    static func recordedRequests() -> [URLRequest] {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.requests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.state.lock.lock()
        Self.state.requests.append(request)
        let handler = Self.state.handler
        Self.state.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
