import Foundation

/// Playlists em planilha (CSV), para mexer no Numbers ou no Excel e trazer de volta. Uma linha por
/// música, na ordem em que tocam. As colunas têm os mesmos nomes de "Exportar informações": dá para
/// copiar linhas de lá.
enum PlaylistCSV {
    static let header = ["Playlist", "Título", "Artista", "Álbum", "Arquivo", "Caminho no app", "ID"]

    struct Exported: Sendable {
        let name: String
        let tracks: [DriveItem]
    }

    // MARK: - Exportar

    static func text(_ playlists: [Exported]) -> String {
        var rows = [header]
        for playlist in playlists {
            // Playlist vazia também vai: uma linha só com o nome.
            if playlist.tracks.isEmpty { rows.append([playlist.name, "", "", "", "", "", ""]) }
            rows += playlist.tracks.map { t in
                [
                    playlist.name, t.displayTitle, t.metaArtist ?? "",
                    t.displayAlbum == DriveItem.noAlbumTitle ? "" : t.displayAlbum,
                    t.name, t.localRelativePath ?? "", t.id
                ]
            }
        }
        // Ponto e vírgula: é o separador que o Excel em português espera.
        return rows.map { $0.map(LibraryExport.escape).joined(separator: ";") }.joined(separator: "\r\n") + "\r\n"
    }

