import Foundation

/// Uma música na fila de envio para o Drive. Gravada em disco: o envio continua de onde parou
/// mesmo que o iOS feche o app no meio.
struct DriveUploadEntry: Codable, Identifiable, Equatable {
    enum State: Codable, Equatable {
        case waiting
        case sending
        /// Enviada e conferida: o conteúdo no Drive é igual ao do iPhone.
        case saved
        /// Já havia uma cópia igual no Drive: nada foi enviado.
        case alreadyThere
        case failed(String)

        var isPending: Bool { self == .waiting || self == .sending }
    }

    var id = UUID()
    let trackID: String
    let title: String
    let fileName: String
    let mimeType: String
    /// Pasta do álbum dentro de "Octo". nil = direto em "Octo".
    let folderName: String?
    var state: State = .waiting
    var size: Int64?
    var md5: String?
    /// Id que o arquivo terá no Drive, escolhido antes de enviar: depois de uma queda dá para
    /// perguntar se ele chegou, em vez de enviar de novo e criar uma cópia repetida.
    var driveID: String?
    var sessionURL: URL?
    /// Login em que a sessão de envio foi aberta: ela não vale para outra conta.
    var accountID: String?
    /// Quando a cópia que já existia entrou no Drive.
    var foundAt: Date?

    mutating func forgetSession() {
        driveID = nil
        sessionURL = nil
        accountID = nil
    }
}

/// Um arquivo visto no Drive.
struct DriveRemoteFile: Equatable {
    let id: String
    var md5: String?
    var isMine = true
    var createdAt: Date?
}

enum DriveSessionStatus: Equatable {
    case complete
    /// O Google já tem os primeiros N bytes.
    case received(Int64)
    case expired
}

enum DriveUploadError: LocalizedError, Equatable {
    case missingFile
    case noDriveSpace
    case noPhoneSpace
    case corrupted
    case needsPermission
    case http(Int)
    case stalled

    var errorDescription: String? {
        switch self {
        case .missingFile: return "O arquivo não está mais no iPhone."
        case .noDriveSpace: return "Não há espaço suficiente no Google Drive."
        case .noPhoneSpace: return "Falta espaço no iPhone para continuar o envio de onde parou."
        case .corrupted: return "A cópia chegou diferente da música do iPhone e foi para a lixeira do Drive. Tente de novo."
        case .needsPermission: return "O Octo ainda não tem permissão para enviar ao Drive."
        case .http(let code): return "O Google Drive recusou o envio (erro \(code))."
        case .stalled: return "O envio parou de avançar. Tente de novo."
        }
    }
}

/// O que o envio precisa do Google Drive. Separado para os testes simularem quedas sem internet.
protocol DriveUploadAPI: Sendable {
    /// Arquivos meus com este nome, ou já enviados pelo Octo com este conteúdo.
    func find(name: String, md5: String) async throws -> [DriveRemoteFile]
    /// nil = não existe ou está na lixeira.
    func file(id: String) async throws -> DriveRemoteFile?
    /// nil = sem limite.
    func freeSpace() async throws -> Int64?
    func folderID(album: String?) async throws -> String
    func newFileID() async throws -> String
    func startSession(for entry: DriveUploadEntry, id: String, folderID: String) async throws -> URL
    func status(of session: URL, size: Int64) async throws -> DriveSessionStatus
    func trash(id: String) async throws
}

/// Envia uma música, sem nunca alterar o arquivo do iPhone: ele só é aberto para leitura.
struct DriveUploadEngine {
    /// Envia os bytes a partir de `offset`.
    typealias Send = @Sendable (_ session: URL, _ file: URL, _ offset: Int64, _ size: Int64) async throws -> Void

