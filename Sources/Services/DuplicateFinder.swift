import Foundation

/// Uma cópia de uma música: um arquivo, ou os dois arquivos de um par 7.1.4.
struct DuplicateCopy: Identifiable, Hashable {
    let id: String
    let files: [DriveItem]
    let pair: Surround714Pair?
    let title: String
    let artist: String
    let album: String
    let duration: Double?
    let bytes: Int64
    /// "FLAC · 7.1", "M4A · Atmos", "7.1.4 (par FLAC)"…
    let formatLabel: String
    /// Pasta onde está (para saber qual é qual).
    let location: String

    var main: DriveItem { files[0] }
}

/// Mesma música mais de uma vez. A primeira cópia é a sugerida para ficar.
struct DuplicateGroup: Identifiable, Hashable {
    let id: String
    let copies: [DuplicateCopy]

    var keeper: DuplicateCopy { copies[0] }
    /// Todas as cópias têm o mesmo nome de arquivo (tirando "(1)", "cópia"…). Se não,
    /// podem ser mixagens diferentes com a mesma tag (v11 × v12): não entram no
    /// "apagar todas as cópias a mais", só dá para apagar uma a uma.
    var namesMatch: Bool
    var extras: [DuplicateCopy] { Array(copies.dropFirst()) }
    var extraBytes: Int64 { extras.reduce(0) { $0 + $1.bytes } }
}

/// Acha músicas repetidas na biblioteca.
///
/// Mesma música = mesmo título (sem maiúsculas/acentos e sem "(1)" de cópia do Finder),
/// mesmo artista principal (sem "feat."), mesmo tipo de canais (estéreo, 5.1, Atmos, 7.1.4…)
/// e duração parecida (até 2 s de diferença). Versões estéreo e multicanal da mesma música
/// NÃO contam como repetidas: são mixagens diferentes. Stems só são comparados com stems.
enum DuplicateFinder {
    static let durationTolerance: Double = 2

    static func find(tracks: [DriveItem], pairs: [Surround714Pair]) -> [DuplicateGroup] {
        var copies: [DuplicateCopy] = []
        for track in tracks where !Surround714Library.isPairFile(track) {
            copies.append(copy(of: track))
        }
        for pair in pairs {
            copies.append(copy(of: pair))
        }

        let buckets = Dictionary(grouping: copies, by: matchKey)
        var groups: [DuplicateGroup] = []
        for (_, bucket) in buckets where bucket.count > 1 {
            for cluster in clusterByDuration(bucket) where cluster.count > 1 {
                let ranked = cluster.sorted(by: isBetter)
                let stems = Set(ranked.map { fileKey($0.main) })
                groups.append(DuplicateGroup(
                    id: ranked.map(\.id).sorted().joined(separator: "+"),
                    copies: ranked,
                    namesMatch: stems.count == 1
                ))
            }
        }
        return groups.sorted { a, b in
            if a.keeper.artist != b.keeper.artist {
                return a.keeper.artist.localizedStandardCompare(b.keeper.artist) == .orderedAscending
            }
            return a.keeper.title.localizedStandardCompare(b.keeper.title) == .orderedAscending
        }
    }

    // MARK: - Copies

    static func copy(of track: DriveItem) -> DuplicateCopy {
        var format = track.formatBadge
        if let badge = track.channelBadge { format += " · " + badge }
        // "M4A" não dizia que é um arquivo de stems, e não uma cópia comum da música.
        if StemsLibrary.isStemsFile(track) { format = "Stems" }
        return DuplicateCopy(
            id: track.id,
            files: [track],
            pair: nil,
            title: cleanTitle(track),
            artist: track.displayArtist,
            album: track.displayAlbum,
            duration: track.durationSeconds,
            bytes: track.size ?? 0,
            formatLabel: format,
            location: location(of: track)
        )
    }

    static func copy(of pair: Surround714Pair) -> DuplicateCopy {
        DuplicateCopy(
            id: pair.id,
            files: [pair.base, pair.heights],
            pair: pair,
            title: pair.title,
            artist: pair.base.displayArtist,
            album: pair.albumTitle,
            duration: pair.duration,
            bytes: pair.totalBytes,
            formatLabel: "7.1.4 (par FLAC)",
            location: location(of: pair.base)
        )
    }

