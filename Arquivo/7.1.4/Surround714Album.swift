import Foundation

/// 7.1.4 pairs of one album (same album tag and album artist).
struct Surround714Album: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let artworkFilename: String?
    let pairs: [Surround714Pair]
}

extension Surround714Library {
    /// Groups the pairs into albums, like the main library (album tag + album artist).
    static func albums(from pairs: [Surround714Pair]) -> [Surround714Album] {
        LibraryGrouping.groupAlbums(
            from: pairs,
            albumTitle: \.albumTitle,
            albumArtist: \.albumArtist,
            driveItem: \.base
        ) { id, title, artist, artworkFilename, sorted in
            Surround714Album(id: id, title: title, artist: artist, artworkFilename: artworkFilename, pairs: sorted)
        }
    }
}
