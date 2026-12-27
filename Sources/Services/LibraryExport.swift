import Foundation

/// Planilha (CSV) ou JSON (para agentes de IA) com o que o app sabe da biblioteca, sem as músicas: uma linha por arquivo,
/// incluindo ocultas, stems e as duas metades dos pares 7.1.4, que a Biblioteca não mostra.
struct LibraryExport: Sendable {
    struct Summary: Equatable, Sendable {
        var fromDrive = 0
        var imported = 0
        var onlyInDrive = 0
    }

    let tracks: [DriveItem]
    /// Última lista de "Músicas do Drive" (pode incluir o que já foi baixado).
    let driveFolders: [DriveSongFolder]
    let hiddenIDs: Set<String>
    /// id da faixa → artista do álbum usado no agrupamento.
    let albumArtists: [String: String]
    /// id da faixa → nome da música em "Minhas versões".
    let versionNames: [String: String]

    private static let header = [
        "Onde está", "Origem", "Tipo", "Título", "Artista", "Álbum", "Artista do álbum", "Disco", "Faixa",
        "Duração", "Duração (s)", "Formato", "Canais", "Layout", "Atmos", "Tamanho (bytes)", "Arquivo",
        "Pasta", "Caminho no app", "Adicionada em", "Oculta", "Editada no app", "Minhas versões",
        "Tem capa", "ID do Drive", "ID"
    ]

    /// Pasta e faixa do que está no Drive e ainda não foi baixado, sem repetir.
    private var onlyInDrive: [(folder: String, track: DriveItem)] {
        // A que entrou por Wi-Fi/AirDrop e foi reconhecida no Drive também já está no iPhone.
        var seen = Set(tracks.flatMap { [$0.id] + ($0.linkedDriveIDs ?? []) })
        return driveFolders.flatMap { folder in
            folder.tracks.filter { seen.insert($0.id).inserted }.map { (folder.title, $0) }
        }
    }

    /// Veio do Drive: baixada pelo app, ou reencontrada na pasta de downloads do Drive
    /// (se o índice se perde, a varredura a registra como arquivo local).
    private static func isFromDrive(_ track: DriveItem) -> Bool {
        !track.isLocalImport || track.localRelativePath?.hasPrefix("Drive/") == true
    }

    /// O app sabe que existe no Drive: veio de lá, foi enviada ou foi reconhecida pelo conteúdo.
    static func isOnDrive(_ track: DriveItem) -> Bool {
        isFromDrive(track) || track.linkedDriveIDs?.isEmpty == false
    }

    var summary: Summary {
        let fromDrive = tracks.filter(Self.isFromDrive).count
        return Summary(fromDrive: fromDrive, imported: tracks.count - fromDrive, onlyInDrive: onlyInDrive.count)
    }

    /// Ponto e vírgula: é o separador que o Excel em português espera.
    var csv: String {
        ([Self.header] + rows).map { $0.map(Self.escape).joined(separator: ";") }.joined(separator: "\r\n") + "\r\n"
    }

