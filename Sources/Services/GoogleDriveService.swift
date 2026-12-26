import Foundation

struct GoogleDriveService {
    let auth: GoogleAuthService

    /// Pseudo-pasta "Compartilhados comigo" (não é um ID real do Drive).
    static let sharedWithMeId = "shared-with-me"

    func listItems(inFolderId folderId: String, folderName: String? = nil, searchQuery: String? = nil) async throws -> [DriveItem] {
        let token = try await auth.validAccessToken()

        let query: String
        if let search = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            let escaped = search.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            query = "name contains '\(escaped)' and trashed = false"
        } else if folderId == GoogleDriveService.sharedWithMeId {
            query = "sharedWithMe = true and trashed = false"
        } else {
            query = "'\(folderId)' in parents and trashed = false"
        }

        let allFiles = try await files(matching: query, token: token)

        // Busca: cada arquivo vem de uma pasta diferente. Antes todos recebiam o nome da pasta
        // aberta na hora da busca (álbum errado e downloads misturados na mesma pasta).
        let isSearch = !(searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let parentNames = isSearch ? await folderNames(for: Set(allFiles.compactMap { $0.parents?.first }), token: token) : [:]

        return Self.audioAndFolders(allFiles.map { file in
            let folder: String?
            if isSearch {
                folder = file.parents?.first.flatMap { parentNames[$0] }
            } else if folderId == GoogleDriveService.sharedWithMeId {
                folder = nil
            } else {
                folder = folderName
            }
            return file.item(folderName: folder)
        })
    }

    /// Conteúdo de várias pastas num pedido só (id da pasta → itens).
    func listItems(inFolders folders: [BreadcrumbFolder]) async throws -> [String: [DriveItem]] {
        guard !folders.isEmpty else { return [:] }
        let token = try await auth.validAccessToken()
        let parents = folders.map { "'\($0.id)' in parents" }.joined(separator: " or ")
        let found = try await files(matching: "(\(parents)) and trashed = false", token: token)
        var result: [String: [DriveItem]] = [:]
        for folder in folders {
            result[folder.id] = Self.audioAndFolders(
                found.filter { $0.parents?.contains(folder.id) == true }.map { $0.item(folderName: folder.name) }
            )
        }
        return result
    }

    /// Todos os áudios que são seus no Drive inteiro, para saber o que do iPhone ainda não tem cópia.
    /// Pede só os tipos em que um áudio pode estar guardado (há áudio que o Drive chama de "arquivo
    /// genérico" ou de vídeo): listar o Drive inteiro demorava demais.
    func myAudioFiles(onProgress: @escaping @MainActor (Int) -> Void) async throws -> [DriveItem] {
        let token = try await auth.validAccessToken()
        let query = "'me' in owners and (mimeType contains 'audio/' or mimeType = 'video/mp4'"
            + " or mimeType = 'application/octet-stream') and trashed = false"
        return try await files(matching: query, token: token, ordered: false, onProgress: onProgress)
            .map { $0.item(folderName: nil) }
            .filter(\.isSupportedAudio)
    }

    func details(of id: String) async throws -> DriveFileDetails {
        let token = try await auth.validAccessToken()
        return try await get(DriveFileDetails.self, id: id, fields: DriveFileDetails.fields, token: token)
    }

    /// Caminho da pasta: "Meu Drive / Músicas / Álbum". Para na primeira pasta sem acesso
    /// (comum em arquivos compartilhados por outra pessoa).
    func folderPath(from parentID: String) async -> String? {
        struct Folder: Decodable {
            let name: String
            let parents: [String]?
        }
        guard let token = try? await auth.validAccessToken() else { return nil }
        var names: [String] = []
        var next: String? = parentID
        while let id = next, names.count < 12,
              let folder = try? await get(Folder.self, id: id, fields: "name,parents", token: token) {
            names.insert(folder.name, at: 0)
            next = folder.parents?.first
        }
        return names.isEmpty ? nil : names.joined(separator: " / ")
    }

    private func get<T: Decodable>(_ type: T.Type, id: String, fields: String, token: String) async throws -> T {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(id)")!
        components.queryItems = [
            URLQueryItem(name: "fields", value: fields),
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try JSONDecoder().decode(type, from: try await fetch(request, failure: "Não foi possível ler as informações"))
    }

    /// Todos os arquivos de uma consulta, página por página.
    private func files(
        matching query: String, token: String, ordered: Bool = true, onProgress: (@MainActor (Int) -> Void)? = nil
    ) async throws -> [DriveFileDTO] {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,md5Checksum,createdTime,parents,shortcutDetails(targetId,targetMimeType))"),
            // 1000 é o máximo do Drive v3: pastas grandes vêm em bem menos pedidos.
            // O filtro de áudio continua aqui no app (filtrar no Drive perderia os atalhos).
            URLQueryItem(name: "pageSize", value: "1000"),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
            URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
        ]

        // Ordenar o Drive inteiro deixa cada página bem mais lenta.
        if ordered { components.queryItems?.append(URLQueryItem(name: "orderBy", value: "folder,name")) }