    static func location(of track: DriveItem) -> String {
        if let rel = track.localRelativePath {
            let dir = (rel as NSString).deletingLastPathComponent
            return dir.isEmpty ? "Arquivos do app" : dir
        }
        return track.folderName ?? "—"
    }

    /// Nome do arquivo sem extensão, sem marcas de cópia e sem diferença de maiúsculas/acentos.
    static func fileKey(_ track: DriveItem) -> String {
        var stem = (track.name as NSString).deletingPathExtension
        let patterns = [#"\s*\(\d{1,2}\)$"#, #"\s+(copy|cópia|copia)( \d+)?$"#, #"\s+-\s+(copy|cópia|copia)$"#]
        for p in patterns {
            if let r = stem.range(of: p, options: [.regularExpression, .caseInsensitive]) {
                stem.removeSubrange(r)
            }
        }
        return titleKey(stem)
    }

    /// Título sem marcas de cópia ("Música (1)", "Música cópia"), só quando o título vem do nome do arquivo.
    static func cleanTitle(_ track: DriveItem) -> String {
        let title = track.displayTitle
        let hasTag = !(track.metaTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !hasTag else { return title }
        if StemsLibrary.isStemsFile(track) { return StemsLibrary.nameWithoutTag(track.name) }
        let patterns = [#"\s*\(\d{1,2}\)$"#, #"\s+(copy|cópia|copia)( \d+)?$"#, #"\s+-\s+(copy|cópia|copia)$"#]
        var result = title
        for p in patterns {
            if let r = result.range(of: p, options: [.regularExpression, .caseInsensitive]) {
                result.removeSubrange(r)
            }
        }
        return result.isEmpty ? title : result
    }

    // MARK: - Matching

    private static func channelKind(_ copy: DuplicateCopy) -> String {
        if copy.pair != nil { return "714" }
        let track = copy.main
        if StemsLibrary.isStemsFile(track) { return "stems" }
        if track.isAtmos == true { return "atmos" }
        let n = track.channelCount ?? 2
        return n <= 2 ? "st" : "\(n)ch"
    }

    /// Só letras e números: "can't" = "can’t" = "cant", "Bye!" = "bye".
    static func titleKey(_ title: String) -> String {
        let folded = LibraryGrouping.normalize(title)
        let kept = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    private static func matchKey(_ copy: DuplicateCopy) -> String {
        titleKey(copy.title) + "|"
            + LibraryGrouping.normalize(LibraryGrouping.primaryArtist(copy.artist)) + "|"
            + channelKind(copy)
    }

    /// Separa versões com durações diferentes (ao vivo × estúdio, edit × completa).
    /// Cada cópia é comparada com a PRIMEIRA do grupo (antes, com a anterior: 200 s, 201,9 s
    /// e 203,8 s viravam um grupo só). Cópias sem duração conhecida ficam de fora: antes
    /// entravam no primeiro grupo e podiam ser apagadas como "a mais".
    private static func clusterByDuration(_ copies: [DuplicateCopy]) -> [[DuplicateCopy]] {
        let known = copies.filter { ($0.duration ?? 0) > 0 }.sorted { $0.duration! < $1.duration! }
        var clusters: [[DuplicateCopy]] = []
        for copy in known {
            if let first = clusters.last?.first?.duration, copy.duration! - first <= durationTolerance {
                clusters[clusters.count - 1].append(copy)
            } else {
                clusters.append([copy])
            }
        }
        return clusters
    }

    // MARK: - Which copy to keep

    /// Sem perda primeiro; depois a maior (mais bits/taxa), com capa e com tags.
    private static func formatRank(_ track: DriveItem) -> Int {
        switch track.fileExtension {
        case "flac", "wav", "aif", "aiff", "alac", "caf": return 3
        case "m4a", "mp4", "ec3", "eac3", "ac3": return 2
        default: return 1
        }
    }

    private static func isBetter(_ a: DuplicateCopy, _ b: DuplicateCopy) -> Bool {
        let ra = formatRank(a.main), rb = formatRank(b.main)
        if ra != rb { return ra > rb }
        if a.bytes != b.bytes { return a.bytes > b.bytes }
        let artA = a.main.artworkFilename != nil, artB = b.main.artworkFilename != nil
        if artA != artB { return artA }
        let tagA = a.main.metaTitle != nil, tagB = b.main.metaTitle != nil
        if tagA != tagB { return tagA }
        return a.id < b.id
    }
}
