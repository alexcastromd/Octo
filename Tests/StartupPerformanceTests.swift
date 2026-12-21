import Foundation
import UIKit
import XCTest
@testable import Octo

final class StartupPerformanceTests: XCTestCase {
    private static let sessionKey = "playerSession.v1"

    private var tempDirs: [URL] = []
    private var savedSessionData: Data?

    private struct SavedSessionPayload: Codable {
        var queue: [DriveItem]
        var originalQueue: [DriveItem]
        var index: Int
        var time: Double
        var shuffled: Bool
    }

    private final class CountingFileManager: FileManager, @unchecked Sendable {
        private let lock = NSLock()
        private var recordedFileExistsPaths: [String] = []
        private var recordedAttributesPaths: [String] = []

        var fileExistsPaths: [String] {
            lock.lock()
            defer { lock.unlock() }
            return recordedFileExistsPaths
        }

        var attributesOfItemPaths: [String] {
            lock.lock()
            defer { lock.unlock() }
            return recordedAttributesPaths
        }

        func reset() {
            lock.lock()
            recordedFileExistsPaths.removeAll()
            recordedAttributesPaths.removeAll()
            lock.unlock()
        }

        override func fileExists(atPath path: String) -> Bool {
            lock.lock()
            recordedFileExistsPaths.append(path)
            lock.unlock()
            return super.fileExists(atPath: path)
        }

