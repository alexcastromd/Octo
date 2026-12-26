import Foundation

/// Uma música com duas ou mais versões na coleção: a do álbum, a ao vivo, o mix 7.1 v12, os stems…
struct SongVersionGroup: Identifiable {
    let id: String
    let title: String
    /// Vazio quando nenhuma das versões tem artista.
    let artist: String
    /// Primeiro as da Biblioteca, depois as do Estúdio.
    let tracks: [DriveItem]

    var count: Int { tracks.count }
    var library: [DriveItem] { tracks.filter { !StemsLibrary.isStemsFile($0) } }
    var studio: [DriveItem] { tracks.filter(StemsLibrary.isStemsFile) }
    var artwork: String? { tracks.compactMap(\.artworkFilename).first }
}

/// Acha as versões da mesma música em toda a coleção (Biblioteca e Estúdio, com ou sem álbum).
///
/// Mesma música = mesmo nome, tirando o que só descreve a versão ("(Ao Vivo)", "[AoVivo3D]",
/// "7.1 v12 Rear", "- Remastered 2011"), e mesmo artista. Um arquivo sem artista entra com o
/// artista que tiver uma música com esse nome. O que a detecção não acerta, a pessoa junta ou
/// separa à mão (`overrides`), e a escolha dela vale mais.
@MainActor
enum SongVersions {
    // MARK: - Nome da música e da versão

    private static let channelToken = #"^\d{1,2}\.\d(\.\d{1,2})?(ch)?$"#
    private static let versionToken = #"^v\d{1,3}[a-z]?$"#
    /// Soltas no meio do nome ("Música Binaural"). "Espacial" e "mono" só valem entre parênteses:
    /// "Nave Espacial" é nome de música.
    private static let mixWords: Set<String> = [
        "atmos", "dolby", "binaural", "stereo", "estereo", "surround", "upmix"
    ]
    /// Entre parênteses ou depois de " - ": descreve a versão, não a música.
    /// "(Parte 2)" e "(Reprise)" ficam de fora: são outras músicas.
    private static let descriptor = #"\b(live|ao ?vivo\w*|en vivo|acustic[oa]|acoustic|unplugged|demo|remix|mix|mixed|edit|version|versao|remaster\w*|instrumental|karaoke|playback|a ?cappella|extended|estendida|deluxe|bonus|sped up|slowed|stripped|sessions?|sessao|cover|explicit|voz e violao|orquestral|orchestral|mono|stereo|estereo|atmos|dolby|binaural|spatial|espacial|surround|upmix|quad|rear|stems|[38]d|v\d{1,3}[a-z]?|\d{1,2}\.\d(\.\d{1,2})?(ch)?)\b"#
    /// Sem parênteses, só no fim do nome: "Catedral Ao Vivo em São Paulo", "Catedral Acústico".
    private static let bareSuffix = #"\s(ao vivo(\s.*)?|acustic[oa]|acoustic|instrumental|karaoke|remix|demo)$"#
    private static let credit = #"^((feat|ft|featuring|with|participacao)\b|part\.\s*[^\d\s])"#
    /// Nomes que se repetem em discos diferentes sem ser a mesma música.
    private static let genericTitle = #"^(intro|introducao|introduction|outro|interlude|interludio|skit|abertura|encerramento|untitled|sem titulo|(faixa|track|audio|gravacao|recording)( \d+)?|0\d+)$"#

    struct Name {
        /// Nome da música, sem a versão e sem o número da faixa.
        let song: String
        /// "v12 Rear", "Ao Vivo"… Vazio quando o nome não diz.
        let label: String
        /// O nome começa por um número que pode ser o da faixa ou parte dele ("7 Rings"): aqui, com ele.
        let numbered: String?
    }

    /// Nomes já lidos: a biblioteca é refeita a cada mudança e são várias regras por música.
    private static var cache: [String: Name] = [:]

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func has(_ pattern: String, in s: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }

    private static func isMarker(_ word: String) -> Bool {
        let bare = fold(word.trimmingCharacters(in: CharacterSet(charactersIn: "()[],-")))
        return has(channelToken, in: bare) || has(versionToken, in: bare) || mixWords.contains(bare)
    }

