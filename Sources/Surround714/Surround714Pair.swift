import Foundation

/// A 7.1.4 track exported by Cavernize as two FLACs, because FLAC holds at most 8 channels:
/// "<nome> [7.1.4 base].flac" (7.1 bed: L R C LFE Rls Rrs Ls Rs) and
/// "<nome> [7.1.4 alturas].flac" (heights: Ltf Rtf Ltb Rtb).
struct Surround714Pair: Identifiable, Hashable {
    /// Name before the tag, shared by both files.
    let key: String
    let base: DriveItem
    let heights: DriveItem

    var id: String { base.id + "|" + heights.id }

    var title: String { base.metaTitle ?? key }
    var artist: String { base.metaArtist ?? "" }
    var album: String { base.metaAlbum ?? "" }
    /// Album shown in the 7.1.4 area. Not `displayAlbum`: without an album tag that is the folder
    /// name, and Cavernize puts every pair in its own "Name [7.1.4]" folder (one album per track).
    var albumTitle: String {
        let tag = album.trimmingCharacters(in: .whitespacesAndNewlines)
        return tag.isEmpty ? DriveItem.noAlbumTitle : tag
    }
    /// Album artist used to group (tag, else the main artist without "feat.").
    var albumArtist: String {
        if let tag = base.metaAlbumArtist?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty { return tag }
        return LibraryGrouping.primaryArtist(base.displayArtist)
    }
    var duration: Double? { base.durationSeconds }
    var totalBytes: Int64 { (base.size ?? 0) + (heights.size ?? 0) }

    /// Channel names in file order (base then heights), as the Palco understands them.
    static let channelLabels = ["L", "R", "C", "LFE", "Rls", "Rrs", "Ls", "Rs", "Ltf", "Rtf", "Ltb", "Rtb"]

    /// Same pair, even if its files were re-read since (tags/artwork make `==` differ).
    func isSame(as other: Surround714Pair?) -> Bool {
        guard let other else { return false }
        return base.id == other.base.id && heights.id == other.heights.id
    }
}

/// 7.1.4 pairs of one album (same album tag and album artist).
struct Surround714Album: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let artworkFilename: String?
    let pairs: [Surround714Pair]
}

enum Surround714Library {
    static let baseTag = "[7.1.4 base]"
    static let heightsTag = "[7.1.4 alturas]"

    /// Is this file half of a 7.1.4 pair?
    static func isPairFile(_ item: DriveItem) -> Bool {
        role(of: item) != nil
    }

    private enum Role { case base, heights }

    private static func role(of item: DriveItem) -> (Role, String)? {
        let stem = (item.name as NSString).deletingPathExtension
        for (tag, role) in [(baseTag, Role.base), (heightsTag, Role.heights)] {
            if let range = stem.range(of: tag, options: [.caseInsensitive, .backwards]) {
                let key = stem[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                return (role, key)
            }
        }
        return nil
    }

    /// Folder of the file. The parent folder NAME alone mixed up "Drive/X" and "Importadas/X":
    /// two bases with the same key overwrote each other and one file vanished from every list.
    private static func directory(of item: DriveItem) -> String {
        if let rel = item.localRelativePath { return (rel as NSString).deletingLastPathComponent }
        return item.folderName ?? ""
    }

    /// Joins the downloaded files into pairs. Files missing their other half come back as orphans.
    static func pairs(from tracks: [DriveItem]) -> (pairs: [Surround714Pair], orphans: [DriveItem]) {
        var bases: [String: DriveItem] = [:]
        var heights: [String: DriveItem] = [:]
        // Same key twice in one folder (e.g. ".flac" and ".FLAC"): the extra one is listed as an
        // orphan instead of silently disappearing.
        var extras: [DriveItem] = []
        for track in tracks {
            guard let (role, key) = role(of: track) else { continue }
            let folderKey = directory(of: track) + "/" + key.lowercased()
            switch role {
            case .base:
                if bases[folderKey] != nil { extras.append(track) } else { bases[folderKey] = track }
            case .heights:
                if heights[folderKey] != nil { extras.append(track) } else { heights[folderKey] = track }
            }
        }

        var pairs: [Surround714Pair] = []
        var loneBases: [DriveItem] = []
        for (folderKey, base) in bases {
            if let h = heights.removeValue(forKey: folderKey) {
                let key = role(of: base)?.1 ?? base.name
                pairs.append(Surround714Pair(key: key, base: base, heights: h))
            } else {
                loneBases.append(base)
            }
        }

        // Halves in different folders (e.g. one from the Drive, the other sent by Wi-Fi):
        // pair them by name alone when that name has exactly one candidate on each side.
        func nameKey(_ item: DriveItem) -> String { (role(of: item)?.1 ?? item.name).lowercased() }
        let baseByName = Dictionary(grouping: loneBases, by: nameKey)
        let heightsByName = Dictionary(grouping: Array(heights.values), by: nameKey)
        var orphans: [DriveItem] = extras
        for (name, group) in baseByName {
            if group.count == 1, let match = heightsByName[name], match.count == 1 {
                pairs.append(Surround714Pair(key: role(of: group[0])?.1 ?? group[0].name, base: group[0], heights: match[0]))
            } else {
                orphans.append(contentsOf: group)
            }
        }
        for (name, group) in heightsByName {
            let paired = group.count == 1 && baseByName[name]?.count == 1
            if !paired { orphans.append(contentsOf: group) }
        }

        pairs.sort { a, b in
            if a.artist != b.artist { return a.artist.localizedStandardCompare(b.artist) == .orderedAscending }
            if a.album != b.album { return a.album.localizedStandardCompare(b.album) == .orderedAscending }
            let ta = a.base.trackNumber ?? Int.max, tb = b.base.trackNumber ?? Int.max
            if ta != tb { return ta < tb }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        orphans.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (pairs, orphans)
    }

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
