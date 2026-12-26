import SwiftUI

/// "Músicas do Drive" (aba Fontes): as faixas das pastas fixadas numa lista só, para ver o que
/// já está no iPhone e o que falta baixar sem abrir pasta por pasta.
struct DriveSongsView: View {
    @Environment(GoogleAuthService.self) private var auth
    @Environment(OfflineManager.self) private var offline

    let roots: [BreadcrumbFolder]

    @State private var filter = DriveSongFilter.all
    @AppStorage(DriveSort.storageKey) private var sort = DriveSort.name

    /// A procura vive fora da tela: continua ao sair daqui.
    private let loader = DriveSongsLoader.shared
    private var folders: [DriveSongFolder] { loader.folders }
    private var isLoading: Bool { loader.isLoading }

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

            if isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(loader.visitedFolders == 0
                        ? "Procurando músicas…"
                        : "Procurando músicas… \(Plural.count(loader.visitedFolders, "pasta vista", "pastas vistas"))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
            }

            if let errorMessage = loader.errorMessage {
                DriveErrorSection(message: errorMessage) { await load() }
            }
            if let downloadError = offline.errorMessage {
                Section {
                    Label(downloadError, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .font(.footnote)
                }
            }

            if !loader.missingFolders.isEmpty {
                Section {
                    Label(
                        "Não encontrei no Drive: \(loader.missingFolders.map(\.name).joined(separator: ", ")). Se você fixou, pode desafixar em Fontes.",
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
            if !folders.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { DriveSortMenu(sort: $sort) }
            }
        }
        .refreshable { await load() }
        .onAppear { loader.open(roots, auth: auth, offline: offline) }
    }

    private var visibleFolders: [(folder: DriveSongFolder, tracks: [DriveItem], downloaded: Int)] {
        // Mais recentes: a pasta com a música mais nova primeiro, e dentro dela as mais novas no topo.
        let ordered = sort == .name ? folders : folders
            .map { (folder: $0, latest: DriveSort.latest(of: $0.tracks)) }
            .sorted { $0.latest > $1.latest }
            .map { DriveSongFolder(id: $0.folder.id, title: $0.folder.title, tracks: sort.sorted($0.folder.tracks)) }
        return ordered.compactMap { folder in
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
        } else if loader.hasLoaded {
            ContentUnavailableView(
                "Nenhuma música encontrada",
                systemImage: "music.note.list",
                description: Text("As pastas fixadas não têm áudio.")
            )
        }
    }

    private func load() async {
        await loader.refresh(roots, auth: auth, offline: offline)
    }
}

/// Ordem das listas do Drive, na barra de cima.
struct DriveSortMenu: View {
    @Binding var sort: DriveSort

    var body: some View {
        Menu {
            Picker("Ordenar por", selection: $sort) {
                ForEach(DriveSort.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
            }
        } label: {
            Label("Ordenar", systemImage: "arrow.up.arrow.down")
        }
    }
}
