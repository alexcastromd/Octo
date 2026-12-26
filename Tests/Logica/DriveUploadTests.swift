import XCTest
@testable import Octo

/// Envio para o Drive com um Google simulado: quedas no meio, arquivo corrompido e repetições.
final class DriveUploadTests: XCTestCase {
    private var file: URL!
    private var content = Data()

    override func setUpWithError() throws {
        content = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        file = FileManager.default.temporaryDirectory.appendingPathComponent("OctoEnvio-\(UUID().uuidString).flac")
        try content.write(to: file)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    private func entry() -> DriveUploadEntry {
        DriveUploadEntry(trackID: "local-1", title: "Escorpião", fileName: "Escorpião.flac", mimeType: "audio/flac", folderName: nil)
    }

    private func engine(_ drive: FakeDrive, account: String = "conta") -> DriveUploadEngine {
        DriveUploadEngine(api: drive, accountID: account, send: { _, file, offset, _ in
            try await drive.receive(file: file, offset: offset)
        }, pause: { _ in })
    }

    /// Seja qual for o resultado, a música do iPhone tem que continuar idêntica.
    private func assertLocalFileUntouched(line: UInt = #line) {
        XCTAssertEqual(try? Data(contentsOf: file), content, line: line)
    }

    func testUploadsAndVerifies() async throws {
        let drive = FakeDrive()
        let done = try await engine(drive).upload(entry(), file: file) { _ in }
        let stored = await drive.files
        XCTAssertEqual(done.state, .saved)
        XCTAssertEqual(stored, [done.driveID: content])
        assertLocalFileUntouched()
    }

    func testResumesAfterDrops() async throws {
        let drive = FakeDrive()
        // Cai sem enviar nada, depois no meio, e só então termina.
        await drive.setDrops([0, 1_000_000, 1_500_000])
        let done = try await engine(drive).upload(entry(), file: file) { _ in }
        let stored = await drive.files
        let offsets = await drive.offsets
        XCTAssertEqual(done.state, .saved)
        XCTAssertEqual(offsets, [0, 0, 1_000_000, 2_500_000])
        XCTAssertEqual(Array(stored.values), [content])
        assertLocalFileUntouched()
    }

    /// O app foi fechado no meio: na próxima abertura continua a mesma sessão, sem cópia repetida.
    func testContinuesFromSavedEntry() async throws {
        let drive = FakeDrive()
        let saved = Saved()
        await drive.setDrops([1_000_000, 0, 0, 0, 0, 0, 0, 0])
        do {
            _ = try await engine(drive).upload(entry(), file: file) { await saved.set($0) }
            XCTFail("Deveria ter desistido")
        } catch { XCTAssertTrue(DriveUploadEngine.isOffline(error)) }

        await drive.setDrops([])
        let kept = await saved.entry
        let done = try await engine(drive).upload(XCTUnwrap(kept), file: file) { _ in }
        let sessions = await drive.sessionCount
        let last = await drive.offsets.last
        XCTAssertEqual(done.state, .saved)
        XCTAssertEqual(sessions, 1)
        XCTAssertEqual(last, 1_000_000)
    }

    /// Terminou de enviar, mas o app fechou antes de saber.
    func testFinishedWhileAppWasClosed() async throws {
        let drive = FakeDrive()
        let saved = Saved()
        _ = try await engine(drive).upload(entry(), file: file) { if $0.state == .sending { await saved.set($0) } }
        let kept = await saved.entry
        let again = try await engine(drive).upload(XCTUnwrap(kept), file: file) { _ in }
        let sends = await drive.offsets.count
        XCTAssertEqual(again.state, .saved)
        XCTAssertEqual(sends, 1)
    }

    func testDoesNotSendWhatIsAlreadyThere() async throws {
        let drive = FakeDrive()
        _ = try await engine(drive).upload(entry(), file: file) { _ in }
        let again = try await engine(drive).upload(entry(), file: file) { _ in }
        let count = await drive.files.count
        XCTAssertEqual(again.state, .alreadyThere)
        XCTAssertEqual(count, 1)
    }

    func testCorruptedCopyIsNeverSaved() async throws {
        let drive = FakeDrive()
        await drive.setCorrupts(true)
        do {
            _ = try await engine(drive).upload(entry(), file: file) { _ in }
            XCTFail("Cópia corrompida aceita")
        } catch { XCTAssertEqual(error as? DriveUploadError, .corrupted) }
        let stored = await drive.files
        XCTAssertTrue(stored.isEmpty)
        assertLocalFileUntouched()
    }

    func testExpiredSessionStartsOver() async throws {
        let drive = FakeDrive()
        await drive.setDrops([1_000_000])
        await drive.setExpiresOnce()
        let done = try await engine(drive).upload(entry(), file: file) { _ in }
        let stored = await drive.files
        let sessions = await drive.sessionCount
        XCTAssertEqual(done.state, .saved)
        XCTAssertEqual(sessions, 2)
        XCTAssertEqual(Array(stored.values), [content])
    }

    func testAnotherAccountDoesNotReuseSession() async throws {
        let drive = FakeDrive()
        var old = entry()
        old.sessionURL = URL(string: "https://exemplo.invalid/antiga")
        old.driveID = "antigo"
        old.accountID = "outra"
        let done = try await engine(drive).upload(old, file: file) { _ in }
        XCTAssertEqual(done.state, .saved)
        XCTAssertNotEqual(done.driveID, "antigo")
    }

    func testNoSpaceSendsNothing() async throws {
        let drive = FakeDrive()
        await drive.setFreeSpace(1000)
        do {
            _ = try await engine(drive).upload(entry(), file: file) { _ in }
            XCTFail("Enviou sem espaço")
        } catch { XCTAssertEqual(error as? DriveUploadError, .noDriveSpace) }
        let sessions = await drive.sessionCount
        XCTAssertEqual(sessions, 0)
    }

    func testResumableProtocol() {
        XCTAssertEqual(DriveUploadEngine.contentRange(from: 100, size: 1000), "bytes 100-999/1000")
        XCTAssertEqual(DriveUploadEngine.sessionStatus(code: 308, range: "bytes=0-524287"), .received(524288))
        XCTAssertEqual(DriveUploadEngine.sessionStatus(code: 308, range: nil), .received(0))
        XCTAssertEqual(DriveUploadEngine.sessionStatus(code: 200, range: nil), .complete)
        XCTAssertEqual(DriveUploadEngine.sessionStatus(code: 410, range: nil), .expired)
        XCTAssertNil(DriveUploadEngine.sessionStatus(code: 500, range: nil))
    }

    func testDriveDates() throws {
        let date = try XCTUnwrap(DriveFileDetails.date("2026-12-22T20:15:30.500Z"))
        XCTAssertEqual(date.timeIntervalSince1970, 1_797_970_530.5, accuracy: 0.01)
        XCTAssertNotNil(DriveFileDetails.date("2026-12-22T20:15:30Z"))
        XCTAssertNil(DriveFileDetails.date(nil))
    }
}

private actor Saved {
    var entry: DriveUploadEntry?
    func set(_ entry: DriveUploadEntry) { self.entry = entry }
}

private actor FakeDrive: DriveUploadAPI {
    var files: [String?: Data] = [:]
    var offsets: [Int64] = []
    var sessionCount = 0
    private var partial = Data()
    private var openID: String?
    private var size: Int64 = 0
    private var drops: [Int] = []
    private var corrupts = false
    private var expiresOnce = false
    private var free: Int64?

    func setDrops(_ value: [Int]) { drops = value }
    func setCorrupts(_ value: Bool) { corrupts = value }
    func setExpiresOnce() { expiresOnce = true }
    func setFreeSpace(_ value: Int64) { free = value }

    /// `drops`: quantos bytes chegam antes de a internet cair, em cada tentativa.
    func receive(file: URL, offset: Int64) throws {
        offsets.append(offset)
        let part = FileManager.default.temporaryDirectory.appendingPathComponent("OctoParte-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: part) }
        try DriveUploadEngine.copyRemainder(of: file, from: offset, to: part)
        let bytes = try Data(contentsOf: part)
        guard Int(offset) == partial.count else { throw DriveUploadError.http(400) }
        if !drops.isEmpty {
            partial.append(bytes.prefix(drops.removeFirst()))
            throw URLError(.networkConnectionLost)
        }
        partial.append(bytes)
        if corrupts { partial[0] ^= 1 }
        files[openID] = partial
    }

    private func remote(_ id: String) throws -> DriveRemoteFile? {
        guard let data = files[id] else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("OctoRemoto-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        return DriveRemoteFile(id: id, md5: DriveLibraryIndex.md5(of: url))
    }

    func find(name: String, md5: String) throws -> [DriveRemoteFile] {
        try files.keys.compactMap { try $0.flatMap(remote) }
    }
    func file(id: String) throws -> DriveRemoteFile? { try remote(id) }
    func freeSpace() -> Int64? { free }
    func folderID(album: String?) -> String { "pasta" }
    func newFileID() -> String { "arquivo-\(sessionCount + 1)" }
    func startSession(for entry: DriveUploadEntry, id: String, folderID: String) -> URL {
        sessionCount += 1
        openID = id
        partial = Data()
        size = entry.size ?? 0
        return URL(string: "https://exemplo.invalid/sessao-\(sessionCount)")!
    }
    func status(of session: URL, size: Int64) -> DriveSessionStatus {
        if expiresOnce {
            expiresOnce = false
            return .expired
        }
        return files[openID] != nil ? .complete : .received(Int64(partial.count))
    }
    func trash(id: String) { files[id] = nil }
}