        var allFiles: [DriveFileDTO] = []
        var pageToken: String?
        var pages = 0
        repeat {
            var comps = components
            if let pageToken { comps.queryItems?.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            var request = URLRequest(url: comps.url!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let page = try JSONDecoder().decode(DriveFileListResponse.self, from: try await fetch(request))
            allFiles.append(contentsOf: page.files)
            await onProgress?(allFiles.count)
            pageToken = page.nextPageToken
            pages += 1
        } while pageToken != nil && pages < 200
        return allFiles
    }

    /// Limite de pedidos e falhas passageiras do Google: espera um pouco e tenta de novo.
    private func fetch(_ request: URLRequest, failure: String = "Não foi possível abrir a pasta") async throws -> Data {
        var attempt = 0
        while true {
            let data: Data, response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch let error as URLError where attempt < 2 && [.timedOut, .networkConnectionLost].contains(error.code) {
                // Queda rápida da rede no meio de muitos pedidos: tenta de novo em vez de perder tudo.
                attempt += 1
                try await Task.sleep(for: .seconds(attempt))
                continue
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            if (200..<300).contains(code) { return data }
            let isRateLimit = code == 429
                || (code == 403 && String(decoding: data, as: UTF8.self).contains("ateLimitExceeded"))
            guard attempt < 2, isRateLimit || (500...599).contains(code) else {
                // Antes aparecia o JSON cru do Google, em inglês.
                throw NSError(domain: DriveSongs.errorDomain, code: code, userInfo: [
                    NSLocalizedDescriptionKey: "\(failure): \(Self.httpMessage(code))."
                ])
            }
            attempt += 1
            try await Task.sleep(for: .seconds(attempt * attempt))
        }
    }

    /// Só pastas e áudio, sem repetidos, pastas primeiro.
    private static func audioAndFolders(_ items: [DriveItem]) -> [DriveItem] {
        // Um atalho e o arquivo original na mesma lista teriam o mesmo id.
        var seen = Set<String>()
        return items
            .filter { ($0.isFolder || $0.isSupportedAudio) && seen.insert($0.id).inserted }
            .sorted { lhs, rhs in
                if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    /// Nome de cada pasta (id → nome). Pastas sem acesso ficam de fora.
    private func folderNames(for ids: Set<String>, token: String) async -> [String: String] {
        await withTaskGroup(of: (String, String?).self) { group in
            for id in ids.prefix(100) {
                group.addTask {
                    var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(id)")!
                    comps.queryItems = [
                        URLQueryItem(name: "fields", value: "name"),
                        URLQueryItem(name: "supportsAllDrives", value: "true")
                    ]
                    var request = URLRequest(url: comps.url!)
                    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    struct NameDTO: Decodable { let name: String }
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200,
                          let dto = try? JSONDecoder().decode(NameDTO.self, from: data) else { return (id, nil) }
                    return (id, dto.name)
                }
            }
            var names: [String: String] = [:]
            for await (id, name) in group {
                if let name { names[id] = name }
            }
            return names
        }
    }

    /// `supportsAllDrives`: sem ele, arquivos de Drives compartilhados (que aparecem na lista)
    /// davam 404 ao tocar ou baixar.
    func mediaURL(for fileId: String) -> URL {
        URL(string: "https://www.googleapis.com/drive/v3/files/\(fileId)?alt=media&supportsAllDrives=true")!
    }

    /// Erro HTTP do Drive em português.
    static func httpMessage(_ code: Int) -> String {
        switch code {
        case 401: return "a sessão do Google expirou. Entre de novo em Ajustes"
        case 403: return "sem permissão para este arquivo, ou limite do Drive atingido (403)"
        case 404: return "o arquivo ou a pasta não existe mais no Drive (404)"
        case 429: return "o Drive pediu para esperar um pouco (muitos pedidos)"
        case 500...599: return "o Google Drive está com problema agora (\(code))"
        default: return "o Drive respondeu com erro \(code)"
        }
    }
}

private struct DriveFileListResponse: Decodable {
    let files: [DriveFileDTO]
    let nextPageToken: String?
}

private struct DriveFileDTO: Decodable {
    let id: String
    let name: String
    let mimeType: String
    let size: String?
    let md5Checksum: String?
    let createdTime: String?
    let parents: [String]?
    let shortcutDetails: ShortcutDetails?

    struct ShortcutDetails: Decodable {
        let targetId: String?
        let targetMimeType: String?
    }

    func item(folderName: String?) -> DriveItem {
        // Atalho do Drive: abre/toca o arquivo ou a pasta de destino.
        DriveItem(
            id: shortcutDetails?.targetId ?? id,
            name: name,
            mimeType: shortcutDetails?.targetMimeType ?? mimeType,
            size: size.flatMap { Int64($0) },
            folderName: folderName,
            contentMD5: md5Checksum,
            driveCreatedAt: DriveFileDetails.date(createdTime)
        )
    }
}
