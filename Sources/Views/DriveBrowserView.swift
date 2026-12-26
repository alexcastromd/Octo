import SwiftUI

/// Aba Fontes. Cada pasta do Drive é uma tela empurrada de verdade no `NavigationStack`:
/// assim o iOS cuida do voltar (botão, deslizar da borda e o deslizar do meio da tela do
/// iOS 26), com a animação e o cancelamento do sistema. Antes as pastas trocavam dentro da
/// mesma tela (uma pilha num `@State`) e o voltar era um arraste próprio que disputava com
/// a lista e falhava com frequência.
struct DriveBrowserView: View {
    @State private var path: [BreadcrumbFolder] = []

    var body: some View {
        NavigationStack(path: $path) {
            DriveFolderView(folder: .driveRoot, isRoot: true) { path = [$0] }
                .navigationDestination(for: BreadcrumbFolder.self) { folder in
                    DriveFolderView(folder: folder, isRoot: false) { path = [$0] }
                }
        }
    }
}

extension BreadcrumbFolder {
    static let driveRoot = BreadcrumbFolder(id: "root", name: "Meu Drive")
}

/// Uma pasta do Drive, ou a raiz da aba: as fontes e os atalhos para o Drive.
private struct DriveFolderView: View {
    @Environment(GoogleAuthService.self) private var auth
    @Environment(OfflineManager.self) private var offline
    @Environment(WiFiUploadServer.self) private var wifiServer

    let folder: BreadcrumbFolder
    let isRoot: Bool
    /// Abre uma pasta fixada como a única tela acima da raiz (o voltar leva às Fontes).
    let openPinned: (BreadcrumbFolder) -> Void

