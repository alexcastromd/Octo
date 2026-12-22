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
        // O "base" toca como 7.1 comum; só o "alturas" fica fora da Biblioteca.
        XCTAssertEqual(result.pairs.map { Surround714Library.isHeightsFile($0.heights) }, [true, true])
        XCTAssertFalse(Surround714Library.isHeightsFile(result.orphans[0]))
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
        let found = try await DriveSongs.collect(from: roots) { tree[$0.id] ?? [] }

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
        let found = try await DriveSongs.collect(from: roots) { tree[$0.id] ?? [] }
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
