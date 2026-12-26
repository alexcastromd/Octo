import CryptoKit
import Foundation

/// Pedidos do envio ao Google Drive. Só cria coisas novas, dentro da pasta "Octo".
actor DriveUploadClient: DriveUploadAPI {
    private static let filesURL = "https://www.googleapis.com/drive/v3/files"
    private static let folderMIME = "application/vnd.google-apps.folder"

    private let auth: GoogleAuthService
    /// Pastas já achadas ou criadas: uma recém-criada demora a aparecer na busca do Google,
    /// e a música seguinte criaria outra igual.
    private var folders: [String: String] = [:]

    init(auth: GoogleAuthService) { self.auth = auth }

    // MARK: - DriveUploadAPI

    func find(name: String, md5: String) async throws -> [DriveRemoteFile] {
        let query = "(name = '\(Self.escaped(name))' or appProperties has { key='octoMD5' and value='\(md5)' })"
            + " and 'me' in owners and trashed = false"
        return try await list(query).map(\.remote)
    }

    func file(id: String) async throws -> DriveRemoteFile? {
        do {
            let file: FileDTO = try await json(makeRequest("\(Self.filesURL)/\(id)", [
                "fields": "id,md5Checksum,ownedByMe,trashed,createdTime", "supportsAllDrives": "true"
            ]))
            return file.trashed == true ? nil : file.remote
        } catch DriveUploadError.http(404) {
            return nil
        }
    }

    func freeSpace() async throws -> Int64? {
        struct About: Decodable {
            struct Quota: Decodable {
                let limit: String?
                let usage: String?
            }
            let storageQuota: Quota
        }
        let about: About = try await json(makeRequest("https://www.googleapis.com/drive/v3/about", ["fields": "storageQuota(limit,usage)"]))
        // Contas sem limite não mandam o campo.
        guard let limit = about.storageQuota.limit.flatMap({ Int64($0) }) else { return nil }
        return max(0, limit - (about.storageQuota.usage.flatMap { Int64($0) } ?? 0))
    }

    func folderID(album: String?) async throws -> String {
        let root = try await folder(named: "Octo", key: "raiz", parent: nil)
        guard let album else { return root }
        // O nome vira um código: as marcas do Drive têm limite de tamanho.
        let key = Insecure.MD5.hash(data: Data(album.utf8)).map { String(format: "%02x", $0) }.joined()
        return try await folder(named: album, key: key, parent: root)
    }

    func newFileID() async throws -> String {
        struct IDs: Decodable { let ids: [String] }
        let result: IDs = try await json(makeRequest("\(Self.filesURL)/generateIds", ["count": "1", "space": "drive"]))
        guard let id = result.ids.first else { throw DriveUploadError.stalled }
        return id
    }

    func startSession(for entry: DriveUploadEntry, id: String, folderID: String) async throws -> URL {
        var request = makeRequest("https://www.googleapis.com/upload/drive/v3/files", ["uploadType": "resumable"])
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue(entry.mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
        request.setValue("\(entry.size ?? 0)", forHTTPHeaderField: "X-Upload-Content-Length")
        request.httpBody = try JSONEncoder().encode(NewFile(
            id: id, name: entry.fileName, mimeType: entry.mimeType, parents: [folderID],
            appProperties: ["octoMD5": entry.md5 ?? ""]
        ))
        let (_, response) = try await perform(request)
        guard let location = response.value(forHTTPHeaderField: "Location"), let url = URL(string: location) else {
            throw DriveUploadError.stalled
        }
        return url
    }

    func status(of session: URL, size: Int64) async throws -> DriveSessionStatus {
        var request = URLRequest(url: session)
        request.httpMethod = "PUT"
        request.setValue("bytes */\(size)", forHTTPHeaderField: "Content-Range")
        request.setValue("0", forHTTPHeaderField: "Content-Length")
        request.httpBody = Data()
        request.setValue("Bearer \(try await auth.validAccessToken())", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        guard let http, let status = DriveUploadEngine.sessionStatus(
            code: http.statusCode, range: http.value(forHTTPHeaderField: "Range")
        ) else { throw DriveUploadError.http(http?.statusCode ?? 0) }
        return status
    }

    func trash(id: String) async throws {
        var request = makeRequest("\(Self.filesURL)/\(id)", [:])
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["trashed": true])
        _ = try await perform(request)
    }

    // MARK: - Pastas

    /// Acha pela marca do Octo, e não pelo nome: uma pasta "Octo" criada à mão não aceita
    /// arquivos do app, e a do app pode ser renomeada ou mudada de lugar sem criar outra.
    private func folder(named name: String, key: String, parent: String?) async throws -> String {
        if let known = folders[key] {
            // A pasta pode ter sido apagada no Drive com o app aberto: sem conferir, todos os envios
            // seguintes falhariam até fechar o Octo.
            if try await file(id: known) != nil { return known }
            folders[key] = nil
        }
        var query = "mimeType = '\(Self.folderMIME)' and appProperties has { key='octoPasta' and value='\(key)' }"
            + " and 'me' in owners and trashed = false"
        if let parent { query += " and '\(parent)' in parents" }
        if let found = try await list(query).first {
            folders[key] = found.id
            return found.id
        }
        var request = makeRequest(Self.filesURL, ["fields": "id"])
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(NewFile(
            id: nil, name: name, mimeType: Self.folderMIME, parents: parent.map { [$0] },
            appProperties: ["octoPasta": key]
        ))
        let created: FileDTO = try await json(request)
        folders[key] = created.id
        return created.id
    }

    // MARK: - HTTP

    private struct NewFile: Encodable {
        let id: String?
        let name: String
        let mimeType: String
        let parents: [String]?
        let appProperties: [String: String]
    }

    private struct FileDTO: Decodable {
        let id: String
        let md5Checksum: String?
        let ownedByMe: Bool?
        let trashed: Bool?
        let createdTime: String?

        var remote: DriveRemoteFile {
            DriveRemoteFile(
                id: id, md5: md5Checksum, isMine: ownedByMe ?? false,
                createdAt: DriveFileDetails.date(createdTime)
            )
        }
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    }

    private func list(_ query: String) async throws -> [FileDTO] {
        struct Page: Decodable { let files: [FileDTO] }
        let page: Page = try await json(makeRequest(Self.filesURL, [
            "q": query, "fields": "files(id,md5Checksum,ownedByMe,trashed,createdTime)", "pageSize": "100"
        ]))
        return page.files
    }

    private func makeRequest(_ url: String, _ query: [String: String]) -> URLRequest {
        var components = URLComponents(string: url)!
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            // Um "+" no nome da música viraria espaço do lado do Google.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return URLRequest(url: components.url!)
    }

    private func json<T: Decodable>(_ request: URLRequest) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await perform(request).0)
    }

    /// Limite de pedidos e falhas passageiras: espera um pouco e tenta de novo.
    private func perform(_ original: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            var request = original
            request.setValue("Bearer \(try await auth.validAccessToken())", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw DriveUploadError.http(0) }
            if (200..<300).contains(http.statusCode) { return (data, http) }
            let body = String(decoding: data, as: UTF8.self)
            if http.statusCode == 403 {
                if body.contains("storageQuotaExceeded") { throw DriveUploadError.noDriveSpace }
                if body.contains("insufficientPermissions") || body.contains("SCOPE_INSUFFICIENT") {
                    throw DriveUploadError.needsPermission
                }
            }
            let isRateLimit = http.statusCode == 429 || (http.statusCode == 403 && body.contains("ateLimitExceeded"))
            guard attempt < 2, isRateLimit || (500...599).contains(http.statusCode) else {
                throw DriveUploadError.http(http.statusCode)
            }
            attempt += 1
            try await Task.sleep(for: .seconds(attempt * attempt))
        }
    }
}