    @State private var items: [DriveItem] = []
    @State private var audioItems: [DriveItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var searchText = ""
    /// Pasta/busca cujos itens estão em `items`.
    @State private var loadedKey = ""
    /// Muda a cada lista carregada, para refazer a contagem das subpastas.
    @State private var loadCount = 0
    @State private var countedLoad = 0
    /// Músicas de cada subpasta, com as pastas dentro dela. nil = não contadas.
    @State private var subfolderSongs: [String: [DriveItem]]?
    /// Pasta cujas informações estão abertas.
    @State private var folderInfo: DriveItem?
    @AppStorage(DriveSort.storageKey) private var sort = DriveSort.name
    @AppStorage("pinnedDriveFolders") private var pinnedData = Data()
    @State private var pinnedFolders: [BreadcrumbFolder] = Self.decodePinnedFolders(
        UserDefaults.standard.data(forKey: "pinnedDriveFolders") ?? Data()
    )

    private static func decodePinnedFolders(_ data: Data) -> [BreadcrumbFolder] {
        (try? JSONDecoder().decode([BreadcrumbFolder].self, from: data)) ?? []
    }

    private func setItems(_ newItems: [DriveItem]) {
        let latest = (subfolderSongs ?? [:]).mapValues { DriveSort.latest(of: $0) }
        items = sort.sorted(newItems, latest: latest)
        audioItems = items.filter { !$0.isFolder }
    }

    private func savePinned(_ list: [BreadcrumbFolder]) {
        pinnedFolders = list
        pinnedData = (try? JSONEncoder().encode(list)) ?? Data()
    }

    private var isCurrentPinned: Bool {
        pinnedFolders.contains { $0.id == currentFolder.id }
    }

    private func togglePin() {
        var list = pinnedFolders
        if let idx = list.firstIndex(where: { $0.id == currentFolder.id }) {
            list.remove(at: idx)
        } else {
            list.append(currentFolder)
        }
        savePinned(list)
    }

    private func open(pinned: BreadcrumbFolder) {
        searchText = ""
        openPinned(pinned)
    }

    @ViewBuilder
    private var pinnedSection: some View {
        if isAtRoot && searchText.isEmpty && auth.isSignedIn {
            Section {
                NavigationLink {
                    DriveSongsView(roots: pinnedFolders)
                } label: {
                    driveLinkLabel("Todas as músicas do Drive", systemImage: "music.note.list")
                }
                ForEach(pinnedFolders) { folder in
                    Button { open(pinned: folder) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "pin.fill")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 36)
                            Text(folder.name)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            savePinned(pinnedFolders.filter { $0.id != folder.id })
                        } label: {
                            Label("Desafixar", systemImage: "pin.slash")
                        }
                    }
                }
                Button {
                    open(pinned: BreadcrumbFolder(id: GoogleDriveService.sharedWithMeId, name: "Compartilhados comigo"))
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.2.fill")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 36)
                        Text("Compartilhados comigo")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                }
                NavigationLink {
                    DriveUploadsView()
                } label: {
                    DriveUploadsLinkLabel()
                }
                // As pastas do Drive inteiro ficam atrás desta linha: abertas aqui, as de
                // música se perdiam no meio de todas as outras.
                NavigationLink(value: BreadcrumbFolder.driveRoot) {
                    driveLinkLabel("Todas as pastas", systemImage: "folder.fill")
                }
            } header: {
                Text("Google Drive")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }
        }
    }

    private func driveLinkLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 36)
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
        }
        .padding(.vertical, 4)
    }

    private var currentFolder: BreadcrumbFolder { folder }

    var body: some View {
        contentList
        .navigationTitle(isAtRoot ? "Fontes" : currentFolder.name)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            // Sem botão próprio de voltar: o do sistema aparece sozinho nas pastas.
            // Itens separados: o iOS 26 aplica o agrupamento Liquid Glass automaticamente.
            if auth.isSignedIn {
                if !isAtRoot || !loadedKey.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) { DriveSortMenu(sort: $sort) }
                }
                if !isAtRoot, currentFolder.id != BreadcrumbFolder.driveRoot.id {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { togglePin() } label: {
                            Label(
                                isCurrentPinned ? "Desafixar esta pasta" : "Fixar esta pasta",
                                systemImage: isCurrentPinned ? "pin.fill" : "pin"
                            )
                        }
                    }
                }
                if !isAtRoot {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task { await loadCurrentFolder() }
                        } label: {
                            Label("Atualizar", systemImage: "arrow.clockwise")
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Buscar músicas ou pastas no Drive")
        // A busca fica recolhida num botão na barra de baixo até ser tocada (iOS 26).
        .searchToolbarBehavior(.minimize)
        .onSubmit(of: .search) {
            Task { await loadCurrentFolder() }
        }
        .onChange(of: searchText) { _, newValue in
            if newValue.isEmpty {
                Task { await loadCurrentFolder() }
            }
        }
        .onChange(of: sort) { _, _ in setItems(items) }
        .onChange(of: pinnedData) { _, newData in
            pinnedFolders = Self.decodePinnedFolders(newData)
        }
        .task(id: auth.isSignedIn) {
            if auth.isSignedIn {
                await loadCurrentFolder()
            }
        }
        .task(id: loadCount) { await compareWithLibrary() }
        .sheet(item: $folderInfo) { DriveFileInfoSheet(item: $0) }
    }

    /// Contar o Drive inteiro ou tudo o que foi compartilhado levaria pedidos demais.
    private var countsSubfolders: Bool {
        !isAtRoot && searchText.isEmpty
            && folder.id != BreadcrumbFolder.driveRoot.id && folder.id != GoogleDriveService.sharedWithMeId
    }

    /// Conta as subpastas e reconhece o que já está no iPhone por outro caminho.
    private func compareWithLibrary() async {
        guard loadCount > 0, countedLoad != loadCount else { return }
        let load = loadCount
        // Primeiro o que está na tela: a contagem pode demorar.
        await offline.linkDriveCopies(audioItems)
        var songs: [String: [DriveItem]]?
        if countsSubfolders {
            let subfolders = items.filter(\.isFolder).map { BreadcrumbFolder(id: $0.id, name: $0.name) }
            let drive = GoogleDriveService(auth: auth)
            // A contagem é um extra: se falhar, a pasta segue funcionando sem ela.
            songs = try? await DriveSongs.songs(
                under: subfolders, insideStems: DriveSongs.isStemsFolder(folder.name),
                list: { try await drive.listItems(inFolders: $0) }
            )
        }
        guard !Task.isCancelled, load == loadCount else { return }
        subfolderSongs = songs
        countedLoad = load
        // Agora se sabe a música mais nova de cada subpasta.
        if sort == .recent { setItems(items) }
        if let songs { await offline.linkDriveCopies(songs.values.flatMap { $0 }) }
    }

    /// O que "Baixar as que faltam" considera: a pasta aberta e, se contadas, as subpastas.
    private var folderSongs: [DriveItem] {
        // Na ordem da tela, para baixar na ordem em que aparecem.
        DriveSongs.countable(audioItems, in: folder)
            + items.filter(\.isFolder).flatMap { subfolderSongs?[$0.id] ?? [] }
    }

    private var isAtRoot: Bool { isRoot }

    private var sourcesHeader: some View {
        VStack(spacing: 14) {
            // Google Drive
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "icloud.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 40, height: 40)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Google Drive")
                            .font(.headline)
                        HStack(spacing: 5) {
                            Circle()
                                .fill(auth.isSignedIn ? Color.green : Color.secondary)
                                .frame(width: 7, height: 7)
                            Text(driveStatusText)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    if auth.isAuthenticating {
                        ProgressView()
                    } else if auth.isSignedIn {
                        // Trocar de conta é raro: num menu, para não ser o botão mais chamativo da tela.
                        Menu {
                            Button {
                                // Abre o seletor de contas; se cancelar, a sessão atual continua.
                                Task {
                                    await auth.signIn()
                                    if auth.isSignedIn { await loadCurrentFolder() }
                                }
                            } label: {
                                Label("Trocar conta", systemImage: "person.crop.circle")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Opções da conta Google")
                    } else if !auth.clientId.isEmpty {
                        Button {
                            Task { await auth.signIn() }
                        } label: {
                            Text("Entrar")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(.systemBackground))
                                .padding(.horizontal, 18)
                                .frame(height: 36)
                                .background(Color.accentColor, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let err = auth.errorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 26, style: .continuous))

            // Wi-Fi
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 40, height: 40)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enviar do computador")
                            .font(.headline)
                        Text(wifiServer.isRunning ? "Abra no computador, na mesma rede Wi-Fi" : "Pelo navegador, na mesma rede Wi-Fi")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    Toggle("Servidor Wi-Fi", isOn: Binding(
                        get: { wifiServer.isRunning },
                        set: { isOn in
                            if isOn {
                                wifiServer.start(offlineManager: offline)
                            } else {
                                wifiServer.stop()
                            }
                        }
                    ))
                    .labelsHidden()
                }

                if wifiServer.isRunning, let url = wifiServer.serverURL {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Código")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(wifiServer.pin)
                            .font(.system(.title2, design: .monospaced).weight(.bold))
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel("Código \(wifiServer.pin.map { String($0) }.joined(separator: " "))")
                        Spacer()
                        Text("Digite no navegador")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        Text(url)
                            .font(.callout.monospaced().weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .frame(height: 44)
                            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        Button {
                            UIPasteboard.general.string = url
                        } label: {
                            Text("Copiar")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color(.systemBackground))
                                .padding(.horizontal, 16)
                                .frame(height: 44)
                                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    if wifiServer.uploadedCount > 0 {
                        Text("Recebidos agora: \(Plural.count(wifiServer.uploadedCount, "arquivo", "arquivos"))")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                    }
                }

                if let err = wifiServer.errorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 26, style: .continuous))

            // Armazenamento
            HStack {
                Text("\(Plural.count(offline.songCount, "música", "músicas")) · \(offline.albums.count) álbuns")
                Spacer()
                Text("\(offline.formattedTotalStorage) no iPhone")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
        }
    }

    private var driveStatusText: String {
        if auth.isSignedIn { return "Conectado" }
        if auth.clientId.isEmpty { return "Configure o Client ID em Ajustes" }
        return "Desconectado"
    }

    private var contentList: some View {
        List {
            if isAtRoot && searchText.isEmpty {
                sourcesHeader
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                LinkedFoldersSection(manager: offline.linkedFolders)
            }

            if auth.isSignedIn {
            if let errorMessage {
                DriveErrorSection(message: errorMessage) { await loadCurrentFolder() }
            }

            if let downloadError = offline.errorMessage {
                Section {
                    Label(downloadError, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .font(.footnote)
                }
            }

            pinnedSection

            if isAtRoot && loadedKey.isEmpty {
                // A aba só lista arquivos depois de uma busca; as pastas têm tela própria.
                EmptyView()
            } else if isLoading && items.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("Carregando pastas...")
                    Spacer()
                }
                .listRowBackground(Color.clear)
            } else if items.isEmpty {
                ContentUnavailableView(
                    "Nenhum áudio encontrado",
                    systemImage: "music.note.list",
                    description: Text("Abra uma pasta com arquivos FLAC, ALAC, WAV, M4A ou MP3.")
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    if !isAtRoot, searchText.isEmpty {
                        let songs = folderSongs
                        if !songs.isEmpty {
                            DriveDownloadSummaryView(
                                tracks: songs,
                                skipsSubfolders: subfolderSongs == nil && items.contains(where: \.isFolder)
                            )
                        }
                    }
                    ForEach(items) { item in
                        if item.isFolder {
                            folderRow(item)
                        } else {
                            DriveTrackRow(item: item, queue: audioItems, showsFolder: !searchText.isEmpty)
                        }
                    }
                }
            }
            }
        }
        // Grupos arredondados sobre fundo cinza, como o app Ajustes (v3).
        .listStyle(.insetGrouped)
        .refreshable {
            await loadCurrentFolder()
        }
    }

    private func folderRow(_ folder: DriveItem) -> some View {
        // Empurra a pasta como tela nova; a seta (›) quem desenha é a própria lista.
        NavigationLink(value: BreadcrumbFolder(id: folder.id, name: folder.name)) {
            HStack(spacing: 12) {
                Image(systemName: "folder.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if let songs = subfolderSongs?[folder.id], !songs.isEmpty {
                        let summary = offline.driveSummary(of: songs)
                        let isComplete = summary.onPhone == summary.total
                        Text(isComplete ? "Tudo no iPhone (\(summary.total))" : "\(summary.onPhone) de \(summary.total) no iPhone")
                            .font(.caption)
                            .foregroundStyle(isComplete ? Color.green : .secondary)
                    }
                }
                Spacer()
            }
            .padding(.vertical, 4)
        }
        .contextMenu {
            Button { folderInfo = folder } label: { Label("Informações", systemImage: "info.circle") }
        }
        .swipeActions {
            Button { folderInfo = folder } label: { Label("Informações", systemImage: "info.circle") }
        }
    }

    private func loadCurrentFolder() async {
        // Na raiz da aba não há pasta para carregar, só resultado de busca.
        if isAtRoot && searchText.isEmpty {
            setItems([])
            loadedKey = ""
            errorMessage = nil
            isLoading = false
            return
        }
        isLoading = true
        errorMessage = nil
        let drive = GoogleDriveService(auth: auth)
        let requestedID = currentFolder.id
        let requestedSearch = searchText
        // Trocou de pasta/busca: some com a lista anterior (antes ela ficava na tela durante
        // o carregamento e tocar uma faixa montava a fila com a pasta errada).
        let key = requestedID + "\u{1F}" + requestedSearch
        if key != loadedKey {
            setItems([])
            subfolderSongs = nil
            loadedKey = key
        }
        do {
            let result = try await drive.listItems(
                inFolderId: requestedID,
                folderName: currentFolder.name,
                searchQuery: requestedSearch.isEmpty ? nil : requestedSearch
            )
            // Descarta resposta atrasada se o usuário já foi para outra pasta/busca.
            guard requestedID == currentFolder.id, requestedSearch == searchText else { return }
            setItems(result)
            loadCount += 1
        } catch {
            guard requestedID == currentFolder.id, requestedSearch == searchText else { return }
            // Navegação/pull-to-refresh cancelado não é erro para mostrar.
            if !(error is CancellationError), (error as NSError).code != NSURLErrorCancelled {
                errorMessage = error.localizedDescription
            }
        }
        isLoading = false
    }
}