        override func attributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
            lock.lock()
            recordedAttributesPaths.append(path)
            lock.unlock()
            return try super.attributesOfItem(atPath: path)
        }
    }

    override func setUp() {
        super.setUp()
        savedSessionData = UserDefaults.standard.data(forKey: Self.sessionKey)
        UserDefaults.standard.removeObject(forKey: Self.sessionKey)
    }

    override func tearDown() {
        if let savedSessionData {
            UserDefaults.standard.set(savedSessionData, forKey: Self.sessionKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.sessionKey)
        }
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeTempEnvironment() throws -> (docsDir: URL, supportDir: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("StartupPerformanceTests-\(UUID().uuidString)", isDirectory: true)
        let docsDir = root.appendingPathComponent("Documents", isDirectory: true)
        let supportDir = root.appendingPathComponent("AppSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        tempDirs.append(root)
        return (docsDir, supportDir)
    }

    private func writeLibraryIndex(_ items: [DriveItem], in supportDir: URL) throws {
        let data = try JSONEncoder().encode(items)
        try data.write(to: supportDir.appendingPathComponent("library_index.json"), options: .atomic)
    }

    private func makeJPEGData(side: Int = 200, color: UIColor = .systemOrange) -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let image = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        return image.jpegData(compressionQuality: 0.85) ?? Data()
    }

    private func saveSession(
        queue: [DriveItem],
        originalQueue: [DriveItem]? = nil,
        index: Int = 0,
        time: Double = 0,
        shuffled: Bool = false
    ) throws {
        let payload = SavedSessionPayload(
            queue: queue,
            originalQueue: originalQueue ?? queue,
            index: index,
            time: time,
            shuffled: shuffled
        )
        let data = try JSONEncoder().encode(payload)
        UserDefaults.standard.set(data, forKey: Self.sessionKey)
    }

    // MARK: - Acceptance Criteria Tests

    @MainActor
    func testOfflineManagerInitRebuildsDerivedDataOnce() throws {
        let env = try makeTempEnvironment()
        let countingFM = CountingFileManager()

        var track1 = DriveItem(
            id: "track-1",
            name: "01 Abertura.flac",
            mimeType: "audio/flac",
            size: 1024,
            folderName: nil,
            localRelativePath: "Importadas/01 Abertura.flac",
            isLocalImport: true
        )
        track1.metaTitle = "Original"
        track1.metaArtist = "Banda Teste"
        track1.metaAlbum = "Disco Teste"
        track1.userEdits = TrackEdits(title: "Título Editado")

        var track2 = DriveItem(
            id: "track-2",
            name: "02 Final.flac",
            mimeType: "audio/flac",
            size: nil,
            folderName: nil,
            localRelativePath: "Importadas/02 Final.flac",
            isLocalImport: true
        )
        track2.metaTitle = "Final"
        track2.metaArtist = "Banda Teste"
        track2.metaAlbum = "Disco Teste"

        try writeLibraryIndex([track1, track2], in: env.supportDir)

        let offline = OfflineManager(
            documentsDir: env.docsDir,
            appSupportDir: env.supportDir,
            scanOnInit: false,
            fileManager: countingFM,
            shortcutUpdater: {}
        )
        defer { offline.flushIndex() }

        XCTAssertEqual(offline.libraryRevision, 1, "OfflineManager.init deve executar rebuildDerivedData() exatamente uma vez")
        XCTAssertEqual(offline.downloadedTracks.count, 2)
        XCTAssertEqual(offline.downloadedTracks.first(where: { $0.id == "track-1" })?.metaTitle, "Título Editado")
        XCTAssertEqual(offline.albums.count, 1)
        XCTAssertEqual(offline.artists.count, 1)
        XCTAssertEqual(offline.totalStorageBytes, 1024)
        XCTAssertTrue(
            countingFM.attributesOfItemPaths.isEmpty,
            "rebuildDerivedData() não deve chamar FileManager.attributesOfItem na abertura"
        )
    }

    @MainActor
    func testOfflineManagerLoadIndexSkipsPerTrackFileExistsAndScanPrunesMissing() async throws {
        let env = try makeTempEnvironment()
        let importDir = env.docsDir.appendingPathComponent("Importadas", isDirectory: true)
        try FileManager.default.createDirectory(at: importDir, withIntermediateDirectories: true)

        let presentURL = importDir.appendingPathComponent("presente.flac")
        try Data("fLaC".utf8).write(to: presentURL)

        var presentTrack = DriveItem(
            id: "track-present",
            name: "presente.flac",
            mimeType: "audio/flac",
            size: 4,
            folderName: nil,
            localRelativePath: "Importadas/presente.flac",
            isLocalImport: true
        )
        presentTrack.metadataVersion = OfflineManager.currentMetadataVersion
        presentTrack.channelCount = 2
        presentTrack.isAtmos = false

        var missingTrack = DriveItem(
            id: "track-missing",
            name: "apagada.flac",
            mimeType: "audio/flac",
            size: 512,
            folderName: nil,
            localRelativePath: "Importadas/apagada.flac",
            isLocalImport: true
        )
        missingTrack.metadataVersion = OfflineManager.currentMetadataVersion
        missingTrack.channelCount = 2
        missingTrack.isAtmos = false

        try writeLibraryIndex([presentTrack, missingTrack], in: env.supportDir)

        let countingFM = CountingFileManager()
        let offline = OfflineManager(
            documentsDir: env.docsDir,
            appSupportDir: env.supportDir,
            scanOnInit: false,
            fileManager: countingFM,
            shortcutUpdater: {}
        )
        defer { offline.flushIndex() }

        let perTrackChecks = countingFM.fileExistsPaths.filter {
            $0.hasSuffix("presente.flac") || $0.hasSuffix("apagada.flac")
        }
        XCTAssertTrue(
            perTrackChecks.isEmpty,
            "loadIndex() não deve executar fileExists por faixa durante init; chamadas: \(perTrackChecks)"
        )
        XCTAssertEqual(offline.downloadedTracks.count, 2)

        await offline.scanDocumentsFolder()

        XCTAssertEqual(
            offline.downloadedTracks.map(\.id),
            ["track-present"],
            "scanDocumentsFolder() deve remover faixas cujos arquivos sumiram do disco"
        )
    }

    @MainActor
    func testShortcutUpdatesRunAsynchronouslyOnceAndCoalesceWithOnAppear() async throws {
        let env = try makeTempEnvironment()

        var track = DriveItem(
            id: "track-shortcut",
            name: "01 Faixa.flac",
            mimeType: "audio/flac",
            size: 256,
            folderName: nil,
            localRelativePath: "Importadas/01 Faixa.flac",
            isLocalImport: true
        )
        track.metaArtist = "Artista"
        track.metaAlbum = "Álbum Siri"
        try writeLibraryIndex([track], in: env.supportDir)

        var shortcutUpdateCount = 0
        let offline = OfflineManager(
            documentsDir: env.docsDir,
            appSupportDir: env.supportDir,
            scanOnInit: false,
            shortcutUpdater: {
                shortcutUpdateCount += 1
            }
        )
        defer { offline.flushIndex() }

        XCTAssertEqual(
            shortcutUpdateCount,
            0,
            "updateAppShortcutParameters() não deve rodar de forma síncrona durante init"
        )

        // Simula o `.onAppear` do OctoApp disparando antes ou depois da tarefa agendada no init.
        offline.syncAppShortcutsIfNeeded()
        XCTAssertEqual(shortcutUpdateCount, 0)

        await offline.waitForShortcutSyncForTesting()
        XCTAssertEqual(shortcutUpdateCount, 1)

        // Lista de álbuns inalterada não deve disparar nova atualização.
        offline.syncAppShortcutsIfNeeded()
        await offline.waitForShortcutSyncForTesting()
        XCTAssertEqual(shortcutUpdateCount, 1)
    }

    @MainActor
    func testRestoreSessionRestoresMetadataWithoutDiskReadsAndLoadsArtworkAsync() async throws {
        let env = try makeTempEnvironment()
        let importDir = env.docsDir.appendingPathComponent("Importadas", isDirectory: true)
        let artworkDir = env.supportDir.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: importDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: artworkDir, withIntermediateDirectories: true)

        try Data("fLaC".utf8).write(to: importDir.appendingPathComponent("faixa.flac"))
        try makeJPEGData(side: 300, color: .systemOrange)
            .write(to: artworkDir.appendingPathComponent("cover-test.jpg"), options: .atomic)

        var track = DriveItem(
            id: "track-art",
            name: "faixa.flac",
            mimeType: "audio/flac",
            size: 4,
            folderName: nil,
            localRelativePath: "Importadas/faixa.flac",
            isLocalImport: true
        )
        track.metaTitle = "Faixa com Capa"
        track.metaArtist = "Artista"
        track.metaAlbum = "Álbum"
        track.durationSeconds = 245
        track.artworkFilename = "cover-test.jpg"

        try saveSession(queue: [track], originalQueue: [track], index: 0, time: 42.5)

        let countingFM = CountingFileManager()
        let offline = OfflineManager(
            documentsDir: env.docsDir,
            appSupportDir: env.supportDir,
            scanOnInit: false,
            fileManager: countingFM,
            shortcutUpdater: {}
        )
        defer { offline.flushIndex() }

        let player = AudioPlayerManager()
        player.bind(auth: GoogleAuthService(), offline: offline)

        countingFM.reset()
        player.restoreSession()

        XCTAssertEqual(player.currentTrack?.id, "track-art")
        XCTAssertEqual(player.queue.map(\.id), ["track-art"])
        XCTAssertEqual(player.originalQueueForTesting.map(\.id), ["track-art"])
        XCTAssertEqual(player.currentIndex, 0)
        XCTAssertEqual(player.duration, 245)
        XCTAssertEqual(player.pendingResumeTimeForTesting ?? -1, 42.5, accuracy: 0.001)
        XCTAssertTrue(
            countingFM.fileExistsPaths.isEmpty,
            "restoreSession() não deve fazer fileExists síncrono"
        )
        XCTAssertNil(
            player.currentArtwork,
            "restoreSession() não deve decodificar capa do disco de forma síncrona"
        )
        XCTAssertNil(
            player.currentArtworkTint,
            "restoreSession() não deve calcular cor da capa do disco de forma síncrona"
        )

        await player.waitForRestoredSessionTasksForTesting()

        XCTAssertNotNil(player.currentArtwork, "Capa deve ser carregada de forma assíncrona após restoreSession()")
        XCTAssertNotNil(player.currentArtworkTint, "Cor marcante deve ser calculada de forma assíncrona após restoreSession()")
    }

    @MainActor
    func testRestoreSessionPrunesMissingLocalImportsAsynchronously() async throws {
        let env = try makeTempEnvironment()
        let importDir = env.docsDir.appendingPathComponent("Importadas", isDirectory: true)
        try FileManager.default.createDirectory(at: importDir, withIntermediateDirectories: true)
        try Data("fLaC".utf8).write(to: importDir.appendingPathComponent("ok.flac"))

        let okTrack = DriveItem(
            id: "local-ok",
            name: "ok.flac",
            mimeType: "audio/flac",
            size: 4,
            folderName: nil,
            localRelativePath: "Importadas/ok.flac",
            isLocalImport: true
        )
        let missingTrack = DriveItem(
            id: "local-missing",
            name: "sumiu.flac",
            mimeType: "audio/flac",
            size: 128,
            folderName: nil,
            localRelativePath: "Importadas/sumiu.flac",
            isLocalImport: true
        )

        try saveSession(
            queue: [okTrack, missingTrack],
            originalQueue: [missingTrack, okTrack],
            index: 0,
            time: 15.0
        )

        let offline = OfflineManager(
            documentsDir: env.docsDir,
            appSupportDir: env.supportDir,
            scanOnInit: false,
            shortcutUpdater: {}
        )
        defer { offline.flushIndex() }

        let player = AudioPlayerManager()
        player.bind(auth: GoogleAuthService(), offline: offline)
        player.restoreSession()

        XCTAssertEqual(player.queue.map(\.id), ["local-ok", "local-missing"])
        XCTAssertEqual(player.originalQueueForTesting.map(\.id), ["local-missing", "local-ok"])

        await player.waitForRestoredSessionTasksForTesting()

        XCTAssertEqual(player.queue.map(\.id), ["local-ok"])
        XCTAssertEqual(player.originalQueueForTesting.map(\.id), ["local-ok"])
        XCTAssertEqual(player.currentTrack?.id, "local-ok")
        XCTAssertEqual(player.currentIndex, 0)
        XCTAssertEqual(player.pendingResumeTimeForTesting ?? -1, 15.0, accuracy: 0.001)
    }

    @MainActor
    func testRestoreSessionPrunesMissingCurrentLocalImportWithoutCrashing() async throws {
        let env = try makeTempEnvironment()
        let missingTrack = DriveItem(
            id: "local-only-missing",
            name: "sumiu.flac",
            mimeType: "audio/flac",
            size: 128,
            folderName: nil,
            localRelativePath: "Importadas/sumiu.flac",
            isLocalImport: true
        )

        try saveSession(
            queue: [missingTrack],
            originalQueue: [missingTrack],
            index: 0,
            time: 30.0
        )

        let offline = OfflineManager(
            documentsDir: env.docsDir,
            appSupportDir: env.supportDir,
            scanOnInit: false,
            shortcutUpdater: {}
        )
        defer { offline.flushIndex() }

        let player = AudioPlayerManager()
        player.bind(auth: GoogleAuthService(), offline: offline)
        player.restoreSession()

        XCTAssertEqual(player.currentTrack?.id, "local-only-missing")

        await player.waitForRestoredSessionTasksForTesting()

        XCTAssertTrue(player.queue.isEmpty)
        XCTAssertTrue(player.originalQueueForTesting.isEmpty)
        XCTAssertNil(player.currentTrack)
        XCTAssertNil(player.pendingResumeTimeForTesting)
    }
}
