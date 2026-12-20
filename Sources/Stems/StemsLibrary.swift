import Foundation

/// Música em stems gerada pelo `tools/octo-stems.py`: um .m4a com uma faixa de áudio por
/// instrumento e a marca "[stems]" no nome. Mora só no Estúdio: na Biblioteca ela apareceria
/// como música comum e, tocada pelo player normal, soaria só a primeira faixa (a voz).
struct StemsTrack: Identifiable, Hashable {
    let item: DriveItem

    var id: String { item.id }
    var title: String { item.metaTitle ?? StemsLibrary.nameWithoutTag(item.name) }
    var artist: String { item.metaArtist ?? "" }
    var album: String { item.metaAlbum ?? "" }
    /// Álbum mostrado no Estúdio (sem tag, "Sem Álbum": não o nome da pasta, como no 7.1.4).
    var albumTitle: String {
        let tag = album.trimmingCharacters(in: .whitespacesAndNewlines)
        return tag.isEmpty ? DriveItem.noAlbumTitle : tag
    }
    var albumArtist: String {
        if let tag = item.metaAlbumArtist?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty { return tag }
        return LibraryGrouping.primaryArtist(item.displayArtist)
    }
    var duration: Double? { item.durationSeconds }
    var bytes: Int64 { item.size ?? 0 }

    /// Mesma faixa mesmo depois de a biblioteca ser relida (tags/capa mudam o `==`).
    func isSame(as other: StemsTrack?) -> Bool {
        other?.item.id == item.id
    }
}

/// Faixas em stems de um álbum (mesmo álbum e artista do álbum).
struct StemsAlbum: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let artworkFilename: String?
    let tracks: [StemsTrack]
}

enum StemsLibrary {
    static let tag = "[stems]"

    static func isStemsFile(_ item: DriveItem) -> Bool {
        let stem = (item.name as NSString).deletingPathExtension
        return stem.range(of: tag, options: [.caseInsensitive, .backwards]) != nil
    }

    static func nameWithoutTag(_ name: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        guard let range = stem.range(of: tag, options: [.caseInsensitive, .backwards]) else { return stem }
        return stem[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
    }

    static func tracks(from items: [DriveItem]) -> [StemsTrack] {
        items.filter(isStemsFile).map(StemsTrack.init)
    }

    /// Agrupa como a Biblioteca (álbum + artista do álbum), na ordem do disco.
    static func albums(from tracks: [StemsTrack]) -> [StemsAlbum] {
        LibraryGrouping.groupAlbums(
            from: tracks,
            albumTitle: \.albumTitle,
            albumArtist: \.albumArtist,
            driveItem: \.item
        ) { id, title, artist, artworkFilename, sorted in
            StemsAlbum(id: id, title: title, artist: artist, artworkFilename: artworkFilename, tracks: sorted)
        }
    }
}