/// Linha de uma faixa do Drive: toca ao tocar, com o estado do download e o botão de baixar.
struct DriveTrackRow: View {
    @Environment(GoogleAuthService.self) private var auth
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    @Environment(StemsPlayer.self) private var stems

    let item: DriveItem
    /// O que toca em seguida.
    let queue: [DriveItem]
    /// Na busca, cada resultado vem de uma pasta diferente.
    var showsFolder = false
    @State private var showsInfo = false
    @State private var asksStemsDownload = false
    /// Saiu desta tela durante o download: a música não começa a tocar sozinha depois.
    @State private var isVisible = false

    private var isStems: Bool { StemsLibrary.isStemsFile(item) }

    private func play() {
        if isStems, offline.stemsTrack(for: item) == nil {
            // O player do Estúdio precisa do arquivo inteiro no iPhone para separar os instrumentos.
            asksStemsDownload = true
        } else {
            Task { await player.play(track: item, in: queue) }
        }
    }

    private func downloadAndPlay() async {
        await offline.download(item: item, auth: auth, drive: GoogleDriveService(auth: auth))
        guard isVisible, offline.stemsTrack(for: item) != nil else { return }
        await player.play(track: item, in: queue)
    }

    private var stemsDownloadMessage: String {
        let size = item.formattedSize.map { " São \($0)." } ?? ""
        return "Para abrir no Estúdio, com os instrumentos separados, ela precisa estar no iPhone.\(size)"
    }

