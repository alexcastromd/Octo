import Foundation

/// Uma playlist: só guarda quais músicas e em que ordem. Os arquivos não são copiados nem alterados.
struct Playlist: Identifiable, Codable, Hashable {
    struct Entry: Identifiable, Codable, Hashable {
        /// Id da faixa na biblioteca.
        let id: String
        /// Caminho do arquivo ao adicionar. Se o índice da biblioteca se perder, o id de uma música
        /// do Drive muda, e é por aqui que a playlist a encontra de novo.
        var path: String?
    }

    let id: String
    var name: String
    var entries: [Entry]
    var createdAt: Date
    /// Última mudança nas músicas ou no nome: a folha "Adicionar à playlist" mostra as mais usadas antes.
    var updatedAt: Date
    /// Quando foi escolhida para o widget. nil = não foi.
    var widgetPinnedAt: Date?

    init(id: String = UUID().uuidString, name: String, entries: [Entry] = [], now: Date = Date()) {
        self.id = id
        self.name = Self.cleanName(name)
        self.entries = entries
        createdAt = now
        updatedAt = now
    }

    static let defaultName = "Nova playlist"

    static func cleanName(_ name: String) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? defaultName : clean
    }

    /// Duas playlists com o mesmo nome virariam uma só na planilha exportada.
    static func isSameName(_ a: String, _ b: String) -> Bool {
        cleanName(a).compare(cleanName(b), options: .caseInsensitive) == .orderedSame
    }

    /// "Treino" já existe → "Treino 2".
    static func uniqueName(_ name: String, among taken: [String]) -> String {
        let base = cleanName(name)
        var candidate = base
        var n = 2
        while taken.contains(where: { isSameName($0, candidate) }) {
            candidate = "\(base) \(n)"
            n += 1
        }
        return candidate
    }

    /// As que viram botão no widget: as escolhidas, na ordem da escolha, e as mexidas por último
    /// completam o que faltar. Playlist vazia não vira botão.
    static func forWidget(_ all: [Playlist], limit: Int) -> [Playlist] {
        let playable = all.filter { !$0.entries.isEmpty }
        let pinned = playable.filter { $0.widgetPinnedAt != nil }
            .sorted { ($0.widgetPinnedAt ?? .distantPast) < ($1.widgetPinnedAt ?? .distantPast) }
        let others = playable.filter { $0.widgetPinnedAt == nil }.sorted { $0.updatedAt > $1.updatedAt }
        return Array((pinned.suffix(limit) + others).prefix(limit))
    }

    // MARK: - Mudanças

    /// Põe no fim as que ainda não estão. Devolve quantas entraram.
    @discardableResult
    mutating func add(_ tracks: [DriveItem], now: Date = Date()) -> Int {
        var known = Set(entries.map(\.id))
        let new = tracks.filter { known.insert($0.id).inserted }
        guard !new.isEmpty else { return 0 }
        entries += new.map { Entry(id: $0.id, path: $0.localRelativePath) }
        updatedAt = now
        return new.count
    }

    mutating func remove(_ entryIDs: Set<String>, now: Date = Date()) {
        let kept = entries.filter { !entryIDs.contains($0.id) }
        guard kept.count != entries.count else { return }
        entries = kept
        updatedAt = now
    }

    /// Troca a lista inteira (importação). `kept` são as que a planilha não tinha como mostrar
    /// (apagadas ou ocultas): vão para o fim, em vez de se perderem.
    mutating func replace(with tracks: [DriveItem], keeping kept: [Entry], now: Date = Date()) {
        var known: Set<String> = []
        let new = tracks.map { Entry(id: $0.id, path: $0.localRelativePath) } + kept
        entries = new.filter { known.insert($0.id).inserted }
        updatedAt = now
    }

    /// Reordena a partir das linhas visíveis. As músicas que não aparecem (apagadas ou ocultas)
    /// ficam onde estavam, para voltarem ao mesmo lugar.
    mutating func move(visible: [String], fromOffsets source: IndexSet, toOffset destination: Int, now: Date = Date()) {
        let moving = source.filter { visible.indices.contains($0) }.map { visible[$0] }
        guard !moving.isEmpty else { return }
        var order = visible.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let target = destination - source.filter { $0 < destination }.count
        order.insert(contentsOf: moving, at: min(max(target, 0), order.count))
        reorder(visible: order, now: now)
    }

    /// Põe as linhas visíveis nesta ordem ("Ordenar por" e arrastar).
    mutating func reorder(visible order: [String], now: Date = Date()) {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Playlist mudou depois de a tela ser desenhada: não arrisca perder uma música.
        guard Set(order).count == order.count, order.allSatisfy({ byID[$0] != nil }) else { return }
        let shown = Set(order)
        var next = order.makeIterator()
        entries = entries.map { entry in
            guard shown.contains(entry.id), let id = next.next(), let moved = byID[id] else { return entry }
            return moved
        }
        updatedAt = now
    }
}

