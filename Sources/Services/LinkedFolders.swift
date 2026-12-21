import Foundation
import Observation
import os

/// Pasta do iCloud Drive (ou de qualquer app do Arquivos) escolhida uma vez pelo usuário.
/// O acesso fica guardado num "bookmark" de segurança, então não é preciso procurar de novo.
struct LinkedFolder: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var bookmark: Data
}

/// Item dentro de uma pasta vinculada.
struct LinkedEntry: Identifiable, Hashable, Sendable {
    /// Caminho relativo à pasta vinculada (ex.: "Superturnê/02 Escorpião.flac").
    let relativePath: String
    let name: String
    let isFolder: Bool
    let size: Int64?
    /// Arquivo ainda só na nuvem (o iOS baixa ao importar).
    let isCloudOnly: Bool

    var id: String { relativePath }
}

@MainActor
@Observable
final class LinkedFoldersManager {
    private(set) var folders: [LinkedFolder] = []
    /// Importação em andamento: (feitos, total). nil = parado.
    private(set) var progress: (done: Int, total: Int)?
    var errorMessage: String?

    private let storeURL: URL
    private let documentsDir: URL

    init(storeURL: URL, documentsDir: URL) {
        self.storeURL = storeURL
        self.documentsDir = documentsDir
        if let data = try? Data(contentsOf: storeURL),
           let saved = try? JSONDecoder().decode([LinkedFolder].self, from: data) {
            folders = saved
        }
    }

    // MARK: - Vincular / desvincular

