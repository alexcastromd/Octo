import Foundation
import XCTest
@testable import Drive71Player

final class LibraryGroupingTests: XCTestCase {

    // MARK: - Helpers

    private func makeTrack(
        id: String,
        title: String,
        artist: String,
        album: String,
        albumArtist: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        artworkFilename: String? = nil
    ) -> DriveItem {
        DriveItem(
            id: id,
            name: "\(title).flac",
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

    /// Implementação anterior (O(A × B)) usada apenas como referência de paridade nos testes.
    private func legacyBuildArtists(
        from tracks: [DriveItem],
        albums: [AlbumGroup],
        albumArtists: [String: String]
    ) -> [ArtistGroup] {
        let grouped = Dictionary(grouping: tracks) { LibraryGrouping.normalize(albumArtists[$0.id] ?? $0.displayArtist) }
        return grouped.compactMap { key, items in
            guard let first = items.first else { return nil }
            let name = albumArtists[first.id] ?? first.displayArtist
            let artistAlbums = albums.filter { LibraryGrouping.normalize($0.artist) == key }
            let sortedTracks = items.sorted { a, b in
                if a.displayAlbum != b.displayAlbum {
                    return a.displayAlbum.localizedStandardCompare(b.displayAlbum) == .orderedAscending
                }
                return LibraryGrouping.trackOrder(a, b)
            }
            return ArtistGroup(
                name: name,
                albums: artistAlbums,
                tracks: sortedTracks,
                artworkFilename: sortedTracks.compactMap(\.artworkFilename).first
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func makeSyntheticLibrary(artistCount: Int, albumsPerArtist: Int) -> (
        tracks: [DriveItem],
        albums: [AlbumGroup],
        albumArtists: [String: String]
    ) {
        var tracks: [DriveItem] = []
        tracks.reserveCapacity(artistCount * albumsPerArtist)
        var albums: [AlbumGroup] = []
        albums.reserveCapacity(artistCount * albumsPerArtist)
        var albumArtists: [String: String] = [:]
        albumArtists.reserveCapacity(artistCount * albumsPerArtist)

        for a in 0..<artistCount {
            let artistName = "Artísta   Número \(a)"
            let albumArtistVariant = a.isMultiple(of: 2) ? artistName : "ARTISTA NUMERO \(a)"
            for b in 0..<albumsPerArtist {
                let albumTitle = "Álbum \(b) de \(a)"
                let track = makeTrack(
                    id: "t-\(a)-\(b)",
                    title: "Faixa \(b)",
                    artist: artistName,
                    album: albumTitle,
                    albumArtist: artistName,
                    trackNumber: b + 1,
                    artworkFilename: "art-\(a)-\(b).jpg"
                )
                tracks.append(track)
                albumArtists[track.id] = artistName
                albums.append(
                    AlbumGroup(
                        id: LibraryGrouping.albumKey(album: albumTitle, artist: albumArtistVariant),
                        title: albumTitle,
                        artist: albumArtistVariant,
                        artworkFilename: track.artworkFilename,
                        tracks: [track]
                    )
                )
            }
        }
        return (tracks, albums, albumArtists)
    }

    // MARK: - Paridade e casos de borda

    func testBuildArtistsExactParityWithLegacyFilter() {
        let tracks = [
            makeTrack(id: "1", title: "Faixa B", artist: "Caetano Veloso", album: "Transa", trackNumber: 2, artworkFilename: "transa.jpg"),
            makeTrack(id: "2", title: "Faixa A", artist: "CAETANO   VELOSO", album: "Transa", trackNumber: 1, artworkFilename: "transa.jpg"),
            makeTrack(id: "3", title: "Faixa C", artist: "Caetano Veloso", album: "Cinema Transcendental", trackNumber: 1, artworkFilename: "cinema.jpg"),
            makeTrack(id: "4", title: "Abertura", artist: "Björk", album: "Homogenic", trackNumber: 1, artworkFilename: "homogenic.jpg"),
            makeTrack(id: "5", title: "Sem Álbum Correspondente", artist: "Artista Solo", album: "Single", trackNumber: 1)
        ]
        let albumArtists = LibraryGrouping.albumArtists(for: tracks)
        // Omite propositalmente o álbum de "Artista Solo" para cobrir artista sem álbum correspondente.
        let albums = LibraryGrouping.buildAlbums(from: tracks, albumArtists: albumArtists)
            .filter { LibraryGrouping.normalize($0.artist) != LibraryGrouping.normalize("Artista Solo") }

        let actual = LibraryGrouping.buildArtists(from: tracks, albums: albums, albumArtists: albumArtists)
        let expected = legacyBuildArtists(from: tracks, albums: albums, albumArtists: albumArtists)

        XCTAssertEqual(actual, expected)
        XCTAssertEqual(actual.count, 3)
    }

    func testBuildArtistsCaseDiacriticAndWhitespaceFolding() {
        let track1 = makeTrack(id: "1", title: "Canção 1", artist: "José   Álvares", album: "Primeiro", trackNumber: 1, artworkFilename: "capa1.jpg")
        let track2 = makeTrack(id: "2", title: "Canção 2", artist: "jose alvares", album: "Segundo", trackNumber: 1, artworkFilename: "capa2.jpg")
        let tracks = [track1, track2]
        let albumArtists = ["1": "José   Álvares", "2": "JOSÉ ÁLVARES"]

        let album1 = AlbumGroup(id: "a1", title: "Primeiro", artist: "Jose Alvares", artworkFilename: "capa1.jpg", tracks: [track1])
        let album2 = AlbumGroup(id: "a2", title: "Segundo", artist: "  José   Álvares  ", artworkFilename: "capa2.jpg", tracks: [track2])
        let otherAlbum = AlbumGroup(id: "a3", title: "Outro", artist: "Maria", artworkFilename: nil, tracks: [])

        let artists = LibraryGrouping.buildArtists(from: tracks, albums: [album1, otherAlbum, album2], albumArtists: albumArtists)

        XCTAssertEqual(artists.count, 1)
        XCTAssertEqual(artists[0].albums, [album1, album2])
        XCTAssertEqual(artists[0].tracks.map(\.id), ["1", "2"])
    }

    func testBuildArtistsPreservesAlbumOrder() throws {
        let t1 = makeTrack(id: "1", title: "T1", artist: "Banda X", album: "Zebra", trackNumber: 1)
        let t2 = makeTrack(id: "2", title: "T2", artist: "Banda X", album: "Alpha", trackNumber: 1)
        let t3 = makeTrack(id: "3", title: "T3", artist: "Banda X", album: "Meio", trackNumber: 1)
        let other = makeTrack(id: "4", title: "T4", artist: "Outra Banda", album: "Intercalado", trackNumber: 1)

        let z = AlbumGroup(id: "z", title: "Zebra", artist: "Banda X", artworkFilename: nil, tracks: [t1])
        let o = AlbumGroup(id: "o", title: "Intercalado", artist: "Outra Banda", artworkFilename: nil, tracks: [other])
        let a = AlbumGroup(id: "a", title: "Alpha", artist: "banda   x", artworkFilename: nil, tracks: [t2])
        let m = AlbumGroup(id: "m", title: "Meio", artist: "BANDA X", artworkFilename: nil, tracks: [t3])

        let artists = LibraryGrouping.buildArtists(
            from: [t1, t2, t3, other],
            albums: [z, o, a, m],
            albumArtists: [:]
        )

        let bandaX = try XCTUnwrap(artists.first { $0.name == "Banda X" })
        XCTAssertEqual(bandaX.albums.map(\.title), ["Zebra", "Alpha", "Meio"])
    }

    func testBuildArtistsEmptyAlbumMatches() {
        let track = makeTrack(id: "1", title: "Avulsa", artist: "Artista Sem Disco", album: "Single", trackNumber: 1, artworkFilename: "avulsa.jpg")
        let unrelatedAlbum = AlbumGroup(id: "other", title: "Disco Alheio", artist: "Outro Artista", artworkFilename: nil, tracks: [])

        let withEmptyAlbums = LibraryGrouping.buildArtists(from: [track], albums: [], albumArtists: [:])
        XCTAssertEqual(withEmptyAlbums.count, 1)
        XCTAssertTrue(withEmptyAlbums[0].albums.isEmpty)
        XCTAssertEqual(withEmptyAlbums[0].tracks, [track])
        XCTAssertEqual(withEmptyAlbums[0].artworkFilename, "avulsa.jpg")

        let withUnrelatedAlbums = LibraryGrouping.buildArtists(from: [track], albums: [unrelatedAlbum], albumArtists: [:])
        XCTAssertEqual(withUnrelatedAlbums.count, 1)
        XCTAssertTrue(withUnrelatedAlbums[0].albums.isEmpty)
        XCTAssertEqual(withUnrelatedAlbums[0].tracks, [track])
    }

    // MARK: - Benchmark e regressão de complexidade O(A + B)

    private func medianDuration(samples: Int = 3, _ block: () -> Void) -> TimeInterval {
        var timings: [TimeInterval] = []
        timings.reserveCapacity(samples)
        for _ in 0..<samples {
            let start = ProcessInfo.processInfo.systemUptime
            block()
            timings.append(ProcessInfo.processInfo.systemUptime - start)
        }
        return timings.sorted()[samples / 2]
    }

    /// Compara 1 execução com 500 artistas / 1.000 álbuns contra 5 execuções com 100 artistas / 200 álbuns.
    /// Em O(A + B), o trabalho total é equivalente (~1x); em O(A × B), o caso grande faz 5x mais trabalho.
    func testBuildArtistsAvoidsQuadraticScaling() {
        let small = makeSyntheticLibrary(artistCount: 100, albumsPerArtist: 2)
        let large = makeSyntheticLibrary(artistCount: 500, albumsPerArtist: 2)

        // Aquecimento
        _ = LibraryGrouping.buildArtists(from: small.tracks, albums: small.albums, albumArtists: small.albumArtists)
        let largeResult = LibraryGrouping.buildArtists(from: large.tracks, albums: large.albums, albumArtists: large.albumArtists)

        XCTAssertEqual(largeResult.count, 500)
        XCTAssertEqual(largeResult.reduce(0) { $0 + $1.albums.count }, 1_000)

        let small5xTime = medianDuration {
            for _ in 0..<5 {
                _ = LibraryGrouping.buildArtists(from: small.tracks, albums: small.albums, albumArtists: small.albumArtists)
            }
        }
        let large1xTime = medianDuration {
            _ = LibraryGrouping.buildArtists(from: large.tracks, albums: large.albums, albumArtists: large.albumArtists)
        }

        // Margem folgada para evitar falsos positivos em CI, mas falha se voltar para O(A × B) (~5x).
        let allowedThreshold = max(small5xTime * 3.0, 0.05)
        XCTAssertLessThan(
            large1xTime,
            allowedThreshold,
            "buildArtists escalou pior que o esperado: 500×1000 levou \(large1xTime)s vs 5×(100×200) \(small5xTime)s"
        )
    }

    func testBuildArtistsPerformance500Artists1000Albums() {
        let library = makeSyntheticLibrary(artistCount: 500, albumsPerArtist: 2)
        measure {
            let result = LibraryGrouping.buildArtists(
                from: library.tracks,
                albums: library.albums,
                albumArtists: library.albumArtists
            )
            XCTAssertEqual(result.count, 500)
        }
    }
}
