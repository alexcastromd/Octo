import Foundation
import XCTest
@testable import Drive71Player

final class TrackCancellationTests: XCTestCase {
    private func mp4Box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let total = 8 + body.count
        let sizeBytes: [UInt8] = [
            UInt8((total >> 24) & 0xFF),
            UInt8((total >> 16) & 0xFF),
            UInt8((total >> 8) & 0xFF),
            UInt8(total & 0xFF)
        ]
        return sizeBytes + Array(type.utf8) + body
    }

    func testMP4Dec3ReaderFindDec3StopsImmediatelyOnCancel() async {
        let atmos: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 16]
        let padding = mp4Box("free", [UInt8](repeating: 0, count: 96 * 1024))
        let stsd = mp4Box("stsd", [0, 0, 0, 0, 0, 0, 0, 1] + mp4Box("ec-3", [UInt8](repeating: 0, count: 28) + mp4Box("dec3", atmos)))
        let trak = mp4Box("trak", mp4Box("mdia", mp4Box("minf", mp4Box("stbl", stsd))))
        let file = mp4Box("ftyp", Array("M4A ".utf8)) + padding + mp4Box("moov", trak)

        let lock = NSLock()
        var requestCount = 0
        let firstRequestEntered = expectation(description: "Primeiro pedido iniciado")
        var resumeFirstRequest: CheckedContinuation<Void, Never>?

        let task = Task {
            await MP4Dec3Reader.findDec3 { start, end in
                let isFirst: Bool = {
                    lock.lock()
                    requestCount += 1
                    let first = (requestCount == 1)
                    lock.unlock()
                    return first
                }()
                if isFirst {
                    await withCheckedContinuation { continuation in
                        lock.lock()
                        resumeFirstRequest = continuation
                        lock.unlock()
                        firstRequestEntered.fulfill()
                    }
                }
                guard start < file.count else { return nil }
                return (Array(file[start...min(end, file.count - 1)]), file.count)
            }
        }

        await fulfillment(of: [firstRequestEntered], timeout: 2.0)
        task.cancel()
        lock.lock()
        let continuation = resumeFirstRequest
        resumeFirstRequest = nil
        lock.unlock()
        continuation?.resume()

        let payload = await task.value
        XCTAssertNil(payload)
        lock.lock()
        let count = requestCount
        lock.unlock()
        XCTAssertEqual(count, 1)
    }

    func testMP4Dec3ReaderReadRemoteCancelsInFlightRequest() async {
        let state = StubURLProtocolState()
        CancellationStubURLProtocol.state = state
        defer { CancellationStubURLProtocol.state = nil }

        let started = expectation(description: "Primeiro pedido Range iniciado")
        let stopped = expectation(description: "Pedido Range interrompido ao cancelar")
        state.onStart = { _, _ in
            started.fulfill()
        }
        state.onStop = {
            stopped.fulfill()
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CancellationStubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let url = URL(string: "https://example.invalid/atmos-track.m4a")!
        let task = Task {
            await MP4Dec3Reader.readRemote(url: url, token: "test-token", session: session)
        }

        await fulfillment(of: [started], timeout: 2.0)
        task.cancel()
        let payload = await task.value
        await fulfillment(of: [stopped], timeout: 2.0)

        XCTAssertNil(payload)
        XCTAssertEqual(state.startedCount, 1)
        XCTAssertEqual(state.stoppedCount, 1)
    }

    func testCachedDolbyFileCancelsPriorDownloadsOnRapidSkips() async throws {
        let state = StubURLProtocolState()
        CancellationStubURLProtocol.state = state
        defer { CancellationStubURLProtocol.state = nil }

        let firstStarted = expectation(description: "Download 1 iniciado")
        let secondStarted = expectation(description: "Download 2 iniciado")
        state.onStart = { request, proto in
            guard let url = request.url else { return }
            if url.lastPathComponent == "track-1.ec3" {
                firstStarted.fulfill()
            } else if url.lastPathComponent == "track-2.ec3" {
                secondStarted.fulfill()
            } else if url.lastPathComponent == "track-3.ec3" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                proto.client?.urlProtocol(proto, didLoad: Data([0x0B, 0x77, 0x01, 0x02]))
                proto.client?.urlProtocolDidFinishLoading(proto)
            }
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CancellationStubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DolbyCacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func makeTrack(_ id: String) -> DriveItem {
            DriveItem(id: id, name: "\(id).ec3", mimeType: "audio/eac3", size: nil, folderName: nil)
        }

        let task1 = Task {
            try await AudioPlayerManager.cachedDolbyFile(
                for: makeTrack("track-1"),
                from: URL(string: "https://example.invalid/track-1.ec3")!,
                token: "test-token",
                session: session,
                cacheDirectory: tempDir
            )
        }
        await fulfillment(of: [firstStarted], timeout: 2.0)
        task1.cancel()

        let task2 = Task {
            try await AudioPlayerManager.cachedDolbyFile(
                for: makeTrack("track-2"),
                from: URL(string: "https://example.invalid/track-2.ec3")!,
                token: "test-token",
                session: session,
                cacheDirectory: tempDir
            )
        }
        await fulfillment(of: [secondStarted], timeout: 2.0)
        task2.cancel()

        let task3 = Task {
            try await AudioPlayerManager.cachedDolbyFile(
                for: makeTrack("track-3"),
                from: URL(string: "https://example.invalid/track-3.ec3")!,
                token: "test-token",
                session: session,
                cacheDirectory: tempDir
            )
        }

        do {
            _ = try await task1.value
            XCTFail("Download cancelado da faixa 1 não deveria concluir")
        } catch {
            // Esperado: CancellationError ou URLError(.cancelled)
        }
        do {
            _ = try await task2.value
            XCTFail("Download cancelado da faixa 2 não deveria concluir")
        } catch {
            // Esperado: CancellationError ou URLError(.cancelled)
        }

        let cachedURL = try await task3.value
        XCTAssertEqual(cachedURL.lastPathComponent, "track-3.ec3")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("track-1.ec3").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("track-2.ec3").path))
        XCTAssertEqual(state.startedCount, 3)
        XCTAssertGreaterThanOrEqual(state.stoppedCount, 2)
    }
}

private final class StubURLProtocolState {
    private let lock = NSLock()
    private var _startedCount = 0
    private var _stoppedCount = 0
    var onStart: ((URLRequest, URLProtocol) -> Void)?
    var onStop: (() -> Void)?

    var startedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _startedCount
    }

    var stoppedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _stoppedCount
    }

    func recordStart() -> ((URLRequest, URLProtocol) -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        _startedCount += 1
        return onStart
    }

    func recordStop() -> (() -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        _stoppedCount += 1
        return onStop
    }
}

private final class CancellationStubURLProtocol: URLProtocol {
    private static let stateLock = NSLock()
    private static var _state: StubURLProtocolState?

    static var state: StubURLProtocolState? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _state
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            _state = newValue
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.state?.recordStart()
        handler?(request, self)
    }

    override func stopLoading() {
        let handler = Self.state?.recordStop()
        handler?()
    }
}
