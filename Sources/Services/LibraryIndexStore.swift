import Foundation

/// Leitura do índice da biblioteca com rede de segurança. Antes, um índice ilegível abria o app
/// com a lista vazia e a varredura seguinte gravava por cima: as músicas ficavam no aparelho,
/// mas as edições feitas no app e o vínculo com o Drive se perdiam.
enum LibraryIndexStore {
    struct Loaded {
        var tracks: [DriveItem] = []
        /// O índice estava inteiro: pode virar a nova cópia de segurança.
        var isHealthy = false
    }

    static func backupURL(for index: URL) -> URL {
        index.deletingPathExtension().appendingPathExtension("backup.json")
    }

    /// Para onde vai um índice com defeito, em vez de ser sobrescrito.
    static func damagedURL(for index: URL) -> URL {
        index.deletingPathExtension().appendingPathExtension("damaged.json")
    }

    static func load(from index: URL) -> Loaded {
        let fm = FileManager.default
        if let read = decode(index) {
            guard read.dropped > 0 else { return Loaded(tracks: read.tracks, isHealthy: true) }
            keepAside(index)
            // Só algumas faixas ilegíveis: valem as boas, e as outras voltam da cópia.
            let known = Set(read.tracks.map(\.id))
            let recovered = decode(backupURL(for: index))?.tracks.filter { !known.contains($0.id) } ?? []
            return Loaded(tracks: read.tracks + recovered)
        }
        if fm.fileExists(atPath: index.path) { keepAside(index) }
        return Loaded(tracks: decode(backupURL(for: index))?.tracks ?? [])
    }

    /// Guarda o índice que acabou de abrir bem. Uma lista vazia não substitui a cópia anterior.
    static func saveBackup(of tracks: [DriveItem], for index: URL) throws {
        guard !tracks.isEmpty else { return }
        try JSONEncoder().encode(tracks).write(to: backupURL(for: index), options: .atomic)
    }

    private static func keepAside(_ index: URL) {
        let fm = FileManager.default
        let aside = damagedURL(for: index)
        try? fm.removeItem(at: aside)
        try? fm.copyItem(at: index, to: aside)
    }

    /// Uma faixa ilegível não derruba as outras. nil = não existe ou não é uma lista.
    private static func decode(_ url: URL) -> (tracks: [DriveItem], dropped: Int)? {
        struct Entry: Decodable {
            let track: DriveItem?
            init(from decoder: Decoder) throws { track = try? DriveItem(from: decoder) }
        }
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return nil }
        let tracks = entries.compactMap(\.track)
        return (tracks, entries.count - tracks.count)
    }
}
