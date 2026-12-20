import Foundation

struct GoogleDriveService {
    let auth: GoogleAuthService

    /// Pseudo-pasta "Compartilhados comigo" (não é um ID real do Drive).
    static let sharedWithMeId = "shared-with-me"

    func listItems(inFolderId folderId: String, folderName: String? = nil, searchQuery: String? = nil) async throws -> [DriveItem] {
        let token = try await auth.validAccessToken()

        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        let query: String
        if let search = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            let escaped = search.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            query = "name contains '\(escaped)' and trashed = false"
        } else if folderId == GoogleDriveService.sharedWithMeId {
            query = "sharedWithMe = true and trashed = false"
        } else {
            query = "'\(folderId)' in parents and trashed = false"
        }

        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,parents,shortcutDetails(targetId,targetMimeType))"),
            URLQueryItem(name: "orderBy", value: "folder,name"),
            // 1000 é o máximo do Drive v3: pastas grandes vêm em bem menos pedidos.
            // O filtro de áudio continua aqui no app (filtrar no Drive perderia os atalhos).
            URLQueryItem(name: "pageSize", value: "1000"),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
            URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
        ]

        // Pagina até o fim (antes só vinha a primeira página).
        var allFiles: [DriveFileDTO] = []
        var pageToken: String?
        var pages = 0
        repeat {
            var comps = components
            var items = comps.queryItems ?? []
            if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            comps.queryItems = items

            var request = URLRequest(url: comps.url!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                // Antes aparecia o JSON cru do Google, em inglês.
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                throw NSError(domain: "GoogleDrive", code: code, userInfo: [
                    NSLocalizedDescriptionKey: "Não foi possível abrir a pasta: \(Self.httpMessage(code))."
                ])
            }
            let page = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
            allFiles.append(contentsOf: page.files)
            pageToken = page.nextPageToken
            pages += 1
        } while pageToken != nil && pages < 200

        // Busca: cada arquivo vem de uma pasta diferente. Antes todos recebiam o nome da pasta
        // aberta na hora da busca (álbum errado e downloads misturados na mesma pasta).
        let isSearch = !(searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let parentNames = isSearch ? await folderNames(for: Set(allFiles.compactMap { $0.parents?.first }), token: token) : [:]

        return allFiles
            .map { file in
                // Atalho do Drive: abre/toca o arquivo ou a pasta de destino.
                let id = file.shortcutDetails?.targetId ?? file.id
                let mime = file.shortcutDetails?.targetMimeType ?? file.mimeType
                let folder: String?
                if isSearch {
                    folder = file.parents?.first.flatMap { parentNames[$0] }
                } else if folderId == GoogleDriveService.sharedWithMeId {
                    folder = nil
                } else {
                    folder = folderName
                }
                return DriveItem(
                    id: id,
                    name: file.name,
                    mimeType: mime,
                    size: file.size.flatMap { Int64($0) },
                    folderName: folder
                )
            }
            .filter { $0.isFolder || $0.isSupportedAudio }
            // Um atalho e o arquivo original na mesma lista teriam o mesmo id.
            .reduce(into: (seen: Set<String>(), items: [DriveItem]())) { acc, item in
                if acc.seen.insert(item.id).inserted { acc.items.append(item) }
            }.items
            .sorted { lhs, rhs in
                if lhs.isFolder != rhs.isFolder {
                    return lhs.isFolder && !rhs.isFolder
                }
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
    let parents: [String]?
    let shortcutDetails: ShortcutDetails?

    struct ShortcutDetails: Decodable {
        let targetId: String?
        let targetMimeType: String?
    }
}
