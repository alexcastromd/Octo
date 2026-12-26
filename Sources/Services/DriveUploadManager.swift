import Foundation
import Network
import Observation
import UIKit

/// Fila de envio de músicas do iPhone para a pasta "Octo" do Google Drive.
/// Uma por vez, só quando a pessoa pede, e sem nunca alterar ou apagar nada no iPhone.
@MainActor
@Observable
final class DriveUploadManager {
    nonisolated static let sessionID = "octo.drive-uploads"
    private static let cellularKey = "driveUpload.allowsCellular"

    private(set) var entries: [DriveUploadEntry] = []
    /// Bytes que o Google já recebeu da música atual.
    private(set) var sentBytes: Int64 = 0
    private(set) var currentID: UUID?
    /// Por que a fila está parada (sem internet, sem permissão…).
    private(set) var pauseReason: String?
    /// Está nos dados móveis (só conta quando eles não são permitidos).
    private(set) var isOnCellular = false

    var allowsCellular = UserDefaults.standard.bool(forKey: DriveUploadManager.cellularKey) {
        didSet {
            guard allowsCellular != oldValue else { return }
            UserDefaults.standard.set(allowsCellular, forKey: Self.cellularKey)
            // A regra vai em cada transferência: refaz a atual, de onde parou.
            if current != nil {
                isRestarting = true
                current?.cancel()
            }
            start()
        }
    }

    private let auth: GoogleAuthService
    private let offline: OfflineManager
    private let storeURL = URL.applicationSupportDirectory.appending(path: "drive-uploads.json")
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var current: Task<DriveUploadEntry, Error>?
    @ObservationIgnored private var isRestarting = false
    @ObservationIgnored private var isTransferring = false
    @ObservationIgnored private var awakeID = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var client: (loginID: String, api: DriveUploadClient)?
    @ObservationIgnored private let monitor = NWPathMonitor()
    /// Criado só quando há envio, para quem nunca usa não abrir a sessão à toa.
    @ObservationIgnored private lazy var transfer = DriveUploadTransfer(sessionID: Self.sessionID) { [weak self] id, bytes in
        Task { @MainActor in
            guard let self, self.currentID == id else { return }
            self.sentBytes = bytes
        }
    }

    init(auth: GoogleAuthService, offline: OfflineManager) {
        self.auth = auth
        self.offline = offline
    }

    var pending: [DriveUploadEntry] { entries.filter(\.state.isPending) }

    var isWaitingForWiFi: Bool { isOnCellular && !allowsCellular && !pending.isEmpty }