/// O que está marcado na tela de adicionar músicas.
struct PlaylistSelection {
    enum Mark {
        case none, some, all
    }

    /// Já estão na playlist: aparecem marcadas e não entram de novo.
    let known: Set<String>
    /// Na ordem em que foram marcadas: é a ordem em que entram.
    private(set) var chosen: [DriveItem] = []
    private var chosenIDs: Set<String> = []

    init(known: Set<String> = []) {
        self.known = known
    }

    func isKnown(_ track: DriveItem) -> Bool { known.contains(track.id) }
    func isMarked(_ track: DriveItem) -> Bool { isKnown(track) || chosenIDs.contains(track.id) }

    func mark(of tracks: [DriveItem]) -> Mark {
        let count = tracks.filter(isMarked).count
        if count == 0 { return .none }
        return count == tracks.count ? .all : .some
    }

    mutating func toggle(_ track: DriveItem) {
        toggle([track])
    }

    /// Álbum inteiro: marca o que falta ou, se já está tudo marcado, desmarca.
    mutating func toggle(_ tracks: [DriveItem]) {
        let free = tracks.filter { !isKnown($0) }
        let missing = free.filter { !chosenIDs.contains($0.id) }
        if missing.isEmpty {
            let removed = Set(free.map(\.id))
            chosen.removeAll { removed.contains($0.id) }
            chosenIDs.subtract(removed)
        } else {
            chosen += missing.filter { chosenIDs.insert($0.id).inserted }
        }
    }
}

/// Encontra na biblioteca as músicas das playlists. Montado uma vez a cada mudança da biblioteca.
struct PlaylistResolver {
    struct Row: Identifiable, Hashable {
        /// Id guardado na playlist (pode ser diferente do id atual da faixa).
        let id: String
        let track: DriveItem
    }

    private let byID: [String: DriveItem]
    private let byPath: [String: DriveItem]

    init(tracks: [DriveItem]) {
        byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        byPath = Dictionary(
            tracks.compactMap { t in t.localRelativePath.map { ($0, t) } },
            uniquingKeysWith: { a, _ in a }
        )
    }

    /// Só as que estão na biblioteca agora: as apagadas e as ocultas ficam guardadas, sem aparecer.
    func rows(of playlist: Playlist) -> [Row] {
        var seen: Set<String> = []
        return playlist.entries.compactMap { entry in
            guard let track = byID[entry.id] ?? entry.path.flatMap({ byPath[$0] }),
                  seen.insert(track.id).inserted else { return nil }
            return Row(id: entry.id, track: track)
        }
    }
}

/// Leitura e gravação das playlists. Elas só existem no app (não dá para refazê-las a partir dos
/// arquivos de música), então há cópia de segurança, e um arquivo com defeito nunca é sobrescrito.
enum PlaylistFile {
    static func backupURL(for url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("backup.json")
    }

    static func damagedURL(for url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("damaged.json")
    }

    static func load(from url: URL) -> [Playlist] {
        let fm = FileManager.default
        let read = decode(url)
        if let read, read.dropped == 0 {
            // Abriu inteiro: vira a cópia de segurança desta abertura.
            if !read.playlists.isEmpty {
                try? Data(contentsOf: url).write(to: backupURL(for: url), options: .atomic)
            }
            return read.playlists
        }
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: damagedURL(for: url))
            try? fm.copyItem(at: url, to: damagedURL(for: url))
        }
        let good = read?.playlists ?? []
        let known = Set(good.map(\.id))
        return good + (decode(backupURL(for: url))?.playlists ?? []).filter { !known.contains($0.id) }
    }

    static func save(_ playlists: [Playlist], to url: URL) throws {
        try JSONEncoder().encode(playlists).write(to: url, options: .atomic)
    }

    /// Uma playlist ilegível não derruba as outras. nil = não existe ou não é uma lista.
    private static func decode(_ url: URL) -> (playlists: [Playlist], dropped: Int)? {
        struct Lossy: Decodable {
            let playlist: Playlist?
            init(from decoder: Decoder) throws { playlist = try? Playlist(from: decoder) }
        }
        guard let data = try? Data(contentsOf: url),
              let all = try? JSONDecoder().decode([Lossy].self, from: data) else { return nil }
        let playlists = all.compactMap(\.playlist)
        return (playlists, all.count - playlists.count)
    }
}
