import Foundation

/// Ordenações da Biblioteca (o agrupamento em si fica em LibraryGrouping).
enum LibrarySorting {
    private static func less(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }

    /// Data mais recente em que alguma faixa do grupo entrou no app.
    static func latest(_ tracks: [DriveItem]) -> Date {
        tracks.compactMap(\.addedAt).max() ?? .distantPast
    }

    static func albums(_ list: [AlbumGroup], by sort: OfflineLibraryView.AlbumSort) -> [AlbumGroup] {
        switch sort {
        case .title:
            return list // já vêm por título
        case .artist:
            return list.sorted { a, b in
                if a.artist != b.artist { return less(a.artist, b.artist) }
                return less(a.title, b.title)
            }
        case .recent:
            return list.sorted { a, b in
                let da = latest(a.tracks), db = latest(b.tracks)
                if da != db { return da > db }
                return less(a.title, b.title)
            }
        }
    }

    static func artists(_ list: [ArtistGroup], by sort: OfflineLibraryView.ArtistSort) -> [ArtistGroup] {
        switch sort {
        case .name:
            return list
        case .tracks:
            return list.sorted { a, b in
                if a.tracks.count != b.tracks.count { return a.tracks.count > b.tracks.count }
                return less(a.name, b.name)
            }
        }
    }

    static func songs(_ list: [DriveItem], by sort: OfflineLibraryView.SongSort) -> [DriveItem] {
        switch sort {
        case .title:
            return list.sorted { less($0.displayTitle, $1.displayTitle) }
        case .artist:
            return list.sorted { a, b in
                if a.displayArtist != b.displayArtist { return less(a.displayArtist, b.displayArtist) }
                if a.displayAlbum != b.displayAlbum { return less(a.displayAlbum, b.displayAlbum) }
                return LibraryGrouping.trackOrder(a, b)
            }
        case .album:
            return list.sorted { a, b in
                if a.displayAlbum != b.displayAlbum { return less(a.displayAlbum, b.displayAlbum) }
                return LibraryGrouping.trackOrder(a, b)
            }
        case .recent:
            return list.sorted { a, b in
                let da = a.addedAt ?? .distantPast, db = b.addedAt ?? .distantPast
                if da != db { return da > db }
                return less(a.displayTitle, b.displayTitle)
            }
        case .duration:
            return list.sorted { a, b in
                let da = a.durationSeconds ?? 0, db = b.durationSeconds ?? 0
                if da != db { return da > db }
                return less(a.displayTitle, b.displayTitle)
            }
        }
    }
}
