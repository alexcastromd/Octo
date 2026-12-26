import XCTest
@testable import Octo

/// O que já está no iPhone, visto a partir do Drive, e a proteção do índice da biblioteca.
final class DriveLibraryTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("OctoDrive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func item(_ id: String, _ name: String, size: Int64? = 10, md5: String? = nil, links: [String]? = nil) -> DriveItem {
        DriveItem(id: id, name: name, mimeType: "audio/flac", size: size, folderName: nil, contentMD5: md5, linkedDriveIDs: links)
    }

    private func folder(_ id: String, _ name: String) -> DriveItem {
        DriveItem(id: id, name: name, mimeType: "application/vnd.google-apps.folder", size: nil, folderName: nil)
    }

    // MARK: - Estado de cada música

    func testStatus() {
        let imported = item("local-1", "Escorpião.flac", links: ["copia"])
        let index = DriveLibraryIndex(tracks: [item("baixada", "Outra.flac", md5: "a"), imported, item("local-2", "01.flac")])

        XCTAssertEqual(index.status(of: item("baixada", "Outra.flac", md5: "a")), .onPhone)
        // Mesmo tamanho, conteúdo diferente: mixagem nova da mesma duração.
        XCTAssertEqual(index.status(of: item("baixada", "Outra.flac", md5: "b")), .outdated)
        XCTAssertEqual(index.status(of: item("copia", "Escorpião.flac")), .onPhone)
        XCTAssertEqual(index.status(of: item("x", "ESCORPIAO (1).m4a", size: 99)), .maybe(imported))
        XCTAssertEqual(index.status(of: item("y", "Inédita.flac")), .missing)
        // "01" não identifica música nenhuma.
        XCTAssertEqual(index.status(of: item("z", "01.flac")), .missing)
    }

    /// Atalhos do Drive vêm sem tamanho nem MD5: não podem parecer versão nova.
    func testUnknownContentIsNotOutdated() {
        let index = DriveLibraryIndex(tracks: [item("a", "A.flac", md5: "a")])
        XCTAssertEqual(index.status(of: item("a", "A.flac", size: nil)), .onPhone)
    }

    func testSummaryLeavesDoubtfulOut() {
        let index = DriveLibraryIndex(tracks: [item("a", "A.flac", md5: "a"), item("local", "B.flac")])
        let summary = index.summary(of: [
            item("a", "A.flac", md5: "nova"), item("b", "B.flac"), item("c", "C.flac", size: 30), item("d", "D.flac", size: nil)
        ])
        XCTAssertEqual(summary.total, 4)
        XCTAssertEqual(summary.onPhone, 1)
        XCTAssertEqual(summary.outdated, 1)
        XCTAssertEqual(summary.maybe, 1)
        XCTAssertEqual(summary.missing.map(\.id), ["c", "d"])
        XCTAssertEqual(summary.missingBytes, 30)
        XCTAssertTrue(summary.hasUnknownSize)
    }

    // MARK: - Reconhecer pelo conteúdo

    func testLinksSameContentAndDropsChanged() {
        let tracks = [item("local-1", "A.flac", md5: "a", links: ["velho"]), item("local-2", "A 2.flac", md5: "a")]
        let drive = [item("d1", "Outro nome.flac", md5: "a"), item("velho", "A.flac", md5: "mudou")]
        XCTAssertEqual(DriveLibraryIndex.links(tracks: tracks, driveItems: drive), ["local-1": ["d1"]])

        // Repetir não muda nada: a biblioteca não é refeita à toa.
        let linked = [item("local-1", "A.flac", md5: "a", links: ["d1"])]
        XCTAssertTrue(DriveLibraryIndex.links(tracks: linked, driveItems: [drive[0]]).isEmpty)
        // Um arquivo fora desta lista do Drive não perde o vínculo.
        XCTAssertTrue(DriveLibraryIndex.links(tracks: linked, driveItems: []).isEmpty)
    }

    func testOnlyReadsFilesThatCouldMatch() {
        let tracks = [
            item("local-1", "A.flac", size: 10), item("local-2", "B.flac", size: 11), item("local-3", "C.flac", size: 10, md5: "c"),
            item("d-flac", "D.flac", size: 20), item("d-wav", "E.wav", size: 30)
        ]
        let drive = [
            item("novo", "X.flac", size: 10, md5: "x"), item("d-flac", "D.flac", size: 20, md5: "d"), item("d-wav", "E.wav", size: 30, md5: "e")
        ]
        XCTAssertEqual(DriveLibraryIndex.needingMD5(tracks: tracks, driveItems: drive).map(\.id), ["local-1", "d-wav"])
    }

    func testMD5() throws {
        let url = dir.appendingPathComponent("a.bin")
        try Data("abc".utf8).write(to: url)
        XCTAssertEqual(DriveLibraryIndex.md5(of: url), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertNil(DriveLibraryIndex.md5(of: dir.appendingPathComponent("nada")))
    }

    // MARK: - Pastas

    func testCountsSongsOfEachSubfolder() async throws {
        let tree: [String: [DriveItem]] = [
            "artista": [folder("cd1", "CD1"), item("a", "A.flac")],
            "cd1": [item("b", "B.flac"), folder("artista", "Atalho de volta")],
            "stems": [folder("crus", "Música"), item("s", "Música [stems].m4a")],
            "crus": [item("bumbo", "kick.flac")]
        ]
        let tops = [
            BreadcrumbFolder(id: "artista", name: "Artista"), BreadcrumbFolder(id: "stems", name: "Octo [Stems]"),
            BreadcrumbFolder(id: "vazia", name: "Vazia")
        ]
        let list: ([BreadcrumbFolder]) async throws -> [String: [DriveItem]] = { folders in
            Dictionary(uniqueKeysWithValues: folders.map { ($0.id, tree[$0.id] ?? []) })
        }
        let songs = try await DriveSongs.songs(under: tops, list: list)
        XCTAssertEqual(songs?.mapValues { $0.map(\.id) }, ["artista": ["a", "b"], "stems": ["s"], "vazia": []])

        let tooMany = try await DriveSongs.songs(under: tops, limit: 2, list: list)
        XCTAssertNil(tooMany)
    }

    /// Uma pasta fixada que foi apagada do Drive não pode derrubar as outras.
    func testDeletedPinnedFolderDoesNotHideTheOthers() async throws {
        let roots = [BreadcrumbFolder(id: "apagada", name: "Apagada"), BreadcrumbFolder(id: "ok", name: "Ok")]
        let track = item("a", "A.flac")
        let found = try await DriveSongs.collect(from: roots) { folder in
            if folder.id == "apagada" { throw NSError(domain: DriveSongs.errorDomain, code: 404) }
            return [track]
        }
        XCTAssertEqual(found.folders.map(\.id), ["ok"])
        XCTAssertEqual(found.missingFolders.map(\.id), ["apagada"])
    }

    // MARK: - Índice

    func testDamagedIndexComesBackFromBackup() throws {
        let url = dir.appendingPathComponent("library_index.json")
        var edited = item("a", "A.flac")
        edited.userEdits = TrackEdits(title: "Meu título")
        try JSONEncoder().encode([edited]).write(to: url)
        XCTAssertTrue(LibraryIndexStore.load(from: url).isHealthy)
        try LibraryIndexStore.saveBackup(of: [edited], for: url)

        try Data("lixo".utf8).write(to: url)
        let loaded = LibraryIndexStore.load(from: url)
        XCTAssertFalse(loaded.isHealthy)
        XCTAssertEqual(loaded.tracks, [edited])
        XCTAssertEqual(try Data(contentsOf: LibraryIndexStore.damagedURL(for: url)), Data("lixo".utf8))
    }

    func testOneBadTrackDoesNotLoseTheOthers() throws {
        let url = dir.appendingPathComponent("library_index.json")
        let good = item("a", "A.flac"), other = item("b", "B.flac")
        try LibraryIndexStore.saveBackup(of: [good, other], for: url)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode([good])) as! [Any]
        json.append(["id": "b"])
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        XCTAssertEqual(LibraryIndexStore.load(from: url).tracks, [good, other])
    }

    /// "Apagar tudo" deixa a lista vazia de propósito: a cópia não pode trazer nada de volta.
    func testEmptyLibraryStaysEmpty() throws {
        let url = dir.appendingPathComponent("library_index.json")
        try LibraryIndexStore.saveBackup(of: [item("a", "A.flac")], for: url)
        try Data("[]".utf8).write(to: url)
        XCTAssertTrue(LibraryIndexStore.load(from: url).tracks.isEmpty)
    }
}
