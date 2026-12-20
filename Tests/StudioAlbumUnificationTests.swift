import Foundation
import XCTest
@testable import Drive71Player

final class StudioAlbumUnificationTests: XCTestCase {

    // MARK: - Helpers

    private func makeDriveItem(
        id: String,
        name: String,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        albumArtist: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        artworkFilename: String? = nil
    ) -> DriveItem {
        DriveItem(
            id: id,
            name: name,
            mimeType: "audio/flac",
            size: nil,
            folderName: nil,
            metaTitle: title,
            metaArtist: artist,
            metaAlbum: album,
            metaAlbumArtist: albumArtist,
            trackNumber: trackNumber,
            discNumber: discNumber,
            artworkFilename: artworkFilename
        )
    }

    // MARK: - LibraryGrouping.groupAlbums (Stems & Surround 7.1.4)

    func testSharedGroupingMatchesAcrossStemsAndSurround714() {
        struct Fixture {
            let id: String
            let title: String
            let artist: String
            let album: String
            let albumArtist: String?
            let trackNumber: Int?
            let discNumber: Int?
            let artwork: String?
        }

        let fixtures: [Fixture] = [
            // Mesmo álbum com faixa 1 sem capa e faixa 2 com capa (fallback deve pegar a primeira capa na ordem do disco).
            Fixture(id: "z-2", title: "Segunda", artist: "Caetano Veloso", album: "Transa", albumArtist: "Caetano Veloso", trackNumber: 2, discNumber: 1, artwork: "transa-2.jpg"),
            Fixture(id: "z-1", title: "Primeira", artist: "Caetano Veloso", album: "Transa", albumArtist: "caetano veloso", trackNumber: 1, discNumber: 1, artwork: nil),
            // Disco 2 deve vir depois do disco 1.
            Fixture(id: "z-3", title: "Disco Dois", artist: "Caetano Veloso", album: "Transa", albumArtist: "Caetano Veloso", trackNumber: 1, discNumber: 2, artwork: "transa-d2.jpg"),
            // Mesmo título de álbum com artistas diferentes: desempata por artista.
            Fixture(id: "a-b", title: "Faixa B", artist: "Zé Ramalho", album: "Acústico", albumArtist: "Zé Ramalho", trackNumber: 1, discNumber: 1, artwork: "ze.jpg"),
            Fixture(id: "a-a", title: "Faixa A", artist: "Alceu Valença", album: "Acústico", albumArtist: "Alceu Valença", trackNumber: 1, discNumber: 1, artwork: "alceu.jpg")
        ]

        let stemsTracks = fixtures.map { f in
            StemsTrack(item: makeDriveItem(
                id: f.id,
                name: "\(f.title) [stems].m4a",
                title: f.title,
                artist: f.artist,
                album: f.album,
                albumArtist: f.albumArtist,
                trackNumber: f.trackNumber,
                discNumber: f.discNumber,
                artworkFilename: f.artwork
            ))
        }

        let surroundPairs = fixtures.map { f in
            let base = makeDriveItem(
                id: "\(f.id)-base",
                name: "\(f.title) [7.1.4 base].flac",
                title: f.title,
                artist: f.artist,
                album: f.album,
                albumArtist: f.albumArtist,
                trackNumber: f.trackNumber,
                discNumber: f.discNumber,
                artworkFilename: f.artwork
            )
            let heights = makeDriveItem(
                id: "\(f.id)-heights",
                name: "\(f.title) [7.1.4 alturas].flac"
            )
            return Surround714Pair(key: f.title, base: base, heights: heights)
        }

        let stemsAlbums = StemsLibrary.albums(from: stemsTracks)
        let surroundAlbums = Surround714Library.albums(from: surroundPairs)

        // Mesma ordem de álbuns (título, depois artista).
        XCTAssertEqual(stemsAlbums.map(\.title), ["Acústico", "Acústico", "Transa"])
        XCTAssertEqual(stemsAlbums.map(\.artist), ["Alceu Valença", "Zé Ramalho", "caetano veloso"])
        XCTAssertEqual(surroundAlbums.map(\.title), stemsAlbums.map(\.title))
        XCTAssertEqual(surroundAlbums.map(\.artist), stemsAlbums.map(\.artist))
        XCTAssertEqual(surroundAlbums.map(\.id), stemsAlbums.map(\.id))

        // Mesmo fallback de capa (primeira capa não-nula na ordem ordenada das faixas).
        XCTAssertEqual(stemsAlbums.map(\.artworkFilename), ["alceu.jpg", "ze.jpg", "transa-2.jpg"])
        XCTAssertEqual(surroundAlbums.map(\.artworkFilename), stemsAlbums.map(\.artworkFilename))

        // Mesma ordem de faixas dentro de "Transa" (disco 1 faixa 1, disco 1 faixa 2, disco 2 faixa 1).
        XCTAssertEqual(stemsAlbums[2].tracks.map(\.title), ["Primeira", "Segunda", "Disco Dois"])
        XCTAssertEqual(surroundAlbums[2].pairs.map(\.title), ["Primeira", "Segunda", "Disco Dois"])
    }

    func testSharedGroupingHandlesEmptyInputAndMissingArtwork() {
        XCTAssertTrue(StemsLibrary.albums(from: []).isEmpty)
        XCTAssertTrue(Surround714Library.albums(from: []).isEmpty)

        let noArtItem = makeDriveItem(
            id: "1",
            name: "Sem Capa [stems].m4a",
            title: "Sem Capa",
            artist: "Artista",
            album: "EP",
            trackNumber: 1,
            artworkFilename: nil
        )
        let albums = StemsLibrary.albums(from: [StemsTrack(item: noArtItem)])
        XCTAssertEqual(albums.count, 1)
        XCTAssertNil(albums[0].artworkFilename)
    }

    // MARK: - AlbumFooterFormatter

    func testFooterFormatterClampsShortPositiveDurationsToOneMinute() {
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 1, totalDurationSeconds: 1),
            "1 música, 1 minuto"
        )
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 1, totalDurationSeconds: 15),
            "1 música, 1 minuto"
        )
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 2, totalDurationSeconds: 29),
            "2 músicas, 1 minuto"
        )
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 1, durations: [10, nil, 12]),
            "1 música, 1 minuto"
        )
    }

    func testFooterFormatterSingularAndPluralSongCounts() {
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 0, totalDurationSeconds: 0),
            "0 músicas"
        )
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 1, totalDurationSeconds: 0),
            "1 música"
        )
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 3, durations: [nil, nil, nil]),
            "3 músicas"
        )
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 1, totalDurationSeconds: 60),
            "1 música, 1 minuto"
        )
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 1, totalDurationSeconds: 90),
            "1 música, 2 minutos"
        )
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 16, totalDurationSeconds: 47 * 60),
            "16 músicas, 47 minutos"
        )
    }

    func testFooterFormatterHoursAndMinutesFormat() {
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 10, totalDurationSeconds: 60 * 60),
            "10 músicas, 1 h 0 min"
        )
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 12, totalDurationSeconds: 95 * 60),
            "12 músicas, 1 h 35 min"
        )
        // 59.5 minutos arredonda para 60 minutos -> "1 h 0 min".
        XCTAssertEqual(
            AlbumFooterFormatter.format(trackCount: 8, totalDurationSeconds: 59.5 * 60),
            "8 músicas, 1 h 0 min"
        )
    }
}