    /// URL vinda do seletor de pastas (.fileImporter com .folder).
    func link(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            let name = url.lastPathComponent
            let targetPath = Self.canonicalPath(for: url)
            if let idx = folders.firstIndex(where: { Self.resolvedPath(for: $0) == targetPath }) {
                folders[idx].name = name
                folders[idx].bookmark = bookmark
            } else {
                folders.append(LinkedFolder(id: UUID(), name: name, bookmark: bookmark))
            }
            save()
            errorMessage = nil
        } catch {
            errorMessage = "Não foi possível vincular a pasta: \(error.localizedDescription)"
        }
    }

    func unlink(_ folder: LinkedFolder) {
        folders.removeAll { $0.id == folder.id }
        save()
    }

    /// Abre o bookmark (e o renova se o iOS disser que ficou velho).
    func resolve(_ folder: LinkedFolder) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: folder.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            errorMessage = "Perdi o acesso à pasta \"\(folder.name)\". Vincule de novo."
            return nil
        }
        if stale {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil),
               let idx = folders.firstIndex(where: { $0.id == folder.id }) {
                folders[idx].bookmark = fresh
                save()
            }
        }
        return url
    }

    private func save() {
        // Perder esta gravação desvincula as pastas na próxima abertura: registra a falha.
        do {
            let data = try JSONEncoder().encode(folders)
            try data.write(to: storeURL, options: .atomic)
        } catch {
            Logger.storage.error("Falha ao gravar as pastas vinculadas: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Listar

    /// Conteúdo de uma subpasta ("" = a própria pasta vinculada). Pastas primeiro.
    func entries(of folder: LinkedFolder, subpath: String) async -> [LinkedEntry] {
        guard let root = resolve(folder) else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let scoped = root.startAccessingSecurityScopedResource()
            defer { if scoped { root.stopAccessingSecurityScopedResource() } }
            return Self.list(root: root, subpath: subpath)
        }.value
    }

    /// Todos os arquivos de áudio dentro de uma subpasta, incluindo subpastas (até 6 níveis).
    func allAudioFiles(of folder: LinkedFolder, subpath: String) async -> [LinkedEntry] {
        guard let root = resolve(folder) else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let scoped = root.startAccessingSecurityScopedResource()
            defer { if scoped { root.stopAccessingSecurityScopedResource() } }
            var result: [LinkedEntry] = []
            func walk(_ path: String, depth: Int) {
                for entry in Self.list(root: root, subpath: path) {
                    if entry.isFolder {
                        if depth < 6 { walk(entry.relativePath, depth: depth + 1) }
                    } else {
                        result.append(entry)
                    }
                }
            }
            walk(subpath, depth: 0)
            return result
        }.value
    }

    nonisolated private static func list(root: URL, subpath: String) -> [LinkedEntry] {
        let dir = subpath.isEmpty ? root : root.appendingPathComponent(subpath, isDirectory: true)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey]
        // Sem coordenação o iCloud pode não listar o que ainda não baixou.
        var urls: [URL] = []
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: dir, options: [.immediatelyAvailableMetadataOnly], error: &coordError) { readURL in
            urls = (try? FileManager.default.contentsOfDirectory(at: readURL, includingPropertiesForKeys: keys, options: [])) ?? []
        }

        var entries: [LinkedEntry] = []
        for url in urls {
            var name = url.lastPathComponent
            var cloudOnly = false
            // Formato antigo do iCloud: ".Nome.flac.icloud" no lugar do arquivo ainda não baixado.
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
                cloudOnly = true
            } else if name.hasPrefix(".") {
                continue
            }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDir = values?.isDirectory ?? false
            if !isDir && !DriveItem.supportedAudioExtensions.contains((name as NSString).pathExtension.lowercased()) {
                continue
            }
            if let status = values?.ubiquitousItemDownloadingStatus, status == .notDownloaded {
                cloudOnly = true
            }
            let rel = subpath.isEmpty ? name : "\(subpath)/\(name)"
            entries.append(LinkedEntry(
                relativePath: rel,
                name: name,
                isFolder: isDir,
                size: values?.fileSize.map(Int64.init),
                isCloudOnly: cloudOnly
            ))
        }
        return entries.sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - Importar

    /// Onde o arquivo fica no app: Documents/iCloud/<id>/<pasta vinculada>/<caminho>.
    /// Mantém o nome da pasta como diretório filho para que a varredura leia um parentFolder legível.
    func destination(for entry: LinkedEntry, in folder: LinkedFolder) -> URL {
        var url = documentsDir
            .appendingPathComponent("iCloud", isDirectory: true)
            .appendingPathComponent(folder.id.uuidString, isDirectory: true)
            .appendingPathComponent(Self.safe(folder.name), isDirectory: true)
        for part in entry.relativePath.split(separator: "/") {
            url.appendPathComponent(Self.safe(String(part)))
        }
        return url
    }

    /// Caminho legado anterior ao isolamento por UUID: Documents/iCloud/<pasta vinculada>/<caminho>.
    private func legacyDestination(for entry: LinkedEntry, in folder: LinkedFolder) -> URL {
        var url = documentsDir
            .appendingPathComponent("iCloud", isDirectory: true)
            .appendingPathComponent(Self.safe(folder.name), isDirectory: true)
        for part in entry.relativePath.split(separator: "/") {
            url.appendPathComponent(Self.safe(String(part)))
        }
        return url
    }

    func isImported(_ entry: LinkedEntry, in folder: LinkedFolder) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination(for: entry, in: folder).path) {
            return true
        }
        // Só consulta o caminho legado se nenhuma outra pasta vinculada tiver o mesmo nome,
        // evitando confundir importações de duas pastas homônimas.
        let safeName = Self.safe(folder.name)
        let hasSiblingWithSameName = folders.contains { $0.id != folder.id && Self.safe($0.name) == safeName }
        guard !hasSiblingWithSameName else { return false }
        return fm.fileExists(atPath: legacyDestination(for: entry, in: folder).path)
    }

    /// Limite de cópias simultâneas ao importar de uma pasta vinculada: acelera álbuns
    /// grandes sem saturar disco, memória ou a fila do iCloud.
    static let maxConcurrentImports = 4

    /// Copia os arquivos para o app (baixando do iCloud se preciso). Devolve quantos deram certo.
    @discardableResult
    func importFiles(
        _ files: [LinkedEntry],
        from folder: LinkedFolder,
        onlyNew: Bool = true,
        copyFile: @escaping @Sendable (URL, URL) throws -> Void = { try LinkedFoldersManager.coordinatedCopy(from: $0, to: $1) }
    ) async -> Int {
        guard progress == nil, let root = resolve(folder) else { return 0 }
        let todo = files.filter { !$0.isFolder && (!onlyNew || !isImported($0, in: folder)) }
        guard !todo.isEmpty else { return 0 }
        progress = (0, todo.count)
        errorMessage = nil
        defer { progress = nil }

        let jobs: [(index: Int, name: String, source: URL, dest: URL)] = todo.enumerated().map { idx, entry in
            (idx, entry.name, root.appendingPathComponent(entry.relativePath), destination(for: entry, in: folder))
        }

        var ok = 0
        var done = 0
        var failedByIndex: [(Int, String)] = []
        let maxConcurrent = Self.maxConcurrentImports

        await withTaskGroup(of: (index: Int, name: String, succeeded: Bool).self) { group in
            for (offset, job) in jobs.enumerated() {
                if offset >= maxConcurrent, let result = await group.next() {
                    if result.succeeded {
                        ok += 1
                    } else {
                        failedByIndex.append((result.index, result.name))
                    }
                    done += 1
                    progress = (done, todo.count)
                }
                group.addTask {
                    let succeeded: Bool = await Task.detached(priority: .userInitiated) { () -> Bool in
                        let scoped = root.startAccessingSecurityScopedResource()
                        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
                        do {
                            try copyFile(job.source, job.dest)
                            return true
                        } catch {
                            return false
                        }
                    }.value
                    return (job.index, job.name, succeeded)
                }
            }

            for await result in group {
                if result.succeeded {
                    ok += 1
                } else {
                    failedByIndex.append((result.index, result.name))
                }
                done += 1
                progress = (done, todo.count)
            }
        }

        let failed = failedByIndex.sorted { $0.0 < $1.0 }.map(\.1)
        if !failed.isEmpty {
            errorMessage = "Não foi possível importar: \(failed.prefix(3).joined(separator: ", "))\(failed.count > 3 ? " e mais \(failed.count - 3)" : "")."
        }
        return ok
    }

    /// Cópia coordenada: se o arquivo estiver só no iCloud, o iOS baixa antes de entregar.
    /// Grava num ".part" oculto e só no fim substitui o destino de forma atômica
    /// (a varredura não indexa pela metade e uma falha não apaga o arquivo anterior).
    nonisolated static func coordinatedCopy(
        from source: URL,
        to dest: URL,
        replaceItem: (URL, URL) throws -> Void = { destURL, tempURL in
            _ = try FileManager.default.replaceItemAt(destURL, withItemAt: tempURL)
        }
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordError) { readURL in
            let temp = dest.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).part")
            do {
                try fm.copyItem(at: readURL, to: temp)
                if fm.fileExists(atPath: dest.path) {
                    try replaceItem(dest, temp)
                } else {
                    try fm.moveItem(at: temp, to: dest)
                }
            } catch {
                if fm.fileExists(atPath: temp.path) {
                    try? fm.removeItem(at: temp)
                }
                copyError = error
            }
        }
        if let error = coordError ?? copyError { throw error }
    }

    nonisolated private static func canonicalPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    nonisolated private static func resolvedPath(for folder: LinkedFolder) -> String? {
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: folder.bookmark,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) else {
            return nil
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return canonicalPath(for: url)
    }

    nonisolated private static func safe(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        var cleaned = name.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? "SemNome" : cleaned
    }
}
