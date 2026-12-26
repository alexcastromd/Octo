import Foundation
import Observation

/// Procura as músicas das pastas fixadas. Fica fora da tela: sair dela no meio não joga fora o que já
/// foi encontrado (antes a procura recomeçava do zero a cada visita e, com muitas pastas, nunca acabava).
@MainActor
@Observable
final class DriveSongsLoader {
    static let shared = DriveSongsLoader()

    private(set) var folders: [DriveSongFolder] = []
    /// Pastas fixadas (ou dentro delas) que não existem mais no Drive.
    private(set) var missingFolders: [BreadcrumbFolder] = []
    private(set) var errorMessage: String?
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    /// Pastas já vistas na procura atual, para mostrar que ela está andando.
    private(set) var visitedFolders = 0

    @ObservationIgnored private var rootIDs: [String]?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Identifica a procura atual: o fim de uma que foi trocada por outra é ignorado.
    @ObservationIgnored private var runID = 0
    @ObservationIgnored private var loadedAt = Date.distantPast

    /// Abre com a última lista guardada e procura de novo se ela já tem mais de dez minutos.
    func open(_ roots: [BreadcrumbFolder], auth: GoogleAuthService, offline: OfflineManager) {
        let ids = roots.map(\.id)
        if ids != rootIDs {
            task?.cancel()
            task = nil
            runID += 1
            rootIDs = ids
            folders = DriveSongsCache.load(for: roots) ?? []
            missingFolders = []
            errorMessage = nil
            isLoading = false
            hasLoaded = false
            loadedAt = .distantPast
        }
        guard Date.now.timeIntervalSince(loadedAt) > 600 else { return }
        start(roots, auth: auth, offline: offline)
    }

    func refresh(_ roots: [BreadcrumbFolder], auth: GoogleAuthService, offline: OfflineManager) async {
        start(roots, auth: auth, offline: offline)
        await task?.value
    }

    private func start(_ roots: [BreadcrumbFolder], auth: GoogleAuthService, offline: OfflineManager) {
        guard !roots.isEmpty, task == nil else { return }
        runID += 1
        let id = runID
        isLoading = true
        errorMessage = nil
        visitedFolders = 0
        // Sem lista guardada, mostra as músicas conforme aparecem. Com ela, só troca no fim: uma lista
        // pela metade no lugar da completa pareceria que músicas sumiram.
        let showsPartial = folders.isEmpty || !hasLoaded && DriveSongsCache.load(for: roots) == nil
        task = Task {
            var tracks: [DriveItem] = []
            do {
                // Renova a sessão uma vez só, antes dos pedidos em paralelo.
                _ = try await auth.validAccessToken()
                let drive = GoogleDriveService(auth: auth)
                let found = try await DriveSongs.collect(from: roots, batchSize: 25) { partial, visited in
                    await self.show(partial, visited: visited, run: id, replacesList: showsPartial)
                } list: { batch in
                    // "Compartilhados comigo" não é uma pasta de verdade: tem consulta própria.
                    var result = try await drive.listItems(inFolders: batch.filter { $0.id != GoogleDriveService.sharedWithMeId })
                    if batch.contains(where: { $0.id == GoogleDriveService.sharedWithMeId }) {
                        result[GoogleDriveService.sharedWithMeId] = try await drive.listItems(inFolderId: GoogleDriveService.sharedWithMeId)
                    }
                    return result
                }
                guard id == runID else { return }
                folders = found.folders
                missingFolders = found.missingFolders
                hasLoaded = true
                loadedAt = .now
                DriveSongsCache.save(found.folders, for: roots)
                tracks = found.folders.flatMap(\.tracks)
            } catch {
                guard id == runID else { return }
                if !(error is CancellationError), (error as NSError).code != NSURLErrorCancelled {
                    errorMessage = error.localizedDescription
                        + (folders.isEmpty ? "" : " A lista abaixo pode estar incompleta.")
                }
            }
            isLoading = false
            task = nil
            // Depois de liberar a tela: ler os arquivos do iPhone para comparar pode demorar.
            if !tracks.isEmpty { await offline.linkDriveCopies(tracks) }
        }
    }

    private func show(_ found: DriveSongs.Found, visited: Int, run: Int, replacesList: Bool) {
        guard run == runID else { return }
        visitedFolders = visited
        if replacesList { folders = found.folders }
    }
}