    private var rows: [[String]] {
        let dates = Self.formatter("yyyy-MM-dd HH:mm")
        return tracks.map { row($0, folder: $0.folderName ?? "", isLocal: true, dates: dates) }
            + onlyInDrive.map { row($0.track, folder: $0.folder, isLocal: false, dates: dates) }
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    private static let numberFields: Set<String> = ["Disco", "Faixa", "Duração (s)", "Canais", "Tamanho (bytes)"]
    private static let yesNoFields: Set<String> = ["Atmos", "Oculta", "Tem capa"]

    /// Os mesmos campos da planilha, cada valor com o nome ao lado, e uma explicação no começo:
    /// quem lê (um agente de IA) não conhece o app. Campo vazio fica de fora, para gastar menos texto.
    func json(now: Date = Date()) throws -> Data {
        let files = rows.map { row -> [String: Any] in
            var fields: [String: Any] = [:]
            for (name, value) in zip(Self.header, row) where !value.isEmpty {
                if Self.numberFields.contains(name), let number = Int(value) {
                    fields[name] = number
                } else if Self.yesNoFields.contains(name) {
                    fields[name] = value == "Sim"
                } else {
                    fields[name] = value
                }
            }
            return fields
        }
        let counts = summary
        let root: [String: Any] = [
            "Sobre": "Biblioteca do Octo, player de música multicanal para iPhone. Cada item de \"Arquivos\" é um "
                + "arquivo de áudio; campo ausente = desconhecido ou vazio. \"Só no Drive\" ainda não foi baixado, e "
                + "por isso não tem tags; a lista vem da última atualização da tela Músicas do Drive. Um par "
                + "\"7.1.4 (base)\" + \"7.1.4 (alturas)\" é uma música só. \"Stems\" é a música separada em instrumentos.",
            "Exportado em": Self.formatter("yyyy-MM-dd HH:mm").string(from: now),
            "Resumo": [
                "Baixadas do Google Drive": counts.fromDrive,
                "Importadas no iPhone": counts.imported,
                "Só no Drive": counts.onlyInDrive
            ],
            "Arquivos": files
        ]
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    func writeJSON(to directory: URL, now: Date = Date()) throws -> URL {
        let url = Self.fileURL(in: directory, extension: "json", now: now)
        try json(now: now).write(to: url, options: .atomic)
        return url
    }

    private static func fileURL(in directory: URL, extension ext: String, now: Date) -> URL {
        directory.appendingPathComponent("Octo biblioteca \(formatter("yyyy-MM-dd").string(from: now)).\(ext)")
    }

    func write(to directory: URL, now: Date = Date()) throws -> URL {
        let url = Self.fileURL(in: directory, extension: "csv", now: now)
        // Com BOM: sem ele o Excel lê os acentos errados.
        try Data(("\u{FEFF}" + csv).utf8).write(to: url, options: .atomic)
        return url
    }

    private func row(_ t: DriveItem, folder: String, isLocal: Bool, dates: DateFormatter) -> [String] {
        let seconds = t.durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        // distantPast = data desconhecida.
        let added = t.addedAt.flatMap { $0 > Date(timeIntervalSince1970: 0) ? dates.string(from: $0) : nil }
        // O que ainda não foi baixado não teve as tags lidas: fica em branco, sem "Artista Desconhecido".
        return [
            isLocal ? "No iPhone" : "Só no Drive",
            !isLocal || Self.isFromDrive(t) ? "Google Drive" : "Importada",
            Self.kind(of: t),
            t.displayTitle,
            t.metaArtist ?? "",
            isLocal && t.displayAlbum != DriveItem.noAlbumTitle ? t.displayAlbum : (t.metaAlbum ?? ""),
            isLocal ? (t.metaArtist == nil && t.metaAlbumArtist == nil ? "" : albumArtists[t.id] ?? "") : "",
            t.discNumber.map(String.init) ?? "",
            t.trackNumber.map(String.init) ?? "",
            seconds.map(DurationFormatter.rounded) ?? "",
            seconds.map { String(Int($0.rounded())) } ?? "",
            t.formatBadge,
            t.channelCount.map(String.init) ?? "",
            t.channelCount.map(AudioStreamInfo.layoutName(channels:)) ?? "",
            t.isAtmos.map(Self.yesNo) ?? "",
            t.size.map(String.init) ?? "",
            t.name,
            folder,
            t.localRelativePath ?? "",
            added ?? "",
            isLocal ? Self.yesNo(hiddenIDs.contains(t.id)) : "",
            Self.editedFields(t.userEdits),
            versionNames[t.id] ?? "",
            isLocal ? Self.yesNo(t.artworkFilename != nil) : "",
            ((t.id.hasPrefix("local-") ? [] : [t.id]) + (t.linkedDriveIDs ?? [])).joined(separator: ", "),
            // O mesmo da planilha das playlists: identifica a música ao importar.
            t.id
        ]
    }

    private static func yesNo(_ value: Bool) -> String { value ? "Sim" : "Não" }

    private static func kind(of t: DriveItem) -> String {
        if StemsLibrary.isStemsFile(t) { return "Stems" }
        guard Surround714Library.isPairFile(t) else { return "Música" }
        return t.name.range(of: Surround714Library.heightsTag, options: .caseInsensitive) != nil
            ? "7.1.4 (alturas)" : "7.1.4 (base)"
    }

    private static func editedFields(_ edits: TrackEdits?) -> String {
        guard let e = edits else { return "" }
        let fields: [(String, Bool)] = [
            ("título", e.title != nil), ("artista", e.artist != nil), ("álbum", e.album != nil),
            ("artista do álbum", e.albumArtist != nil), ("faixa", e.trackNumber != nil),
            ("disco", e.discNumber != nil), ("capa", e.artworkFilename != nil)
        ]
        return fields.filter(\.1).map(\.0).joined(separator: ", ")
    }

    /// Usado também na planilha das playlists.
    static func escape(_ field: String) -> String {
        guard field.contains(where: { $0 == ";" || $0 == "\"" || $0.isNewline }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
