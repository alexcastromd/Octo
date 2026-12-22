import Foundation

/// Agrupa a biblioteca em álbuns e artistas pelo ARTISTA DO ÁLBUM (como o Apple Music).
///
/// Antes o agrupamento usava o artista da faixa: "Ariana Grande & Zedd", "Lady Gaga &
/// Ariana Grande" ou "X feat. Y" viravam álbuns (e artistas) separados do mesmo disco.
enum LibraryGrouping {
    static let variousArtists = "Vários Artistas"

    /// Chave de comparação: sem diferença de maiúsculas/acentos/espaços extras.
    static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// Artista principal: tira participações ("feat.", "ft.", "featuring", "part.", "(with ...)").
    /// Não separa "A & B" nem "A, B" (há artistas com & e vírgula no nome).
    static func primaryArtist(_ artist: String) -> String {
        let lower = artist.lowercased()
        let markers = [" feat. ", " feat ", " ft. ", " ft ", " featuring ", " part. ", " participação ",
                       " (feat", " [feat", " (ft", " [ft", " (with ", " [with ", " (part.", " [part."]
        var cut = lower.endIndex
        for m in markers {
            if let r = lower.range(of: m), r.lowerBound < cut { cut = r.lowerBound }
        }
        guard cut != lower.endIndex else { return artist }
        let offset = lower.distance(from: lower.startIndex, to: cut)
        let head = String(artist.prefix(offset)).trimmingCharacters(in: CharacterSet(charactersIn: " -,·").union(.whitespaces))
        return head.isEmpty ? artist : head
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// Pasta da faixa (no iPhone ou no Drive): faixas do mesmo álbum normalmente estão juntas.
    private static func directory(of track: DriveItem) -> String {
        if let rel = track.localRelativePath {
            return (rel as NSString).deletingLastPathComponent
        }
        return track.folderName ?? ""
    }

    /// Nome mais frequente (pela chave normalizada), mantendo a primeira grafia vista.
    private static func mostCommon(_ names: [String]) -> (name: String, count: Int, distinct: Int)? {
        guard !names.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        var spelling: [String: String] = [:]
        var order: [String] = []
        for n in names {
            let k = normalize(n)
            if counts[k] == nil { order.append(k); spelling[k] = n }
            counts[k, default: 0] += 1
        }
        let best = order.max { (counts[$0] ?? 0) < (counts[$1] ?? 0) } ?? order[0]
        // max devolve o último em empate; prefere o primeiro visto
        let top = counts[best] ?? 0
        let first = order.first { counts[$0] == top } ?? best
        return (spelling[first] ?? first, top, order.count)
    }

    /// Artista do álbum de cada faixa (id → nome exibido).
    /// 1. A tag de artista do álbum, quando existe.
    /// 2. Senão, o que as outras faixas do MESMO álbum na MESMA pasta dizem (tag delas ou
    ///    o artista principal mais comum); muitos artistas sem maioria = "Vários Artistas".
    /// 3. Faixas sem álbum: artista principal da própria faixa.
    static func albumArtists(for tracks: [DriveItem]) -> [String: String] {
        let noAlbum = normalize(DriveItem.noAlbumTitle)
        let buckets = Dictionary(grouping: tracks) { normalize($0.displayAlbum) + "\u{1F}" + directory(of: $0) }

        var bucketArtist: [String: String] = [:]
        for (key, items) in buckets {
            if let tagged = mostCommon(items.compactMap { nonEmpty($0.metaAlbumArtist) }) {
                bucketArtist[key] = tagged.name
            } else if let common = mostCommon(items.map { primaryArtist($0.displayArtist) }) {
                let noMajority = common.count * 2 <= items.count && common.distinct > 2
                bucketArtist[key] = noMajority ? variousArtists : common.name
            }
        }

        var result: [String: String] = [:]
        for t in tracks {
            if let tag = nonEmpty(t.metaAlbumArtist) {
                result[t.id] = tag
            } else if normalize(t.displayAlbum) == noAlbum {
                result[t.id] = primaryArtist(t.displayArtist)
            } else {
                let key = normalize(t.displayAlbum) + "\u{1F}" + directory(of: t)
                result[t.id] = bucketArtist[key] ?? primaryArtist(t.displayArtist)
            }
        }
        return result
    }

    static func albumKey(album: String, artist: String) -> String {
        normalize(artist) + "::" + normalize(album)
    }

    /// Final do id da metade Atmos de um álbum separado.
    static let atmosSuffix = "::atmos"

    /// Há faixas Atmos e faixas de outro formato na mesma lista.
    static func mixesAtmos(_ tracks: [DriveItem]) -> Bool {
        tracks.contains { $0.isAtmos == true } && tracks.contains { $0.isAtmos != true }
    }

    /// Agrupa itens com metadados de álbum (como faixas em stems e pares 7.1.4) em álbuns
    /// ordenados por título e artista, na ordem do disco e com fallback de capa.
    static func groupAlbums<Item, Album>(
        from items: [Item],
        albumTitle: (Item) -> String,
        albumArtist: (Item) -> String,
        driveItem: (Item) -> DriveItem,
        makeAlbum: (_ id: String, _ title: String, _ artist: String, _ artworkFilename: String?, _ items: [Item]) -> Album
    ) -> [Album] {
        let grouped = Dictionary(grouping: items) {
            albumKey(album: albumTitle($0), artist: albumArtist($0))
        }
        return grouped.compactMap { key, bucket -> (title: String, artist: String, album: Album)? in
            let sorted = bucket.sorted { trackOrder(driveItem($0), driveItem($1)) }
            guard let first = sorted.first else { return nil }
            let title = albumTitle(first)
            let artist = albumArtist(first)
            let artwork = sorted.compactMap { driveItem($0).artworkFilename }.first
            return (title, artist, makeAlbum(key, title, artist, artwork, sorted))
        }
        .sorted { a, b in
            if a.title != b.title { return a.title.localizedStandardCompare(b.title) == .orderedAscending }
            return a.artist.localizedStandardCompare(b.artist) == .orderedAscending
        }
        .map(\.album)
    }

    /// Ordem dentro do álbum: disco, faixa, título.
    static func trackOrder(_ a: DriveItem, _ b: DriveItem) -> Bool {
        trackOrder(a, b, useDisc: true)
    }

    /// Ordena as faixas de um álbum. O disco só conta quando os números de faixa se repetem
    /// (álbum duplo de verdade): versões vindas de fontes diferentes às vezes trazem discos
    /// diferentes na tag e embaralhavam a ordem 1, 2, 3.
    static func sortAlbumTracks(_ items: [DriveItem]) -> [DriveItem] {
        let numbers = items.compactMap(\.trackNumber).filter { $0 > 0 }
        let repeats = Set(numbers).count < numbers.count
        return items.sorted { trackOrder($0, $1, useDisc: repeats) }
    }

    static func trackOrder(_ a: DriveItem, _ b: DriveItem, useDisc: Bool) -> Bool {
        // Disco 0 (ou ausente) conta como 1: tag "0/0" de alguns conversores jogava a faixa
        // para antes das outras (ex.: "2 Acidente" acima de "1 Escorpião").
        let da = max(a.discNumber ?? 1, 1), db = max(b.discNumber ?? 1, 1)
        if useDisc, da != db { return da < db }
        let ta = (a.trackNumber ?? 0) > 0 ? a.trackNumber! : Int.max
        let tb = (b.trackNumber ?? 0) > 0 ? b.trackNumber! : Int.max
        if ta != tb { return ta < tb }
        return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
    }

    /// `separatesAtmos` recebe a chave do álbum e diz se o Atmos dele vira um álbum à parte.
    /// Só vale para álbum que mistura formatos; "Sem Álbum" não é um álbum e nunca é separado.
    static func buildAlbums(
        from tracks: [DriveItem],
        albumArtists: [String: String],
        separatesAtmos: (String) -> Bool = { _ in false }
    ) -> [AlbumGroup] {
        let grouped = Dictionary(grouping: tracks) { t in
            albumKey(album: t.displayAlbum, artist: albumArtists[t.id] ?? t.displayArtist)
        }
        return grouped.flatMap { key, items -> [AlbumGroup] in
            guard let first = items.first else { return [] }
            func album(_ tracks: [DriveItem], id: String, part: AlbumGroup.Part?) -> AlbumGroup {
                let sorted = sortAlbumTracks(tracks)
                return AlbumGroup(
                    id: id,
                    title: first.displayAlbum,
                    artist: albumArtists[first.id] ?? first.displayArtist,
                    // Metade sem capa usa a do álbum inteiro.
                    artworkFilename: sorted.compactMap(\.artworkFilename).first
                        ?? sortAlbumTracks(items).compactMap(\.artworkFilename).first,
                    tracks: sorted,
                    part: part
                )
            }
            guard first.displayAlbum != DriveItem.noAlbumTitle, mixesAtmos(items), separatesAtmos(key) else {
                return [album(items, id: key, part: nil)]
            }
            return [
                album(items.filter { $0.isAtmos != true }, id: key, part: .others),
                album(items.filter { $0.isAtmos == true }, id: key + atmosSuffix, part: .atmos)
            ]
        }
        .sorted { a, b in
            let order = a.title.localizedStandardCompare(b.title)
            // As metades têm o mesmo título: sem desempate, trocariam de lugar a cada atualização.
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }

    static func buildArtists(from tracks: [DriveItem], albums: [AlbumGroup], albumArtists: [String: String]) -> [ArtistGroup] {
        let grouped = Dictionary(grouping: tracks) { normalize(albumArtists[$0.id] ?? $0.displayArtist) }
        // Pré-indexa os álbuns uma única vez para evitar O(A × B) chamadas a normalize(_:) no loop de artistas.
        let albumsByArtist = Dictionary(grouping: albums) { normalize($0.artist) }
        return grouped.compactMap { key, items in
            guard let first = items.first else { return nil }
            let name = albumArtists[first.id] ?? first.displayArtist
            let artistAlbums = albumsByArtist[key] ?? []
            let sortedTracks = items.sorted { a, b in
                if a.displayAlbum != b.displayAlbum {
                    return a.displayAlbum.localizedStandardCompare(b.displayAlbum) == .orderedAscending
                }
                return trackOrder(a, b)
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
}
