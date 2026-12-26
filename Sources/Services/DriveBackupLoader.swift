import Foundation
import Observation

/// Lista dos áudios do Drive para o backup. Fica guardada no iPhone (ler milhares de arquivos a
/// cada visita demorava minutos) e a leitura continua mesmo saindo da tela.
@MainActor
@Observable
final class DriveBackupLoader {
    static let shared = DriveBackupLoader()

    private struct Cache: Codable {
        let loginID: String
        var date: Date
        var items: [DriveItem]
    }

    /// nil = o Drive ainda não foi lido.
    var items: [DriveItem]? { cache?.items }
    var date: Date? { cache?.date }
    private(set) var isListing = false
    /// Arquivos já vistos na leitura atual.
    private(set) var listed = 0
    /// Músicas do iPhone ainda não conferidas, e quantas eram.
    private(set) var unread = Set<String>()
    private(set) var toRead = 0
    private(set) var errorMessage: String?
    /// Muda quando a lista na tela precisa ser refeita.
    private(set) var revision = 0

    private var cache: Cache?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var taskLoginID = ""
    /// Enviadas enquanto o Drive era lido: a página em que elas estariam pode já ter passado.
    @ObservationIgnored private var addedWhileListing: [DriveItem] = []
    private let url = URL.applicationSupportDirectory.appending(path: "drive-backup.json")

    /// Mostra a lista guardada; só lê o Drive de novo se não há nenhuma ou ela é de outro dia.
    func open(auth: GoogleAuthService, offline: OfflineManager) {
        use(auth.loginID)
        let isOld = date.map { !Calendar.current.isDateInToday($0) } ?? true
        start(auth: auth, offline: offline, listsDrive: isOld)
    }

    /// Pedido pela pessoa: lê o Drive de novo.
    func refresh(auth: GoogleAuthService, offline: OfflineManager) async {
        use(auth.loginID)
        // Só conferindo os arquivos do iPhone (pode levar minutos): para e lê o Drive de novo. Antes,
        // puxar para atualizar nessa hora não fazia nada. O que já foi conferido fica guardado.
        if !isListing {
            task?.cancel()
            task = nil
        }
        start(auth: auth, offline: offline, listsDrive: true)
        await task?.value
    }

    /// Música recém-enviada: entra na lista guardada sem precisar ler o Drive outra vez.
    func add(_ item: DriveItem, loginID: String) {
        use(loginID)
        if isListing { addedWhileListing.append(item) }
        guard cache != nil else { return }
        cache?.items.removeAll { $0.id == item.id }
        cache?.items.append(item)
        save()
        revision += 1
    }

    /// Carrega o que foi guardado para este login (o de outra conta não serve).
    private func use(_ loginID: String) {
        guard cache?.loginID != loginID else { return }
        if taskLoginID != loginID {
            task?.cancel()
            task = nil
        }
        let saved = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) }
        cache = saved?.loginID == loginID ? saved : nil
        unread = []
        errorMessage = nil
        revision += 1
    }

    private func start(auth: GoogleAuthService, offline: OfflineManager, listsDrive: Bool) {
        guard task == nil else { return }
        let loginID = auth.loginID
        taskLoginID = loginID
        errorMessage = nil
        task = Task {
            do {
                if listsDrive {
                    isListing = true
                    listed = 0
                    addedWhileListing = []
                    var found = try await GoogleDriveService(auth: auth).myAudioFiles { self.listed = $0 }
                    try Task.checkCancellation()
                    let known = Set(found.map(\.id))
                    found += addedWhileListing.filter { !known.contains($0.id) }
                    addedWhileListing = []
                    cache = Cache(loginID: loginID, date: .now, items: found)
                    save()
                    isListing = false
                }
                if let items {
                    await offline.linkDriveCopies(items, includingCopies: true) { left, total in
                        // Trocada por uma leitura nova: o andamento agora é o dela.
                        guard !Task.isCancelled else { return }
                        let isFirst = self.toRead != total || left.count == total
                        self.unread = left
                        self.toRead = total
                        // Refazer a cada música pesaria: a lista anda de dez em dez.
                        if isFirst || left.count % 10 == 0 { self.revision += 1 }
                    }
                }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
            // Uma leitura trocada por outra (mudou a conta) não mexe no estado da nova.
            guard !Task.isCancelled else { return }
            isListing = false
            task = nil
            revision += 1
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(cache).write(to: url, options: .atomic)
    }
}