    let api: any DriveUploadAPI
    let accountID: String
    let send: Send
    /// Espera antes da próxima tentativa.
    var pause: @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0 * $0 * 2)) }

    static let maxFailures = 5

    /// - Parameters:
    ///   - knownIDs: arquivos do Drive de onde a música veio ou que têm o mesmo conteúdo.
    ///   - save: grava o andamento, para continuar depois de uma queda.
    func upload(
        _ original: DriveUploadEntry, file: URL, knownIDs: [String] = [],
        save: @Sendable (DriveUploadEntry) async -> Void
    ) async throws -> DriveUploadEntry {
        var entry = original
        let (size, md5) = try await Self.fingerprint(of: file)
        // O arquivo mudou desde a última tentativa, ou a conta é outra: os bytes já enviados não servem.
        if entry.md5 != md5 || entry.size != size || entry.accountID != accountID { entry.forgetSession() }
        entry.md5 = md5
        entry.size = size

        if let id = entry.driveID, let remote = try await api.file(id: id) {
            return try await verify(entry, remote: remote, save: save)
        }
        var offset: Int64?
        if entry.sessionURL == nil {
            if let copy = try await existingCopy(of: entry, md5: md5, knownIDs: knownIDs) {
                entry.driveID = copy.id
                entry.foundAt = copy.createdAt
                entry.state = .alreadyThere
                await save(entry)
                return entry
            }
            if let free = try await api.freeSpace(), free < size { throw DriveUploadError.noDriveSpace }
            try await open(&entry, save: save)
            offset = 0
        }

        var failures = 0
        var best: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let session = entry.sessionURL, let driveID = entry.driveID else { throw DriveUploadError.stalled }
            do {
                if offset == nil {
                    switch try await api.status(of: session, size: size) {
                    case .complete:
                        return try await verify(entry, remote: try await uploaded(driveID), save: save)
                    case .received(let bytes):
                        if bytes > best {
                            best = bytes
                            failures = 0
                        } else if bytes >= size {
                            throw DriveUploadError.stalled
                        }
                        offset = min(bytes, size)
                    case .expired:
                        // A sessão também some depois de concluída: confere antes de recomeçar.
                        if let remote = try await api.file(id: driveID) {
                            return try await verify(entry, remote: remote, save: save)
                        }
                        entry.forgetSession()
                        try await open(&entry, save: save)
                        best = 0
                        failures += 1
                        offset = 0
                        if failures >= Self.maxFailures { throw DriveUploadError.stalled }
                        continue
                    }
                }
                try await send(session, file, offset ?? 0, size)
                offset = nil
                if let remote = try await api.file(id: driveID) {
                    return try await verify(entry, remote: remote, save: save)
                }
                failures += 1
                if failures >= Self.maxFailures { throw DriveUploadError.stalled }
            } catch {
                guard Self.isWorthRetrying(error), failures + 1 < Self.maxFailures else { throw error }
                failures += 1
                offset = nil
                try await pause(failures)
            }
        }
    }

    private func open(_ entry: inout DriveUploadEntry, save: @Sendable (DriveUploadEntry) async -> Void) async throws {
        let folder = try await api.folderID(album: entry.folderName)
        let id = try await api.newFileID()
        entry.sessionURL = try await api.startSession(for: entry, id: id, folderID: folder)
        entry.driveID = id
        entry.accountID = accountID
        entry.state = .sending
        await save(entry)
    }

    /// Só vale cópia da própria conta: a de outra pessoa pode sumir a qualquer hora.
    private func existingCopy(of entry: DriveUploadEntry, md5: String, knownIDs: [String]) async throws -> DriveRemoteFile? {
        for id in knownIDs {
            if let remote = try await api.file(id: id), remote.isMine, remote.md5 == md5 { return remote }
        }
        return try await api.find(name: entry.fileName, md5: md5).first { $0.isMine && $0.md5 == md5 }
    }

    /// O arquivo pode levar uns instantes para aparecer depois do último byte.
    private func uploaded(_ id: String) async throws -> DriveRemoteFile {
        for attempt in 1...3 {
            if let remote = try await api.file(id: id) { return remote }
            try await pause(attempt)
        }
        throw DriveUploadError.stalled
    }

    /// Só é "salva" depois de o Google informar o mesmo MD5 do arquivo do iPhone.
    private func verify(
        _ entry: DriveUploadEntry, remote: DriveRemoteFile, save: @Sendable (DriveUploadEntry) async -> Void
    ) async throws -> DriveUploadEntry {
        var entry = entry
        var remote = remote
        for attempt in 1...3 where remote.md5 == nil {
            try await pause(attempt)
            if let again = try await api.file(id: remote.id) { remote = again }
        }
        // Sem a conferência não dá para afirmar nada; a próxima tentativa volta a perguntar.
        guard let md5 = remote.md5 else { throw DriveUploadError.stalled }
        guard md5 == entry.md5 else {
            // É o arquivo que o próprio Octo acabou de criar, e vai para a lixeira, não some.
            try? await api.trash(id: remote.id)
            entry.forgetSession()
            await save(entry)
            throw DriveUploadError.corrupted
        }
        entry.state = .saved
        entry.sessionURL = nil
        await save(entry)
        return entry
    }

    static func fingerprint(of file: URL) async throws -> (Int64, String) {
        try await Task.detached(priority: .utility) {
            guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber,
                  size.int64Value > 0, let md5 = DriveLibraryIndex.md5(of: file) else {
                throw DriveUploadError.missingFile
            }
            return (size.int64Value, md5)
        }.value
    }

    /// Internet caiu ou o Google falhou: tenta de novo. Falta de espaço ou permissão, não.
    static func isWorthRetrying(_ error: Error) -> Bool {
        if isOffline(error) { return true }
        switch error as? DriveUploadError {
        case .stalled: return true
        // 401: o acesso venceu no meio. 404 e 410: a sessão de envio venceu.
        case .http(let code): return [401, 404, 408, 410, 429].contains(code) || (500...599).contains(code)
        default: return false
        }
    }

    static func isOffline(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSURLErrorDomain && error.code != NSURLErrorCancelled
    }

    // MARK: - Protocolo de envio retomável

    /// "bytes 100-999/1000": o que este pedido leva.
    static func contentRange(from offset: Int64, size: Int64) -> String {
        "bytes \(offset)-\(size - 1)/\(size)"
    }

    /// Lê a resposta à pergunta "quanto já chegou?".
    static func sessionStatus(code: Int, range: String?) -> DriveSessionStatus? {
        switch code {
        case 200, 201: return .complete
        case 308:
            // "bytes=0-524287". Sem o cabeçalho, nada chegou ainda.
            let last = range?.split(separator: "-").last.flatMap { Int64($0) }
            return .received(last.map { $0 + 1 } ?? 0)
        case 404, 410: return .expired
        default: return nil
        }
    }

    /// Copia o que falta enviar para `destination`, aos poucos: o envio em segundo plano do iOS
    /// só aceita arquivos inteiros. O original só é lido.
    static func copyRemainder(of file: URL, from offset: Int64, to destination: URL) throws {
        let fm = FileManager.default
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(offset))
        try? fm.removeItem(at: destination)
        guard fm.createFile(atPath: destination.path, contents: nil) else { throw DriveUploadError.noPhoneSpace }
        do {
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            var isDone = false
            while !isDone {
                try autoreleasepool {
                    if let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                        try output.write(contentsOf: chunk)
                    } else {
                        isDone = true
                    }
                }
            }
        } catch {
            // Uma parte incompleta não pode ficar ocupando o espaço que faltou.
            try? fm.removeItem(at: destination)
            throw DriveUploadError.noPhoneSpace
        }
    }

    /// Pasta da música dentro de "Octo".
    static func folderName(album: String, artist: String) -> String? {
        guard album != DriveItem.noAlbumTitle else { return nil }
        return artist.isEmpty ? album : "\(artist) - \(album)"
    }
}
