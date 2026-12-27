import XCTest
@testable import Octo

/// Agrupamento da biblioteca e do Estúdio, tags e cópia de arquivos.
final class LibraryTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func item(
        _ name: String, id: String? = nil, artist: String? = nil, album: String? = nil,
        number: Int? = nil, disc: Int? = nil, art: String? = nil, path: String? = nil
    ) -> DriveItem {
        var item = DriveItem(
            id: id ?? name, name: name, mimeType: "audio/flac", size: nil, folderName: nil,
            metaTitle: nil, metaArtist: artist, metaAlbum: album, metaAlbumArtist: artist,
            trackNumber: number, discNumber: disc, artworkFilename: art
        )
        item.localRelativePath = path
        return item
    }

    func testArtistsMergeCaseAccentsAndSpaces() {
        let tracks = [
            item("1.flac", artist: "José   Álvares", album: "Primeiro", number: 1),
            item("2.flac", artist: "jose alvares", album: "Segundo", number: 1),
            item("3.flac", artist: "Björk", album: "Homogenic", number: 1)
        ]
        let albumArtists = LibraryGrouping.albumArtists(for: tracks)
        let albums = LibraryGrouping.buildAlbums(from: tracks, albumArtists: albumArtists)
        let artists = LibraryGrouping.buildArtists(from: tracks, albums: albums, albumArtists: albumArtists)
        XCTAssertEqual(artists.count, 2)
        XCTAssertEqual(artists.first { $0.name != "Björk" }?.albums.map(\.title), ["Primeiro", "Segundo"])
    }

    func testAtmosSplitsOnlyMixedAlbumsAndRejoins() {
        var tracks = [
            item("1.flac", artist: "Jão", album: "Super", number: 1, art: "capa.jpg"),
            item("1.m4a", artist: "Jão", album: "Super", number: 1),
            item("2.m4a", artist: "Jão", album: "Só Atmos", number: 1),
            item("3.flac"), item("4.m4a")
        ]
        for i in tracks.indices { tracks[i].isAtmos = tracks[i].name.hasSuffix("m4a") }
        let artists = LibraryGrouping.albumArtists(for: tracks)

        let joined = LibraryGrouping.buildAlbums(from: tracks, albumArtists: artists)
        XCTAssertEqual(joined.count, 3)
        let whole = joined.first { $0.title == "Super" }
        XCTAssertEqual(whole?.mixesAtmos, true)

        let split = LibraryGrouping.buildAlbums(from: tracks, albumArtists: artists) { _ in true }
        // "Só Atmos" e "Sem Álbum" continuam inteiros.
        XCTAssertEqual(split.count, 4)
        let halves = split.filter { $0.title == "Super" }
        XCTAssertEqual(halves.map(\.part), [.others, .atmos])
        XCTAssertEqual(halves.map { $0.tracks.map(\.id) }, [["1.flac"], ["1.m4a"]])
        XCTAssertEqual(halves.map(\.baseID), [whole?.id, whole?.id])
        XCTAssertNotEqual(halves[0].id, halves[1].id)
        XCTAssertEqual(halves[1].artworkFilename, "capa.jpg")
    }

    func testCleanupKeepsPairsTogetherAndListsEverythingElse() {
        let tracks = [
            item("Mar [7.1.4 base].flac", artist: "Jão", path: "A/Mar [7.1.4 base].flac"),
            item("Mar [7.1.4 alturas].flac", artist: "Jão", path: "A/Mar [7.1.4 alturas].flac"),
            item("Sol [7.1.4 base].flac", path: "A/Sol [7.1.4 base].flac"),
            item("Lua [stems].m4a"), item("Rua.flac")
        ]
        let library = Surround714Library.pairs(from: tracks)
        XCTAssertEqual(library.pairs.count, 1)
        let entries = LibraryCleanup.entries(tracks: tracks, pairs: library.pairs)
        XCTAssertEqual(entries.count, 4)
        // Nenhum arquivo some da lista nem aparece duas vezes.
        XCTAssertEqual(entries.flatMap(\.files).map(\.id).sorted(), tracks.map(\.id).sorted())
        XCTAssertEqual(entries.first { $0.pair != nil }?.files.count, 2)
    }

    func testCleanupSearchAndSizeOrder() {
        var big = item("Pirata.flac", artist: "Jão", album: "Pirata")
        big.size = 90
        var small = item("faixa 2.flac", artist: "Jão", album: "Lobos", path: "iCloud/Downloads/faixa 2.flac")
        small.size = 10
        let entries = LibraryCleanup.entries(tracks: [small, big], pairs: [])
        XCTAssertEqual(LibraryCleanup.search(entries, query: "jao PIRATA").map(\.id), [big.id])
        XCTAssertEqual(LibraryCleanup.search(entries, query: "downloads").map(\.id), [small.id])
        XCTAssertEqual(LibraryCleanup.search(entries, query: "  ").count, 2)
        XCTAssertTrue(LibraryCleanup.search(entries, query: "nada").isEmpty)
        XCTAssertEqual(LibraryCleanup.sorted(entries, by: .size).map(\.id), [big.id, small.id])
    }

    func testDeleteCodeNeedsFourMatchingDigits() {
        XCTAssertEqual(DeleteCode.clean("1a2 34567"), "1234")
        XCTAssertTrue(DeleteCode.matches("0412", saved: "0412"))
        XCTAssertFalse(DeleteCode.matches("0413", saved: "0412"))
        // Sem código criado nada passa, nem o campo vazio.
        XCTAssertFalse(DeleteCode.matches("", saved: ""))
        XCTAssertFalse(DeleteCode.matches("12", saved: "12"))
    }

    func testExportListsOriginsAndEscapesFields() throws {
        var fromDrive = item("a.flac", id: "drive1", artist: "A; \"B\"", album: "Disco", path: "Drive/a.flac")
        fromDrive.userEdits = TrackEdits(title: "Novo", album: "Disco")
        var local = item("b [stems].m4a", id: "local-1", path: "Importadas/b [stems].m4a")
        local.isLocalImport = true
        local.linkedDriveIDs = ["drive3"]
        let export = LibraryExport(
            tracks: [fromDrive, local],
            driveFolders: [DriveSongFolder(id: "f", title: "Pasta", tracks: [item("a.flac", id: "drive1"), item("c.flac", id: "drive2"), item("b [stems].m4a", id: "drive3")])],
            hiddenIDs: ["local-1"], albumArtists: [:], versionNames: [:]
        )
        XCTAssertEqual(export.summary, .init(fromDrive: 1, imported: 1, onlyInDrive: 1))
        let lines = export.csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 4)
        XCTAssertTrue(lines[1].hasPrefix("No iPhone;Google Drive;Música;a;\"A; \"\"B\"\"\";Disco;"))
        XCTAssertTrue(lines[1].contains(";título, álbum;"))
        XCTAssertTrue(lines[2].hasPrefix("No iPhone;Importada;Stems;"))
        XCTAssertTrue(lines[2].hasSuffix(";drive3;local-1"))
        XCTAssertTrue(lines[3].hasPrefix("Só no Drive;Google Drive;Música;c;"))
        XCTAssertTrue(lines[3].hasSuffix(";drive2;drive2"))
        // Mesmo número de colunas em todas as linhas sem campo entre aspas.
        let columns = lines[0].components(separatedBy: ";").count
        XCTAssertEqual(lines[2].components(separatedBy: ";").count, columns)
        XCTAssertEqual(lines[3].components(separatedBy: ";").count, columns)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: export.writeJSON(to: dir))) as? [String: Any]
        let files = try XCTUnwrap(json?["Arquivos"] as? [[String: Any]])
        XCTAssertEqual(files.count, 3)
        XCTAssertEqual(files[0]["Artista"] as? String, "A; \"B\"")
        XCTAssertEqual(files[1]["Oculta"] as? Bool, true)
        XCTAssertNil(files[2]["Artista"])
        let data = try Data(contentsOf: export.write(to: dir))
        XCTAssertEqual(Array(data.prefix(3)), [0xEF, 0xBB, 0xBF])
    }

    func testStudioAlbumsFollowDiscOrderAndUseFirstCover() {
        let tracks = StemsLibrary.tracks(from: [
            item("D2 [stems].m4a", artist: "Caetano Veloso", album: "Transa", number: 1, disc: 2, art: "d2.jpg"),
            item("Segunda [stems].m4a", artist: "Caetano Veloso", album: "Transa", number: 2, disc: 1, art: "capa.jpg"),
            item("Primeira [stems].m4a", artist: "caetano veloso", album: "Transa", number: 1, disc: 1),
            item("Comum.flac", artist: "Caetano Veloso", album: "Transa")
        ])
        let albums = StemsLibrary.albums(from: tracks)
        XCTAssertEqual(albums.count, 1)
        XCTAssertEqual(albums.first?.tracks.map(\.title), ["Primeira", "Segunda", "D2"])
        XCTAssertEqual(albums.first?.artworkFilename, "capa.jpg")
    }

    func testSurroundPairsMatchByFolderAndReportOrphans() {
        let result = Surround714Library.pairs(from: [
            item("Faixa [7.1.4 base].flac", id: "a1", path: "A/Faixa [7.1.4 base].flac"),
            item("Faixa [7.1.4 alturas].flac", id: "a2", path: "A/Faixa [7.1.4 alturas].flac"),
            item("Faixa [7.1.4 base].flac", id: "b1", path: "B/Faixa [7.1.4 base].flac"),
            item("Faixa [7.1.4 alturas].flac", id: "b2", path: "B/Faixa [7.1.4 alturas].flac"),
            item("Só [7.1.4 base].flac", id: "solo", path: "A/Só [7.1.4 base].flac")
        ])
        XCTAssertEqual(Set(result.pairs.map { "\($0.base.id)+\($0.heights.id)" }), ["a1+a2", "b1+b2"])
        XCTAssertEqual(result.orphans.map(\.id), ["solo"])
    }

    // MARK: - FLAC

    private func flacBlock(_ type: UInt8, last: Bool = false, _ body: [UInt8]) -> [UInt8] {
        [(last ? 0x80 : 0) | type, UInt8(body.count >> 16 & 0xFF), UInt8(body.count >> 8 & 0xFF), UInt8(body.count & 0xFF)] + body
    }

    private func be32(_ v: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(v >> $0 & 0xFF) } }
    private func le32(_ v: Int) -> [UInt8] { be32(v).reversed() }

    private func picture(_ type: Int, _ data: [UInt8]) -> [UInt8] {
        let mime = Array("image/png".utf8)
        return flacBlock(6, be32(type) + be32(mime.count) + mime + be32(0) + [UInt8](repeating: 0, count: 16) + be32(data.count) + data)
    }

    func testFLACTagsAndFrontCoverEvenWhenBackCoverComesFirst() throws {
        let front: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 1, 2]
        let comments = ["TITLE=Faixa 1", "ARTIST=Artista", "ALBUM=Álbum", "TRACKNUMBER=1/10", "DISCNUMBER=2/2"].map { Array($0.utf8) }
        let vorbis = le32(0) + le32(comments.count) + comments.flatMap { le32($0.count) + $0 }
        let bytes = Array("fLaC".utf8) + picture(4, [9, 9, 9]) + picture(3, front) + flacBlock(4, last: true, vorbis)
        let url = dir.appendingPathComponent("faixa.flac")
        try Data(bytes).write(to: url)

        let tags = try XCTUnwrap(FLACTagReader.read(url: url))
        XCTAssertEqual(tags.title, "Faixa 1")
        XCTAssertEqual(tags.artist, "Artista")
        XCTAssertEqual(tags.album, "Álbum")
        XCTAssertEqual(tags.trackNumber, 1)
        XCTAssertEqual(tags.discNumber, 2)
        XCTAssertEqual(tags.picture, Data(front))
    }

    // MARK: - Músicas do Drive

    private func driveItem(_ id: String, _ name: String, folder: Bool = false) -> DriveItem {
        DriveItem(id: id, name: name, mimeType: folder ? "application/vnd.google-apps.folder" : "audio/flac", size: nil, folderName: nil)
    }

    func testDriveSongsWalksSubfoldersOnce() async throws {
        let tree: [String: [DriveItem]] = [
            "musicas": [driveItem("artista", "Artista", folder: true), driveItem("solta", "Solta.flac")],
            "artista": [driveItem("cd", "Álbum", folder: true)],
            // Atalho de volta para a raiz: não pode rodar para sempre.
            "cd": [driveItem("a", "A.flac"), driveItem("musicas", "Atalho", folder: true)],
            "stems": [driveItem("pronta", "01 Música [stems].m4a"), driveItem("crus", "01 Música", folder: true)],
            "crus": [driveItem("bumbo", "kick.flac"), driveItem("caixa", "snare.flac")]
        ]
        let roots = [
            BreadcrumbFolder(id: "musicas", name: "Músicas"),
            BreadcrumbFolder(id: "stems", name: "Octo [Stems]"),
            BreadcrumbFolder(id: "cd", name: "Álbum")
        ]
        let found = try await DriveSongs.collect(from: roots) { tree[$0.id] ?? [] }.folders

        XCTAssertEqual(found.flatMap(\.tracks).map(\.id).sorted(), ["a", "pronta", "solta"])
        XCTAssertEqual(found.map(\.title), ["Músicas", "Octo [Stems]", "Álbum"])
    }

    func testDriveSongsTitleAndFailure() async throws {
        let tree: [String: [DriveItem]] = [
            "musicas": [driveItem("artista", "Artista", folder: true)],
            "artista": [driveItem("cd", "Álbum", folder: true)],
            "cd": [driveItem("a", "A.flac")]
        ]
        let roots = [BreadcrumbFolder(id: "musicas", name: "Músicas")]
        let found = try await DriveSongs.collect(from: roots) { tree[$0.id] ?? [] }.folders
        XCTAssertEqual(found.map(\.title), ["Artista / Álbum"])

        // Uma subpasta que falha não pode virar uma lista incompleta sem aviso.
        struct Offline: Error {}
        do {
            _ = try await DriveSongs.collect(from: roots) { folder in
                if folder.id == "cd" { throw Offline() }
                return tree[folder.id] ?? []
            }
            XCTFail("devia falhar")
        } catch is Offline {}
    }

    func testDriveSongFilter() {
        XCTAssertEqual(DriveSongFilter.allCases.map { $0.includes(isDownloaded: true) }, [true, true, false])
        XCTAssertEqual(DriveSongFilter.allCases.map { $0.includes(isDownloaded: false) }, [true, false, true])
    }

    // MARK: - Importação

    /// Falhar no meio da cópia não pode apagar a música que já estava no aparelho.
    func testFailedCopyKeepsExistingFile() throws {
        struct Simulated: Error {}
        let source = dir.appendingPathComponent("nova.flac")
        let destDir = dir.appendingPathComponent("dest", isDirectory: true)
        let dest = destDir.appendingPathComponent("faixa.flac")
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        try Data("antiga".utf8).write(to: dest)
        try Data("nova".utf8).write(to: source)

        XCTAssertThrowsError(try LinkedFoldersManager.coordinatedCopy(from: source, to: dest) { _, _ in throw Simulated() })
        XCTAssertEqual(try Data(contentsOf: dest), Data("antiga".utf8))

        try LinkedFoldersManager.coordinatedCopy(from: source, to: dest)
        XCTAssertEqual(try Data(contentsOf: dest), Data("nova".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destDir.path), ["faixa.flac"], "sobrou .part")
    }
}
