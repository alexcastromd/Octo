import Foundation

/// Uma pasta do Drive que tem música, já com as faixas dela.
struct DriveSongFolder: Identifiable, Codable, Hashable {
    let id: String
    /// "Artista / Álbum" quando a pasta está mais fundo: só "CD1" não diria de quem é.
    let title: String
    let tracks: [DriveItem]
}

enum DriveSongFilter: String, CaseIterable, Identifiable {
    case all = "Todas"
    case downloaded = "No iPhone"
    case missing = "Não baixadas"

    var id: String { rawValue }

    func includes(isDownloaded: Bool) -> Bool {
        switch self {
        case .all: return true
        case .downloaded: return isDownloaded
        case .missing: return !isDownloaded
        }
    }
}

/// Lista da tela "Músicas do Drive": tudo o que há nas pastas fixadas, subpastas incluídas.
/// Só nas fixadas porque o Drive inteiro traria áudios que não são música.
enum DriveSongs {
    private struct Visit {
        let folder: BreadcrumbFolder
        /// Nomes desde a pasta fixada até esta.
        let path: [String]
        let root: Int
    }

    /// `list` devolve o conteúdo de uma pasta. Uma falha interrompe tudo: uma lista
    /// incompleta faria parecer que não falta baixar nada.
    static func collect(
        from roots: [BreadcrumbFolder],
        list: @escaping @Sendable (BreadcrumbFolder) async throws -> [DriveItem]
    ) async throws -> [DriveSongFolder] {
        // Uma pasta fixada dentro de outra, ou um atalho em círculo, só é aberta uma vez.
        var seenFolders = Set<String>()
        var seenTracks = Set<String>()
        var found: [(visit: Visit, tracks: [DriveItem])] = []
        var level = roots.enumerated().compactMap { index, folder in
            seenFolders.insert(folder.id).inserted ? Visit(folder: folder, path: [folder.name], root: index) : nil
        }

        while !level.isEmpty {
            var next: [Visit] = []
            // Poucos pedidos por vez, para o Drive não recusar por excesso.
            for start in stride(from: 0, to: level.count, by: 6) {
                try Task.checkCancellation()
                let batch = Array(level[start..<min(start + 6, level.count)])
                let results = try await withThrowingTaskGroup(of: (Int, [DriveItem]).self) { group in
                    for (index, visit) in batch.enumerated() {
                        let folder = visit.folder
                        group.addTask { (index, try await list(folder)) }
                    }
                    var lists = Array(repeating: [DriveItem](), count: batch.count)
                    for try await (index, items) in group { lists[index] = items }
                    return lists
                }
                for (visit, items) in zip(batch, results) {
                    for item in items where item.isFolder && seenFolders.insert(item.id).inserted {
                        next.append(Visit(
                            folder: BreadcrumbFolder(id: item.id, name: item.name),
                            path: visit.path + [item.name],
                            root: visit.root
                        ))
                    }
                    // Dentro de uma pasta "[Stems]", só as músicas prontas para o Estúdio: os
                    // instrumentos soltos encheriam a lista com dezenas de linhas por música.
                    let isStemsFolder = visit.path.contains {
                        $0.range(of: StemsLibrary.tag, options: .caseInsensitive) != nil
                    }
                    let tracks = items.filter {
                        !$0.isFolder && (!isStemsFolder || StemsLibrary.isStemsFile($0))
                            && seenTracks.insert($0.id).inserted
                    }
                    if !tracks.isEmpty { found.append((visit, tracks)) }
                }
            }
            level = next
        }

        return found
            .sorted { a, b in
                if a.visit.root != b.visit.root { return a.visit.root < b.visit.root }
                let left = a.visit.path.joined(separator: " / "), right = b.visit.path.joined(separator: " / ")
                return left.localizedStandardCompare(right) == .orderedAscending
            }
            .map { visit, tracks in
                // Sem o nome da pasta fixada na frente, que se repetiria em todas.
                let names = visit.path.count > 1 ? Array(visit.path.dropFirst()) : visit.path
                return DriveSongFolder(id: visit.folder.id, title: names.suffix(2).joined(separator: " / "), tracks: tracks)
            }
    }
}

/// Última lista encontrada: a tela abre na hora e "No iPhone" funciona sem internet.
struct DriveSongsCache: Codable {
    let rootIDs: [String]
    let folders: [DriveSongFolder]

    private static let url = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("drive-songs.json")

    /// nil se as pastas fixadas mudaram desde então.
    static func load(for roots: [BreadcrumbFolder]) -> [DriveSongFolder]? {
        guard let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(Self.self, from: data),
              cache.rootIDs == roots.map(\.id) else { return nil }
        return cache.folders
    }

    /// Última lista guardada, mesmo que as pastas fixadas tenham mudado (para exportar).
    static func loadLast() -> [DriveSongFolder] {
        guard let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(Self.self, from: data) else { return [] }
        return cache.folders
    }

    static func save(_ folders: [DriveSongFolder], for roots: [BreadcrumbFolder]) {
        let cache = Self(rootIDs: roots.map(\.id), folders: folders)
        try? JSONEncoder().encode(cache).write(to: url, options: .atomic)
    }
}