    static func parse(_ raw: String) -> Name {
        if let known = cache[raw] { return known }
        let name = read(raw)
        cache[raw] = name
        return name
    }

    private static func read(_ raw: String) -> Name {
        // "Scars_7.1_v12_Rear" se lê como "Scars 7.1 v12 Rear".
        var s = raw.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var labels: [String] = []

        // "(1)" no fim é cópia do mesmo arquivo.
        if let r = s.range(of: #"\s*\(\d{1,2}\)$"#, options: .regularExpression), r.lowerBound > s.startIndex {
            s.removeSubrange(r)
        }

        // Número da faixa: "02 ", "02. ", "1-02 ", "12 - ".
        var number = ""
        if let r = s.range(of: #"^(0\d{1,2}|\d{1,2}-\d{1,3}|\d{1,3}(?=\s*[-.)]\s))\s*[-.)]?\s+"#, options: .regularExpression) {
            s.removeSubrange(r)
        } else if let r = s.range(of: #"^\d{1,3}\s+"#, options: .regularExpression) {
            number = String(s[r])
            s.removeSubrange(r)
        }

        // Parênteses e colchetes que descrevem a versão. O do começo faz parte do nome: "(I Can't Get No) …".
        var from = s.startIndex
        while let r = s.range(of: #"[(\[][^()\[\]]*[)\]]"#, options: .regularExpression, range: from..<s.endIndex) {
            let inside = s[r].dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
            let isTag = s[r].hasPrefix("[")
            let isCredit = has(credit, in: fold(inside))
            guard r.lowerBound > s.startIndex, isTag || isCredit || has(descriptor, in: fold(inside)) else {
                from = r.upperBound
                continue
            }
            if !isCredit { labels.append(inside) }
            let offset = s.distance(from: s.startIndex, to: r.lowerBound)
            s.replaceSubrange(r, with: " ")
            from = s.index(s.startIndex, offsetBy: offset)
        }

        // Do primeiro "7.1", "v11"… em diante é a versão.
        let words = s.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let cut = words.indices.first { $0 > 0 && isMarker(words[$0]) } ?? words.count
        s = words.prefix(cut).joined(separator: " ")
        let tail = words.dropFirst(cut).joined(separator: " ")

        // "Música - Remastered 2011", "Música - Ao Vivo".
        if let r = lastDash(in: s) {
            let end = String(s[r.upperBound...])
            if has(descriptor, in: fold(end)) {
                labels.insert(end, at: 0)
                s = String(s[..<r.lowerBound])
            }
        }
        // A busca é no texto sem acentos, que pode ter outro tamanho: corta pelo número de palavras.
        let folded = fold(s)
        if let r = folded.range(of: bareSuffix, options: .regularExpression) {
            let keep = folded[..<r.lowerBound].split(separator: " ").count
            let all = s.split(separator: " ")
            if keep > 0, keep < all.count {
                labels.insert(all.dropFirst(keep).joined(separator: " "), at: 0)
                s = all.prefix(keep).joined(separator: " ")
            }
        }
        s = LibraryGrouping.primaryArtist(s)
            .replacingOccurrences(of: #"[\s\-–—,(\[]+$"#, with: "", options: .regularExpression)
        if !tail.isEmpty { labels.append(tail) }

        let song = s.isEmpty ? raw : s
        return Name(song: song, label: tidy(labels), numbered: number.isEmpty ? nil : number + song)
    }

    /// `.backwards` não vale junto com expressão regular: anda até o último traço.
    private static func lastDash(in s: String) -> Range<String.Index>? {
        var last: Range<String.Index>?
        var from = s.startIndex
        while let r = s.range(of: #"\s[-–—]\s"#, options: .regularExpression, range: from..<s.endIndex) {
            last = r
            from = r.upperBound
        }
        return last
    }

    /// Tira o que a etiqueta de formato já diz ("7.1", "stems") e a pontuação que sobrou.
    private static func tidy(_ labels: [String]) -> String {
        var parts: [String] = []
        for label in labels {
            let words = label.split(separator: " ").map(String.init).filter {
                let bare = fold($0.trimmingCharacters(in: CharacterSet(charactersIn: "()[],-")))
                return !has(channelToken, in: bare) && bare != "stems"
            }
            let text = words.joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: "()[]-–—,").union(.whitespaces))
            if !text.isEmpty, !parts.contains(where: { fold($0) == fold(text) }) { parts.append(text) }
        }
        return parts.joined(separator: " · ")
    }

    private static func titleKey(_ title: String) -> String {
        let key = DuplicateFinder.titleKey(title)
        return key.isEmpty ? LibraryGrouping.normalize(title) : key
    }

    /// Nome da música de uma faixa, pronto para comparar.
    static func key(_ title: String) -> String { titleKey(parse(title).song) }

    // MARK: - Textos da lista

    private static func hasTitleTag(_ t: DriveItem) -> Bool {
        !(t.metaTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func hasAlbum(_ t: DriveItem) -> Bool { t.displayAlbum != DriveItem.noAlbumTitle }

    /// O que o título (ou, se ele não diz, o nome do arquivo) conta da versão: "Ao Vivo", "v12 Rear".
    static func versionName(_ t: DriveItem) -> String {
        let fromTitle = parse(t.displayTitle).label
        if !fromTitle.isEmpty { return fromTitle }
        return parse((t.name as NSString).deletingPathExtension).label
    }

    /// Linha principal: o nome da versão; sem ele, o álbum; sem álbum, o arquivo.
    static func label(for t: DriveItem) -> String {
        let name = versionName(t)
        if !name.isEmpty { return name }
        return hasAlbum(t) ? t.displayAlbum : t.name
    }

    /// Formato em uma palavra: "Estéreo", "7.1", "Atmos", "Stems".
    static func badge(for t: DriveItem) -> String {
        if StemsLibrary.isStemsFile(t) { return "Stems" }
        if let badge = t.channelBadge { return badge }
        guard let n = t.channelCount else { return t.formatBadge }
        return n == 1 ? "Mono" : "Estéreo"
    }

    /// Linha de baixo: álbum e duração. Duas linhas que ficariam iguais ganham o nome do arquivo.
    static func detail(for t: DriveItem, among tracks: [DriveItem]) -> String {
        var parts: [String] = []
        if hasAlbum(t) {
            if label(for: t) != t.displayAlbum { parts.append(t.displayAlbum) }
        } else {
            parts.append("Sem álbum")
        }
        if let d = t.durationSeconds, d > 0 {
            parts.append(DurationFormatter.rounded(d))
        }
        let look = { (x: DriveItem) in [label(for: x), x.displayAlbum, badge(for: x)] }
        if tracks.contains(where: { $0.id != t.id && look($0) == look(t) }) { parts.append(t.name) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Escolhas feitas à mão

    /// Faixa tirada à mão de uma música: fica sozinha.
    static func soloKey(for trackID: String) -> String { "solo:\(trackID)" }
    /// Música juntada à mão.
    static func newManualKey() -> String { "manual:\(UUID().uuidString)" }

    private static let autoPrefix = "auto:"

    /// Nome dado por uma versão antiga do app, quando o grupo era só o nome da música.
    static func isLegacyKey(_ key: String) -> Bool {
        !["solo:", "manual:", autoPrefix].contains { key.hasPrefix($0) }
    }

    // MARK: - Agrupar

    /// Faixa com o que é preciso para comparar.
    private struct Entry {
        let track: DriveItem
        /// Nome da música como escrito, sem número, artista nem versão.
        let song: String
        var title: String
        var artists: Set<String>
    }

    private struct Cluster {
        var id: String
        var title: String
        var artists: Set<String>
        var tracks: [DriveItem]
    }

    /// "Ariana Grande & Zedd" e "Ariana Grande" têm um artista em comum.
    private static func artistNames(_ artist: String) -> Set<String> {
        let split = LibraryGrouping.normalize(LibraryGrouping.primaryArtist(artist))
            .replacingOccurrences(of: #"\s(&|e|and|x|vs\.?)\s|[,;/]"#, with: "\u{1F}", options: .regularExpression)
        return Set(split.split(separator: "\u{1F}").map { titleKey(String($0)) }.filter { !$0.isEmpty })
    }

    private static func isUnknown(_ artist: String?) -> Bool {
        let key = LibraryGrouping.normalize(artist ?? "")
        return ["", "artista desconhecido", "unknown artist", "unknown"].contains(key)
    }

    private static func entries(_ tracks: [DriveItem]) -> [Entry] {
        let knownArtists = Set(tracks.filter { !isUnknown($0.metaArtist) }.flatMap { artistNames($0.displayArtist) })

        // "7 Rings": o número é da faixa ou do nome? Decide pelo que as outras músicas dizem.
        var tagged: Set<String> = []
        var full: [String: Int] = [:]
        var short: Set<String> = []
        for t in tracks {
            let name = parse(t.displayTitle)
            let key = titleKey(name.numbered ?? name.song)
            full[key, default: 0] += 1
            if hasTitleTag(t) { tagged.insert(key) }
            if name.numbered == nil { short.insert(titleKey(name.song)) }
        }

        return tracks.map { t in
            let name = parse(t.displayTitle)
            var song = name.song
            if let numbered = name.numbered {
                let key = titleKey(numbered)
                let keepsNumber = hasTitleTag(t)
                    ? !(full[key] == 1 && short.contains(titleKey(song)))
                    : tagged.contains(key)
                if keepsNumber { song = numbered }
            }
            var artists = isUnknown(t.metaArtist) ? [] : artistNames(t.displayArtist)
            // "Jão - Acidente": nome de arquivo com o artista na frente.
            if let dash = song.range(of: #"\s[-–—]\s"#, options: .regularExpression) {
                let head = artistNames(String(song[..<dash.lowerBound]))
                let isArtist = artists.isEmpty ? !head.isDisjoint(with: knownArtists) : !head.isDisjoint(with: artists)
                if isArtist {
                    if artists.isEmpty { artists = head }
                    song = String(song[dash.upperBound...])
                }
            }
            return Entry(track: t, song: song, title: titleKey(song), artists: artists)
        }
    }

    private static func isClose(_ a: DriveItem, _ b: DriveItem) -> Bool {
        guard let da = a.durationSeconds, let db = b.durationSeconds, da > 0, db > 0 else { return false }
        return abs(da - db) <= 3
    }

    /// Junta as faixas de mesmo nome pelo artista.
    private static func clusters(title: String, _ entries: [Entry]) -> [Cluster] {
        var found: [Cluster] = []
        for e in entries where !e.artists.isEmpty {
            var merged = Cluster(id: "", title: title, artists: e.artists, tracks: [e.track])
            found.removeAll { other in
                guard !other.artists.isDisjoint(with: e.artists) else { return false }
                merged.artists.formUnion(other.artists)
                merged.tracks = other.tracks + merged.tracks
                return true
            }
            found.append(merged)
        }
        // Sem artista: só há uma música com esse nome, é ela; com várias, a de mesma duração.
        var orphans = Cluster(id: "", title: title, artists: [], tracks: [])
        let known = found
        for e in entries where e.artists.isEmpty {
            if known.count == 1 {
                found[0].tracks.append(e.track)
            } else if let i = known.firstIndex(where: { $0.tracks.contains { isClose($0, e.track) } }) {
                found[i].tracks.append(e.track)
            } else {
                orphans.tracks.append(e.track)
            }
        }
        if !orphans.tracks.isEmpty { found.append(orphans) }

        // "Intro" de dois discos não é a mesma música: só junta se durar o mesmo.
        if has(genericTitle, in: title) {
            found = found.flatMap { cluster -> [Cluster] in
                var parts: [Cluster] = []
                for t in cluster.tracks {
                    if let i = parts.firstIndex(where: { isClose($0.tracks[0], t) }) {
                        parts[i].tracks.append(t)
                    } else {
                        parts.append(Cluster(id: "", title: title, artists: cluster.artists, tracks: [t]))
                    }
                }
                return parts
            }
        }
        return found.map { cluster in
            var c = cluster
            c.id = autoPrefix + title + "|" + (c.artists.sorted().first ?? "")
            if has(genericTitle, in: title) { c.id += "|\(Int((c.tracks[0].durationSeconds ?? 0).rounded()))|\(c.tracks[0].id)" }
            return c
        }
    }

    /// Cópias do mesmo arquivo não são versões: ficam para "Repetidas".
    private static func areOnlyCopies(_ tracks: [DriveItem]) -> Bool {
        guard let first = tracks.first else { return true }
        let look = { (t: DriveItem) in
            [DuplicateFinder.fileKey(t), t.displayAlbum, badge(for: t), t.formatBadge, versionName(t)]
        }
        let reference = look(first)
        return tracks.allSatisfy { look($0) == reference && isClose($0, first) }
    }

    /// - Parameters:
    ///   - tracks: músicas da Biblioteca e do Estúdio.
    ///   - overrides: id da faixa → música escolhida à mão.
    ///   - names: nome dado à mão a uma música.
    static func build(
        from tracks: [DriveItem],
        overrides: [String: String] = [:],
        names: [String: String] = [:]
    ) -> [SongVersionGroup] {
        let all = entries(tracks)
        let automatic = all.filter { overrides[$0.track.id] == nil }
        var result = Dictionary(grouping: automatic, by: \.title).flatMap { clusters(title: $0.key, $0.value) }
        var byHand: Set<String> = []
        let songs = Dictionary(all.map { ($0.track.id, $0.song) }, uniquingKeysWith: { a, _ in a })

        for e in all {
            guard let target = overrides[e.track.id], !target.hasPrefix("solo:") else { continue }
            let index: Int?
            if let exact = result.firstIndex(where: { $0.id == target }) {
                index = exact
            } else if target.hasPrefix("manual:") {
                index = nil
            } else {
                // A música mudou de nome por dentro (ganhou artista, ou vem do app antigo): acha pelo título.
                let parts = target.replacingOccurrences(of: autoPrefix, with: "").components(separatedBy: "|")
                let title = titleKey(parts[0])
                let artist = parts.count > 1 ? parts[1] : ""
                index = result.firstIndex {
                    $0.title == title && (artist.isEmpty || $0.artists.isEmpty || $0.artists.contains(artist))
                }
            }
            if let index {
                result[index].tracks.append(e.track)
                byHand.insert(result[index].id)
            } else {
                let isManual = target.hasPrefix("manual:")
                let title = isManual ? "" : titleKey(
                    target.replacingOccurrences(of: autoPrefix, with: "").components(separatedBy: "|")[0]
                )
                result.append(Cluster(id: target, title: title, artists: e.artists, tracks: [e.track]))
                byHand.insert(target)
            }
        }

        return result
            .filter { $0.tracks.count > 1 && (byHand.contains($0.id) || !areOnlyCopies($0.tracks)) }
            .map { cluster in
                // O nome vem de preferência de uma faixa de álbum, com o título bem escrito.
                let source = cluster.tracks.first { hasTitleTag($0) && hasAlbum($0) && !StemsLibrary.isStemsFile($0) }
                    ?? cluster.tracks.first { hasTitleTag($0) } ?? cluster.tracks[0]
                let song = songs[source.id] ?? source.displayTitle
                let artist = cluster.tracks.first { !isUnknown($0.metaArtist) }
                    .map { LibraryGrouping.primaryArtist($0.displayArtist) } ?? ""
                return SongVersionGroup(
                    id: cluster.id,
                    title: names[cluster.id] ?? names[LibraryGrouping.normalize(song)] ?? song,
                    artist: artist,
                    tracks: sorted(cluster.tracks)
                )
            }
            .sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    /// Biblioteca antes do Estúdio; a sem nome de versão (em geral, a original) primeiro.
    private static func sorted(_ tracks: [DriveItem]) -> [DriveItem] {
        tracks
            .map { (track: $0, stems: StemsLibrary.isStemsFile($0), name: versionName($0)) }
            .sorted { a, b in
                if a.stems != b.stems { return !a.stems }
                if a.name.isEmpty != b.name.isEmpty { return a.name.isEmpty }
                let order = a.name.localizedStandardCompare(b.name)
                if order != .orderedSame { return order == .orderedAscending }
                return a.track.name.localizedStandardCompare(b.track.name) == .orderedAscending
            }
            .map(\.track)
    }
}
