import Foundation

/// Transferência dos bytes numa sessão de segundo plano: o iOS continua enviando com a tela
/// bloqueada, lendo o arquivo direto do disco (sem carregar a música na memória).
final class DriveUploadTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Guardado na própria tarefa, para reconhecê-la quando o app abre de novo.
    private struct Ticket: Codable {
        let entryID: UUID
        let offset: Int64
    }

    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<Void, Error>] = [:]
    /// Terminaram antes de alguém esperar por elas.
    private var finished: [Int: Result<Void, Error>] = [:]
    private var lastReported: [Int: Int64] = [:]
    private let onProgress: @Sendable (UUID, Int64) -> Void
    private let sessionID: String

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: sessionID)
        // Foi a pessoa que pediu: não esperar carregador nem rede ociosa.
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    init(sessionID: String, onProgress: @escaping @Sendable (UUID, Int64) -> Void) {
        self.sessionID = sessionID
        self.onProgress = onProgress
        super.init()
        _ = session
    }

    /// Espera um envio que ficou em andamento numa abertura anterior do app e cancela os que
    /// não estão mais na fila.
    func settleLeftovers(current: UUID) async {
        for task in await session.allTasks {
            if Self.ticket(of: task)?.entryID == current {
                // O resultado não importa: quem chama pergunta ao Google quanto chegou.
                // O app pode ter sido fechado antes de ela começar: parada, a espera não teria fim.
                task.resume()
                try? await wait(for: task)
            } else {
                task.cancel()
            }
        }
    }

    func send(
        entryID: UUID, to url: URL, file: URL, offset: Int64, size: Int64, token: String, allowsCellular: Bool
    ) async throws {
        let part = Self.partURL(for: entryID)
        defer { try? FileManager.default.removeItem(at: part) }
        var source = file
        if offset > 0 {
            try await Task.detached(priority: .utility) {
                try DriveUploadEngine.copyRemainder(of: file, from: offset, to: part)
            }.value
            source = part
        }
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.allowsCellularAccess = allowsCellular
        request.setValue(DriveUploadEngine.contentRange(from: offset, size: size), forHTTPHeaderField: "Content-Range")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let task = session.uploadTask(with: request, fromFile: source)
        task.taskDescription = (try? JSONEncoder().encode(Ticket(entryID: entryID, offset: offset)))
            .map { String(decoding: $0, as: UTF8.self) }
        task.resume()
        try await wait(for: task)
    }

    private func wait(for task: URLSessionTask) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                let result = finished.removeValue(forKey: task.taskIdentifier)
                if result == nil { waiting[task.taskIdentifier] = continuation }
                lock.unlock()
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            task.cancel()
        }
    }

    private static func ticket(of task: URLSessionTask) -> Ticket? {
        task.taskDescription.flatMap { try? JSONDecoder().decode(Ticket.self, from: Data($0.utf8)) }
    }

    private static func partURL(for entryID: UUID) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("octo-envio-\(entryID.uuidString).part")
    }

    /// Restos de envios que não estão mais na fila.
    static func removeParts(except entryIDs: Set<UUID>) {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let keep = Set(entryIDs.map { partURL(for: $0).lastPathComponent })
        for name in (try? fm.contentsOfDirectory(atPath: caches.path)) ?? []
        where name.hasPrefix("octo-envio-") && !keep.contains(name) {
            try? fm.removeItem(at: caches.appendingPathComponent(name))
        }
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        // Chega muitas vezes por segundo: só repassa a cada 1%.
        lock.lock()
        let last = lastReported[task.taskIdentifier] ?? 0
        let shouldReport = totalBytesSent - last >= max(totalBytesExpectedToSend / 100, 1) || totalBytesSent < last
        if shouldReport { lastReported[task.taskIdentifier] = totalBytesSent }
        lock.unlock()
        guard shouldReport, let ticket = Self.ticket(of: task) else { return }
        onProgress(ticket.entryID, ticket.offset + totalBytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: Result<Void, Error>
        let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        if let error {
            result = .failure(error)
        } else if (200..<300).contains(code) || code == 308 {
            // 308 = o Google recebeu só uma parte; quem espera pergunta quanto.
            result = .success(())
        } else {
            result = .failure(DriveUploadError.http(code))
        }
        lock.lock()
        lastReported[task.taskIdentifier] = nil
        let continuation = waiting.removeValue(forKey: task.taskIdentifier)
        if continuation == nil { finished[task.taskIdentifier] = result }
        lock.unlock()
        continuation?.resume(with: result)
    }
}