    /// Ao abrir o app: retoma o que ficou no meio.
    func resume() {
        if let data = try? Data(contentsOf: storeURL),
           let saved = try? JSONDecoder().decode([DriveUploadEntry].self, from: data) {
            entries = saved
        }
        DriveUploadTransfer.removeParts(except: Set(pending.map(\.id)))
        monitor.pathUpdateHandler = { [weak self] path in
            let isCellular = path.usesInterfaceType(.cellular)
            let isOnline = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                self.isOnCellular = isCellular
                if isOnline { self.start() }
            }
        }
        monitor.start(queue: .main)
        start()
    }

    // MARK: - Fila

    /// Devolve quantas entraram (as que já estão na fila não entram de novo).
    @discardableResult
    func enqueue(_ tracks: [DriveItem]) -> Int {
        let queued = Set(pending.map(\.trackID))
        var seen = Set<String>()
        let new = tracks.filter { !queued.contains($0.id) && seen.insert($0.id).inserted }
        let ids = Set(new.map(\.id))
        // Um novo pedido substitui o resultado antigo da mesma música.
        entries.removeAll { ids.contains($0.trackID) }
        entries += new.map { track in
            DriveUploadEntry(
                trackID: track.id,
                title: track.displayTitle,
                fileName: track.name,
                mimeType: track.streamingMIMEType ?? "application/octet-stream",
                folderName: DriveUploadEngine.folderName(album: track.displayAlbum, artist: offline.albumArtist(for: track)),
                size: track.size
            )
        }
        save()
        start()
        return new.count
    }

    func cancel(_ entry: DriveUploadEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
        if currentID == entry.id { current?.cancel() }
    }

    func cancelPending() {
        entries.removeAll(where: \.state.isPending)
        save()
        current?.cancel()
    }

    func retry(_ entry: DriveUploadEntry) {
        guard let idx = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[idx].state = .waiting
        save()
        start()
    }

    func clearFinished() {
        entries.removeAll { !$0.state.isPending }
        save()
    }

    // MARK: - Envio

    func start() {
        guard runner == nil, !pending.isEmpty else { return }
        guard auth.isSignedIn else {
            pauseReason = "Entre no Google Drive para continuar."
            return
        }
        guard auth.canUpload else {
            pauseReason = DriveUploadError.needsPermission.errorDescription
            return
        }
        guard !isWaitingForWiFi else { return }
        pauseReason = nil
        runner = Task {
            await run()
            runner = nil
            currentID = nil
            releaseAwake()
        }
    }

    private func run() async {
        while let entry = pending.first, !isWaitingForWiFi {
            currentID = entry.id
            sentBytes = 0
            isRestarting = false
            keepAwake()
            let task = Task { try await upload(entry) }
            current = task
            let result = await task.result
            current = nil
            switch result {
            case .success(let done):
                if let driveID = done.driveID, let md5 = done.md5, let size = done.size {
                    offline.recordDriveCopy(of: done.trackID, driveID: driveID, md5: md5, size: size)
                    let copy = DriveItem(
                        id: driveID, name: done.fileName, mimeType: done.mimeType, size: size,
                        folderName: nil, contentMD5: md5
                    )
                    DriveBackupLoader.shared.add(copy, loginID: auth.loginID)
                }
            case .failure(let error):
                if isRestarting {
                    isRestarting = false
                    continue
                }
                // Tirada da fila pela pessoa: segue para a próxima.
                guard entries.contains(where: { $0.id == entry.id }) else { continue }
                if let reason = pauseMessage(for: error) {
                    pauseReason = reason
                    return
                }
                setState(.failed(message(for: error)), of: entry.id)
            }
        }
    }

    private func upload(_ entry: DriveUploadEntry) async throws -> DriveUploadEntry {
        // Antes de tudo: dois envios da mesma música ao mesmo tempo se atrapalhariam.
        isTransferring = true
        await transfer.settleLeftovers(current: entry.id)
        isTransferring = false
        keepAwake()
        try Task.checkCancellation()

        guard let track = offline.downloadedTracks.first(where: { $0.id == entry.trackID }),
              let file = offline.localURL(for: track) else { throw DriveUploadError.missingFile }
        let knownIDs = (track.isLocalImport ? [] : [track.id]) + (track.linkedDriveIDs ?? [])
        let loginID = auth.loginID
        if client?.loginID != loginID { client = (loginID, DriveUploadClient(auth: auth)) }
        let engine = DriveUploadEngine(api: client!.api, accountID: loginID) { [weak self] session, file, offset, size in
            try await self?.send(entry.id, to: session, file: file, offset: offset, size: size)
        }
        return try await engine.upload(entry, file: file, knownIDs: knownIDs) { [weak self] changed in
            await self?.update(changed)
        }
    }

    private func send(_ id: UUID, to url: URL, file: URL, offset: Int64, size: Int64) async throws {
        // Folga maior: o acesso vai fixo no pedido, e o envio pode demorar.
        let token = try await auth.validAccessToken(minValidity: 1800)
        sentBytes = offset
        isTransferring = true
        // Durante a transferência quem trabalha é o iOS; o app pode dormir.
        releaseAwake()
        defer {
            isTransferring = false
            keepAwake()
        }
        try await transfer.send(
            entryID: id, to: url, file: file, offset: offset, size: size, token: token, allowsCellular: allowsCellular
        )
    }

    /// O iOS acordou o app porque um envio terminou: confere e abre o próximo antes de dormir.
    func finishBackgroundEvents() async {
        start()
        for round in 0..<50 {
            try? await Task.sleep(for: .milliseconds(500))
            if runner == nil || (round >= 3 && isTransferring) { break }
        }
    }

    // MARK: - Apoio

    /// Sem internet ou sem permissão, todas falhariam igual: a fila espera em vez de queimar uma por uma.
    private func pauseMessage(for error: Error) -> String? {
        if DriveUploadEngine.isOffline(error) { return "Sem conexão com o Google Drive. O envio continua quando ela voltar." }
        if error as? DriveUploadError == .needsPermission { return DriveUploadError.needsPermission.errorDescription }
        if error is AuthError { return error.localizedDescription }
        return nil
    }

    private func message(for error: Error) -> String {
        if error is CancellationError || (error as NSError).code == NSURLErrorCancelled { return "O envio foi interrompido." }
        return error.localizedDescription
    }

    private func update(_ entry: DriveUploadEntry) {
        guard let idx = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[idx] = entry
        save()
    }

    private func setState(_ state: DriveUploadEntry.State, of id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].state = state
        save()
    }

    private func save() {
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: storeURL, options: .atomic)
    }

    /// Pede ao iOS uns segundos para preparar ou conferir uma música com o app em segundo plano.
    private func keepAwake() {
        guard awakeID == .invalid else { return }
        awakeID = UIApplication.shared.beginBackgroundTask(withName: "envio-drive") { [weak self] in
            MainActor.assumeIsolated { self?.releaseAwake() }
        }
    }

    private func releaseAwake() {
        guard awakeID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(awakeID)
        awakeID = .invalid
    }
}
