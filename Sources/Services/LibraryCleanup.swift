import Foundation

/// "Buscar e apagar" (Organizar biblioteca): todos os arquivos do iPhone numa lista só, para marcar vários.
enum LibraryCleanup {
    enum Sort: String, CaseIterable, Identifiable {
        case title, artist, size, recent
        var id: String { rawValue }
        var label: String {
            switch self {
            case .title: return "Título"
            case .artist: return "Artista"
            case .size: return "Maiores primeiro"
            case .recent: return "Adicionadas recentemente"
            }
        }
    }

    /// Tudo o que ocupa espaço, inclusive o que a Biblioteca não mostra: ocultas, stems e metades de
    /// 7.1.4 sem par. Um par 7.1.4 é um item só, para não sobrar metade ao apagar.
    static func entries(tracks: [DriveItem], pairs: [Surround714Pair]) -> [DuplicateCopy] {
        let paired = Set(pairs.flatMap { [$0.base.id, $0.heights.id] })
        return tracks.filter { !paired.contains($0.id) }.map { DuplicateFinder.copy(of: $0) }
            + pairs.map { DuplicateFinder.copy(of: $0) }
    }

    /// Cada palavra pode estar num campo diferente ("jao pirata" acha "Pirata", de Jão), sem
    /// diferença de maiúsculas e acentos. Procura também no nome do arquivo, na pasta e no formato.
    static func search(_ entries: [DuplicateCopy], query: String) -> [DuplicateCopy] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return entries }
        return entries.filter { entry in
            let fields = [entry.title, entry.artist, entry.album, entry.location, entry.formatLabel]
                + entry.files.map(\.name)
            return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
        }
    }

    static func sorted(_ entries: [DuplicateCopy], by sort: Sort) -> [DuplicateCopy] {
        entries.sorted { a, b in
            switch sort {
            case .title:
                break
            case .artist:
                if a.artist != b.artist { return a.artist.localizedStandardCompare(b.artist) == .orderedAscending }
            case .size:
                if a.bytes != b.bytes { return a.bytes > b.bytes }
            case .recent:
                let da = a.main.addedAt ?? .distantPast, db = b.main.addedAt ?? .distantPast
                if da != db { return da > db }
            }
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
}

/// Código pedido antes de apagar várias músicas de uma vez. Evita apagar sem querer; não é senha
/// (dá para trocar sem saber o antigo), por isso fica nos ajustes comuns e não no Keychain.
enum DeleteCode {
    static let storageKey = "library.deleteCode"
    static let length = 4

    /// Só os números digitados, no máximo quatro.
    static func clean(_ text: String) -> String {
        String(text.filter { $0.isASCII && $0.isNumber }.prefix(length))
    }

    static func isComplete(_ code: String) -> Bool {
        code.count == length && clean(code) == code
    }

    static func matches(_ typed: String, saved: String) -> Bool {
        isComplete(saved) && typed == saved
    }
}
