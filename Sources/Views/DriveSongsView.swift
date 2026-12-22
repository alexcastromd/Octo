import SwiftUI

/// "Músicas do Drive" (aba Fontes): as faixas das pastas fixadas numa lista só, para ver o que
/// já está no iPhone e o que falta baixar sem abrir pasta por pasta.
struct DriveSongsView: View {
    @Environment(GoogleAuthService.self) private var auth
    @Environment(OfflineManager.self) private var offline

    let roots: [BreadcrumbFolder]

    @State private var folders: [DriveSongFolder] = []
    @State private var filter = DriveSongFilter.all
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    /// Pastas fixadas (ou dentro delas) que não existem mais no Drive.
    @State private var missingFolders: [BreadcrumbFolder] = []

    var body: some View {
        let visible = visibleFolders

        List {
            if !folders.isEmpty {
                Picker("Mostrar", selection: $filter) {
                    ForEach(DriveSongFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            if let errorMessage {
                DriveErrorSection(message: errorMessage) { await load() }
            }
            if let downloadError = offline.errorMessage {
                Section {
                    Label(downloadError, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .font(.footnote)
                }
            }

            if !missingFolders.isEmpty {
                Section {
                    Label(
                        "Não encontrei no Drive: \(missingFolders.map(\.name).joined(separator: ", ")). Se você fixou, pode desafixar em Fontes.",
                        systemImage: "folder.badge.questionmark"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }

            ForEach(visible, id: \.folder.id) { entry in
                Section {
                    if filter != .downloaded, entry.downloaded < entry.folder.tracks.count {
                        DriveDownloadSummaryView(tracks: entry.folder.tracks)
                    }
                    ForEach(entry.tracks) { track in
                        DriveTrackRow(item: track, queue: entry.tracks)
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.folder.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("\(entry.downloaded) de \(entry.folder.tracks.count) no iPhone")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .textCase(nil)
                }
            }

            if visible.isEmpty { emptyState.listRowBackground(Color.clear) }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Músicas do Drive")
        .toolbar {
            // Com a lista guardada na tela, só este sinal mostra que ela está sendo conferida.
            if isLoading && !folders.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { ProgressView() }
            }
        }
        .refreshable { await load() }
        .task {
            guard !hasLoaded else { return }
            if folders.isEmpty { folders = DriveSongsCache.load(for: roots) ?? [] }
            await load()
        }
    }

    private var visibleFolders: [(folder: DriveSongFolder, tracks: [DriveItem], downloaded: Int)] {
        folders.compactMap { folder in
            var tracks: [DriveItem] = []
            var downloaded = 0
            for track in folder.tracks {
                let isDownloaded = offline.driveStatus(of: track).isOnPhone
                if isDownloaded { downloaded += 1 }
                if filter.includes(isDownloaded: isDownloaded) { tracks.append(track) }
            }
            return tracks.isEmpty ? nil : (folder, tracks, downloaded)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if roots.isEmpty {
            ContentUnavailableView(
                "Nenhuma pasta fixada",
                systemImage: "pin",
                description: Text("Em Todas as pastas, abra a pasta das suas músicas e toque no alfinete.")
            )
        } else if !folders.isEmpty {
            ContentUnavailableView(
                filter == .missing ? "Tudo baixado" : "Nenhuma música no iPhone",
                systemImage: filter == .missing ? "checkmark.circle" : "arrow.down.circle"
            )
        } else if hasLoaded {
            ContentUnavailableView(
                "Nenhuma música encontrada",
                systemImage: "music.note.list",
                description: Text("As pastas fixadas não têm áudio.")
            )
        } else if errorMessage == nil {
            ProgressView("Procurando músicas…")
                .frame(maxWidth: .infinity)
        }
    }

    private func load() async {
        guard !roots.isEmpty, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        do {
            // Renova a sessão uma vez só, antes dos pedidos em paralelo.
            _ = try await auth.validAccessToken()
            let drive = GoogleDriveService(auth: auth)
            let found = try await DriveSongs.collect(from: roots) { folder in
                try await drive.listItems(inFolderId: folder.id, folderName: folder.name)
            }
            folders = found.folders
            missingFolders = found.missingFolders
            hasLoaded = true
            DriveSongsCache.save(found.folders, for: roots)
            await offline.linkDriveCopies(found.folders.flatMap(\.tracks))
        } catch {
            // Sair da tela no meio da procura não é erro para mostrar.
            if !(error is CancellationError), (error as NSError).code != NSURLErrorCancelled {
                errorMessage = error.localizedDescription
            }
        }
    }
}