    var body: some View {
        let isStemsCurrent = isStems && stems.isFrontmost && stems.current != nil
            && stems.current?.id == offline.stemsTrack(for: item)?.id
        let isCurrent = isStemsCurrent || player.currentTrack?.id == item.id
        let isPlaying = isStemsCurrent ? stems.isPlaying : player.isPlaying
        let status = offline.driveStatus(of: item)

        return HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isCurrent ? Color.accentColor.opacity(0.18) : Color(.secondarySystemFill))
                            .frame(width: 42, height: 42)
                        Image(systemName: isCurrent && isPlaying ? "waveform" : "music.note")
                            .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.displayTitle)
                            .font(.body.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                            .lineLimit(2)

                        HStack(spacing: 6) {
                            Text(isStems ? "Stems" : item.formatBadge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                                .foregroundStyle(.secondary)

                            if let size = item.formattedSize {
                                Text(size)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            DriveTrackDownloadBadge(
                                itemID: item.id,
                                status: status,
                                progressStore: offline.downloadProgressStore
                            )
                        }

                        if showsFolder, let folderName = item.folderName {
                            Label(folderName, systemImage: "folder")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if case .maybe(let track) = status {
                            Text("Parecida com “\(track.displayTitle)”, em \(DuplicateFinder.location(of: track))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                // Stems não entram na fila das músicas comuns.
                if !isStems { QueueContextMenu(track: item) }
                Button { showsInfo = true } label: { Label("Informações", systemImage: "info.circle") }
            }

            Button { showsInfo = true } label: {
                Image(systemName: "info.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 32, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Informações de \(item.displayTitle)")

            DriveTrackDownloadControl(
                item: item,
                status: status,
                progressStore: offline.downloadProgressStore,
                onDownload: {
                    let drive = GoogleDriveService(auth: auth)
                    Task {
                        await offline.download(item: item, auth: auth, drive: drive, replacing: status == .outdated)
                    }
                },
                onCancel: {
                    offline.cancelDownload(for: item)
                }
            )
        }
        .padding(.vertical, 2)
        .sheet(isPresented: $showsInfo) { DriveFileInfoSheet(item: item) }
        .alert("Baixar esta música em stems?", isPresented: $asksStemsDownload) {
            Button("Baixar e tocar") { Task { await downloadAndPlay() } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(stemsDownloadMessage)
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }
}

/// Aviso de falha ao ler o Drive, com o botão de reconectar quando o problema é a sessão.
struct DriveErrorSection: View {
    @Environment(GoogleAuthService.self) private var auth

    let message: String
    let onReconnect: () async -> Void

    private var needsReconnect: Bool {
        message.contains("invalid_client") || message.contains("OAuth") || message.contains("Entre de novo")
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    message.contains("invalid_client") ? "Sessão do Google Drive precisa ser reconectada." : message,
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.orange)
                .font(.footnote)

                if needsReconnect {
                    Button("Reconectar Google Drive") {
                        Task {
                            await auth.signIn()
                            if auth.isSignedIn { await onReconnect() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// Resumo de uma pasta: quantas já estão no iPhone e o botão para baixar só as que faltam.
struct DriveDownloadSummaryView: View {
    @Environment(GoogleAuthService.self) private var auth
    @Environment(OfflineManager.self) private var offline

    let tracks: [DriveItem]
    /// As subpastas ficaram fora da conta (ainda contando, ou são pastas demais).
    var skipsSubfolders = false

    var body: some View {
        let summary = offline.driveSummary(of: tracks)
        let isComplete = summary.onPhone == summary.total

        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(isComplete ? "Tudo no iPhone (\(summary.total))" : "\(summary.onPhone) de \(summary.total) no iPhone")
                    .font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: isComplete ? "checkmark.circle.fill" : "iphone")
                    .foregroundStyle(isComplete ? Color.green : Color.accentColor)
            }

            DriveDownloadActions(
                tracks: tracks, summary: summary, progressStore: offline.downloadProgressStore,
                onDownload: {
                    let drive = GoogleDriveService(auth: auth)
                    Task { await offline.downloadAll(summary.missing, auth: auth, drive: drive) }
                },
                onCancel: { offline.cancelAllDownloads() }
            )

            ForEach(notes(summary), id: \.self) { note in
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func notes(_ summary: DriveDownloadSummary) -> [String] {
        var notes: [String] = []
        if summary.maybe > 0 {
            notes.append(summary.maybe == 1
                ? "1 talvez você já tenha. Ela não entra no botão: confira na lista."
                : "\(summary.maybe) talvez você já tenha. Elas não entram no botão: confira na lista.")
        }
        if summary.outdated > 0 {
            notes.append(summary.outdated == 1
                ? "1 tem versão nova no Drive. Toque na seta dela para trocar."
                : "\(summary.outdated) têm versão nova no Drive. Toque na seta de cada uma para trocar.")
        }
        if skipsSubfolders { notes.append("Sem contar as subpastas.") }
        return notes
    }
}

/// Botão de baixar ou de cancelar. Observa o progresso separado do resto, para o resumo da
/// pasta não ser refeito a cada 1% baixado.
private struct DriveDownloadActions: View {
    let tracks: [DriveItem]
    let summary: DriveDownloadSummary
    let progressStore: DownloadProgressStore
    let onDownload: () -> Void
    let onCancel: () -> Void

    var body: some View {
        let active = tracks.reduce(0) { $0 + (progressStore.isDownloading($1.id) ? 1 : 0) }
        if active > 0 {
            HStack {
                Text("Baixando \(active)…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancelar downloads", action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        } else if !summary.missing.isEmpty {
            Button(action: onDownload) {
                Label(title, systemImage: "arrow.down.circle")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
        }
    }

    private var title: String {
        let count = summary.missing.count
        let title = count == 1 ? "Baixar a que falta" : "Baixar as \(count) que faltam"
        guard summary.missingBytes > 0 else { return title }
        let size = ByteCountFormatter.string(fromByteCount: summary.missingBytes, countStyle: .file)
        return title + " · " + (summary.hasUnknownSize ? "mais de \(size)" : size)
    }
}

/// Onde está a música: no iPhone, só no Drive, com versão nova ou talvez repetida.
private struct DriveTrackDownloadBadge: View {
    let itemID: String
    let status: DriveTrackStatus
    let progressStore: DownloadProgressStore

    var body: some View {
        if progressStore.isDownloading(itemID) {
            label("Baixando…", color: .accentColor)
        } else {
            switch status {
            case .onPhone: label("No iPhone", systemImage: "checkmark", color: .green)
            case .outdated: label("Versão nova no Drive", systemImage: "arrow.triangle.2.circlepath", color: .orange)
            case .maybe: label("Talvez você já tenha", systemImage: "questionmark.circle", color: .orange)
            case .missing: label("Só no Drive", systemImage: "icloud", color: .secondary)
            }
        }
    }

    private func label(_ text: String, systemImage: String? = nil, color: Color) -> some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(color)
        .lineLimit(1)
    }
}

/// Anel de progresso com botão de cancelar, selo de concluído ou botão de baixar.
private struct DriveTrackDownloadControl: View {
    let item: DriveItem
    let status: DriveTrackStatus
    let progressStore: DownloadProgressStore
    let onDownload: () -> Void
    let onCancel: () -> Void

    var body: some View {
        if let progress = progressStore.progress(for: item.id) {
            Button(action: onCancel) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.15), lineWidth: 2.5)
                        .frame(width: 26, height: 26)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 26, height: 26)
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancelar download")
        } else if status == .onPhone {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
        } else {
            Button(action: onDownload) {
                Image(systemName: status == .outdated ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .font(.title3)
                    .foregroundStyle(status == .outdated ? Color.orange : .secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(status == .outdated ? "Trocar pela versão nova" : "Baixar")
        }
    }
}