    static func write(_ playlists: [Exported], named name: String, to directory: URL) throws -> URL {
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines))
            .joined(separator: "_").prefix(80)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(safe.isEmpty ? "Playlist" : String(safe)).csv")
        // Com BOM: sem ele o Excel lê os acentos errados.
        try Data(("\u{FEFF}" + text(playlists)).utf8).write(to: url, options: .atomic)
        return url
    }

    // MARK: - Importar

    enum ReadError: LocalizedError {
        case unreadable, noColumns, empty

        var errorDescription: String? {
            switch self {
            case .unreadable: return "Não consegui ler este arquivo. Salve a planilha como CSV e tente de novo."
            case .noColumns: return "A primeira linha precisa ter os nomes das colunas, com pelo menos Título, Arquivo ou ID. Exporte uma playlist para ver o modelo."
            case .empty: return "Esta planilha não tem nenhuma música."
            }
        }
    }

    struct Row: Equatable {
        /// Número da linha na planilha, para achar e corrigir.
        let line: Int
        var playlist = ""
        var title = ""
        var artist = ""
        var album = ""
        var file = ""
        var path = ""
        var trackID = ""

        var label: String {
            let name = [title, file, path, trackID].first { !$0.isEmpty } ?? ""
            return artist.isEmpty ? name : "\(name) · \(artist)"
        }

        var hasTrack: Bool { !(title.isEmpty && file.isEmpty && path.isEmpty && trackID.isEmpty) }
    }

    /// Uma linha que merece atenção na conferência.
    struct Issue: Identifiable, Hashable {
        let line: Int
        let label: String
        var id: Int { line }
    }

    struct Imported: Identifiable {
        let name: String
        var tracks: [DriveItem] = []
        /// Linhas sem música correspondente na Biblioteca.
        var missing: [Issue] = []
        /// Mais de uma música servia: entrou a primeira.
        var ambiguous: [Issue] = []
        /// O ID é de uma música e o título é de outra: entrou a do ID.
        var conflicting: [Issue] = []
        var id: String { name }

        /// Só com linhas não encontradas não há o que importar.
        var canImport: Bool { !tracks.isEmpty || missing.isEmpty }
    }

    /// `fallbackName`: nome do arquivo, para planilhas sem a coluna Playlist.
    static func read(_ data: Data, fallbackName: String, library: [DriveItem]) throws -> [Imported] {
        guard let text = decode(data) else { throw ReadError.unreadable }
        let rows = try Self.rows(in: text, fallbackName: fallbackName)
        guard !rows.isEmpty else { throw ReadError.empty }

        let matcher = Matcher(library)
        var order: [String] = []
        var byName: [String: Imported] = [:]
        for row in rows {
            let key = row.playlist.lowercased()
            if byName[key] == nil {
                order.append(key)
                byName[key] = Imported(name: row.playlist)
            }
            guard row.hasTrack else { continue }
            let issue = Issue(line: row.line, label: row.label)
            switch matcher.find(row) {
            case .none: byName[key]?.missing.append(issue)
            case .one(let track): byName[key]?.tracks.append(track)
            case .many(let track):
                byName[key]?.tracks.append(track)
                byName[key]?.ambiguous.append(issue)
            case .conflict(let track):
                byName[key]?.tracks.append(track)
                byName[key]?.conflicting.append(issue)
            }
        }
        return order.compactMap { key in
            guard var item = byName[key] else { return nil }
            var seen: Set<String> = []
            item.tracks = item.tracks.filter { seen.insert($0.id).inserted }
            return item
        }
    }

    static func rows(in text: String, fallbackName: String) throws -> [Row] {
        // O Excel às vezes põe "sep=;" antes do cabeçalho.
        let firstLine = text.prefix { !$0.isNewline }
        let separator: Unicode.Scalar = firstLine.lowercased().hasPrefix("sep=")
            ? firstLine.unicodeScalars.last ?? ";" : Self.separator(of: firstLine)
        let table = parse(text, separator: separator)

        // O cabeçalho é a primeira linha que tem o nome de alguma coluna de música.
        guard let headerIndex = table.firstIndex(where: { cells in
            let columns = cells.map(column)
            return columns.contains(\Row.title) || columns.contains(\Row.file) || columns.contains(\Row.path)
                || columns.contains(\Row.trackID)
        }) else { throw ReadError.noColumns }
        let columns = table[headerIndex].map(column)

        var current = Playlist.cleanName(fallbackName)
        var rows: [Row] = []
        for (index, cells) in table.enumerated().dropFirst(headerIndex + 1) {
            var row = Row(line: index + 1)
            for (column, cell) in zip(columns, cells) {
                if let column { row[keyPath: column] = cell.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            guard row.hasTrack || !row.playlist.isEmpty else { continue }
            // Nome em branco = a mesma playlist da linha de cima.
            if row.playlist.isEmpty { row.playlist = current } else { current = row.playlist }
            rows.append(row)
        }
        return rows
    }

    private static func column(_ name: String) -> WritableKeyPath<Row, String>? {
        switch LibraryGrouping.normalize(name).lowercased() {
        case "playlist", "lista": return \.playlist
        case "titulo", "musica", "nome", "title", "name": return \.title
        case "artista", "artist": return \.artist
        case "album": return \.album
        case "arquivo", "file": return \.file
        case "id": return \.trackID
        case "caminho no app", "caminho", "path": return \.path
        default: return nil
        }
    }

    /// Numbers e Excel trocam o separador conforme o idioma: vale o que mais aparece no cabeçalho.
    private static func separator(of line: Substring) -> Unicode.Scalar {
        let options: [Unicode.Scalar] = [";", ",", "\t"]
        let counts = options.map { option in line.unicodeScalars.filter { $0 == option }.count }
        guard let best = counts.max(), best > 0, let index = counts.firstIndex(of: best) else { return ";" }
        return options[index]
    }

    /// UTF-8, UTF-16 (texto Unicode do Excel) ou o padrão antigo do Windows.
    static func decode(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(3))
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        let body = bytes == [0xEF, 0xBB, 0xBF] ? data.dropFirst(3) : data
        return String(data: Data(body), encoding: .utf8) ?? String(data: Data(body), encoding: .windowsCP1252)
    }

    /// Por `unicodeScalars`: em Swift "\r\n" é um caractere só, e um acento solto depois de uma aspa
    /// se juntaria a ela.
    static func parse(_ text: String, separator: Unicode.Scalar) -> [[String]] {
        var table: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false
        let scalars = Array(text.unicodeScalars)
        var i = 0

        func endField() {
            row.append(String(field))
            field = String.UnicodeScalarView()
        }
        func endRow() {
            endField()
            table.append(row)
            row = []
        }

        while i < scalars.count {
            let c = scalars[i]
            if quoted {
                if c != "\"" {
                    field.append(c)
                } else if i + 1 < scalars.count, scalars[i + 1] == "\"" {
                    field.append(c)
                    i += 1
                } else {
                    quoted = false
                }
            } else if c == "\"", field.isEmpty {
                quoted = true
            } else if c == separator {
                endField()
            } else if c == "\r" || c == "\n" {
                if c == "\r", i + 1 < scalars.count, scalars[i + 1] == "\n" { i += 1 }
                endRow()
            } else {
                field.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return table
    }

    // MARK: - Achar a música

    enum Match {
        case none
        case one(DriveItem)
        case many(DriveItem)
        case conflict(DriveItem)
    }

    struct Matcher {
        private let byID: [String: DriveItem]
        private let byPath: [String: DriveItem]
        private let byFile: [String: [DriveItem]]
        private let byTitle: [String: [DriveItem]]

        init(_ library: [DriveItem]) {
            // A mesma música pode ter também o ID da cópia no Drive; o próprio vem antes.
            byID = Dictionary(
                library.map { ($0.id, $0) } + library.flatMap { t in (t.linkedDriveIDs ?? []).map { ($0, t) } },
                uniquingKeysWith: { a, _ in a }
            )
            byPath = Dictionary(
                library.compactMap { t in t.localRelativePath.map { (Self.key($0), t) } },
                uniquingKeysWith: { a, _ in a }
            )
            byFile = Dictionary(grouping: library) { Self.key($0.name) }
            byTitle = Dictionary(grouping: library) { Self.key($0.displayTitle) }
        }

        private static func key(_ text: String) -> String { LibraryGrouping.normalize(text) }

        /// O ID decide sozinho: o título ao lado pode ter sido abreviado ou reescrito. Só avisa quando
        /// esse título é o nome exato de outra música (trocou o nome e esqueceu o ID).
        ///
        /// Sem ID, o arquivo é o mais certeiro (distingue versões com o mesmo nome). Mas se o título foi trocado
        /// na planilha e o arquivo ficou o antigo, vale o título.
        func find(_ row: Row) -> Match {
            let title = Self.key(row.title)
            if let track = byID[row.trackID] {
                let isOther = Self.key(track.displayTitle) != title && byTitle[title] != nil
                return isOther ? .conflict(track) : .one(track)
            }
            let sameFile = byPath[Self.key(row.path)].map { [$0] } ?? byFile[Self.key(row.file)] ?? []
            let agreeing = title.isEmpty ? sameFile : sameFile.filter { Self.key($0.displayTitle) == title }
            if !agreeing.isEmpty { return pick(agreeing, row) }
            if let sameTitle = byTitle[title], !title.isEmpty {
                let artist = Self.key(row.artist)
                let byArtist = artist.isEmpty ? sameTitle : sameTitle.filter { Self.sameArtist($0, artist) }
                if !byArtist.isEmpty { return pick(byArtist, row) }
            }
            // Título que não existe na Biblioteca (ex.: editado no app depois de exportar): vale o arquivo.
            return pick(sameFile, row)
        }

        private static func sameArtist(_ track: DriveItem, _ artist: String) -> Bool {
            let own = track.displayArtist
            return key(own) == artist
                || key(LibraryGrouping.primaryArtist(own)) == key(LibraryGrouping.primaryArtist(artist))
        }

        /// Desempata pelo artista e pelo álbum.
        private func pick(_ tracks: [DriveItem], _ row: Row) -> Match {
            var left = tracks
            func narrow(_ value: String, _ matches: (DriveItem, String) -> Bool) {
                let key = Self.key(value)
                guard !key.isEmpty, left.count > 1 else { return }
                let fewer = left.filter { matches($0, key) }
                if !fewer.isEmpty { left = fewer }
            }
            narrow(row.artist, Self.sameArtist)
            narrow(row.album) { Self.key($0.displayAlbum) == $1 }
            guard let first = left.first else { return .none }
            return left.count == 1 ? .one(first) : .many(first)
        }
    }
}
