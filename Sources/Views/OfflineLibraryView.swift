import SwiftUI
import UniformTypeIdentifiers

struct OfflineLibraryView: View {
    /// Zoom da capa na grade para a página do álbum (e de volta, puxando para baixo).
    @Namespace private var albumZoom
    @Environment(OfflineManager.self) private var offline
    @State private var trackActions = TrackActionState()
    /// Faixa esperando confirmação para apagar (deslizar para apagar).
    @State private var pendingDelete: DriveItem?
    @AppStorage("libraryShowFileNames") private var showFileNames = false
    @Environment(AudioPlayerManager.self) private var player

    enum LibraryMode: String, CaseIterable, Identifiable {
        case albums = "Álbuns"
        case artists = "Artistas"
        case songs = "Músicas"
        case spatial = "Espaciais"
        case untagged = "Sem informações"
        case versions = "Minhas versões"
        var id: String { rawValue }
    }

    /// nil = tela inicial da Biblioteca (lista de categorias). Com valor, a lista daquela
    /// categoria, aberta por cima (sem a fileira de chips).
    let fixedMode: LibraryMode?

    init(fixedMode: LibraryMode? = nil) {
        self.fixedMode = fixedMode
        _mode = State(initialValue: fixedMode ?? .albums)
    }

    /// "Só espaciais": vale para álbuns, artistas, músicas e recentes.
    @AppStorage("library.onlySpatial") private var onlySpatial = false

    /// Faixas sem artista ou sem álbum (ex.: importadas só com o nome do arquivo).
    @State private var untaggedSelection: Set<String> = []
    @State private var showBatchEdit = false

    /// Listas derivadas atualizadas apenas quando a revisão da biblioteca, busca,
    /// filtros ou ordenação mudam — evitando reordenação em tempo de body durante a reprodução.
    @State private var filteredAlbums: [AlbumGroup] = []
    @State private var recentAlbums: [AlbumGroup] = []
    @State private var filteredArtists: [ArtistGroup] = []
    @State private var filteredSongs: [DriveItem] = []
    @State private var untaggedTracks: [DriveItem] = []
    @State private var filteredSpatial: [DriveItem] = []
    @State private var spatialAlbumGroups: [SpatialGroup] = []
    @State private var spatialArtistGroups: [SpatialGroup] = []

    @State private var mode: LibraryMode = .albums

    enum SpatialGrouping: String, CaseIterable, Identifiable {
        case albums = "Álbuns"
        case artists = "Artistas"
        case tracks = "Faixas"
        var id: String { rawValue }
    }

    @State private var spatialGrouping: SpatialGrouping = .albums

    /// Ordenação de cada lista, lembrada entre aberturas.
    enum AlbumSort: String, CaseIterable, Identifiable {
        case title, artist, recent
        var id: String { rawValue }
        var label: String {
            switch self {
            case .title: return "Título"
            case .artist: return "Artista"
            case .recent: return "Adicionados recentemente"
            }
        }
    }
    enum SongSort: String, CaseIterable, Identifiable {
        case title, artist, album, recent, duration
        var id: String { rawValue }
        var label: String {
            switch self {
            case .title: return "Título"
            case .artist: return "Artista"
            case .album: return "Álbum"
            case .recent: return "Adicionadas recentemente"
            case .duration: return "Duração"
            }
        }
    }
    enum ArtistSort: String, CaseIterable, Identifiable {
        case name, tracks
        var id: String { rawValue }
        var label: String { self == .name ? "Nome" : "Mais músicas" }
    }
    @AppStorage("library.albumSort") private var albumSort: AlbumSort = .title
    @AppStorage("library.songSort") private var songSort: SongSort = .title
    @AppStorage("library.artistSort") private var artistSort: ArtistSort = .name
    @State private var showFileImporter = false
    @State private var showWiFiSheet = false
    @State private var showOrganizer = false
    @State private var searchText = ""

    private let albumColumns = [
        GridItem(.flexible(), spacing: 16),
        GridItem(.flexible(), spacing: 16)
    ]

    private struct ListInputKey: Hashable {
        let revision: Int
        let searchText: String
        let onlySpatial: Bool
        let albumSort: AlbumSort
        let artistSort: ArtistSort
        let songSort: SongSort
        let mode: LibraryMode
        let fixedMode: LibraryMode?
        let spatialGrouping: SpatialGrouping
    }

    private var listInputKey: ListInputKey {
        ListInputKey(
            revision: offline.libraryRevision,
            searchText: searchText,
            onlySpatial: onlySpatial,
            albumSort: albumSort,
            artistSort: artistSort,
            songSort: songSort,
            mode: mode,
            fixedMode: fixedMode,
            spatialGrouping: spatialGrouping
        )
    }

    private func refreshLists() {
        if fixedMode == nil {
            let albums = makeFilteredAlbums()
            filteredAlbums = albums
            recentAlbums = Array(LibrarySorting.albums(albums, by: .recent).prefix(6))
            filteredArtists = makeFilteredArtists()
            filteredSongs = makeFilteredSongs(from: makeSearchedSongs())
            return
        }
        switch mode {
        case .albums:
            filteredAlbums = makeFilteredAlbums()
        case .artists:
            filteredArtists = makeFilteredArtists()
        case .songs:
            filteredSongs = makeFilteredSongs(from: makeSearchedSongs())
        case .untagged:
            // Ordenada pelo menu "Ordenar" (antes ele não mudava nada nesta lista).
            untaggedTracks = LibrarySorting.songs(makeSearchedSongs().filter(offline.needsInfo), by: songSort)
        case .versions:
            break
        case .spatial:
            let spatial = makeFilteredSongs(from: makeSearchedSongs()).filter(\.isMultichannel)
            filteredSpatial = spatial
            switch spatialGrouping {
            case .albums:
                spatialAlbumGroups = makeSpatialAlbumGroups(from: spatial)
            case .artists:
                spatialArtistGroups = makeSpatialArtistGroups(from: spatial)
            case .tracks:
                break
            }
        }
    }

    private func makeFilteredAlbums() -> [AlbumGroup] {
        var list = searchText.isEmpty ? offline.albums : offline.albums.filter {
            $0.title.localizedStandardContains(searchText)
                || $0.artist.localizedStandardContains(searchText)
        }
        // O "Sem Álbum" gigante não é um álbum: essas faixas ficam em Músicas.
        list.removeAll { $0.title == DriveItem.noAlbumTitle }
        if onlySpatial { list = list.filter { $0.tracks.contains(where: \.isMultichannel) } }
        return LibrarySorting.albums(list, by: albumSort)
    }

    private static let unknownArtist = LibraryGrouping.normalize("Artista Desconhecido")

    private func makeFilteredArtists() -> [ArtistGroup] {
        var list = searchText.isEmpty ? offline.artists : offline.artists.filter {
            $0.name.localizedStandardContains(searchText)
        }
        // "Artista Desconhecido" não é um artista: essas faixas estão em Músicas e em Sem informações.
        list.removeAll { LibraryGrouping.normalize($0.name) == Self.unknownArtist }
        if onlySpatial { list = list.filter { $0.tracks.contains(where: \.isMultichannel) } }
        return LibrarySorting.artists(list, by: artistSort)
    }

    /// Músicas pela busca, sem o filtro de espaciais (base do "Sem informações").
    /// Ignora maiúsculas e acentos, como a aba Buscar.
    private func makeSearchedSongs() -> [DriveItem] {
        searchText.isEmpty ? offline.libraryTracks : offline.libraryTracks.filter {
            $0.displayTitle.localizedStandardContains(searchText)
                || $0.displayArtist.localizedStandardContains(searchText)
                || $0.displayAlbum.localizedStandardContains(searchText)
                || $0.name.localizedStandardContains(searchText)
        }
    }

    private func makeFilteredSongs(from searched: [DriveItem]) -> [DriveItem] {
        let list = onlySpatial ? searched.filter(\.isMultichannel) : searched
        return LibrarySorting.songs(list, by: songSort)
    }

    /// Menu "Ordenar por" da lista aberta (como o "Ordenar" do app Música).
    @ViewBuilder
    private var sortMenu: some View {
        Menu {
            switch mode {
            case .albums:
                Picker("Ordenar álbuns por", selection: $albumSort) {
                    ForEach(AlbumSort.allCases) { Text($0.label).tag($0) }
                }
            case .artists:
                Picker("Ordenar artistas por", selection: $artistSort) {
                    ForEach(ArtistSort.allCases) { Text($0.label).tag($0) }
                }
            case .songs:
                Picker("Ordenar músicas por", selection: $songSort) {
                    ForEach(SongSort.allCases) { Text($0.label).tag($0) }
                }
            case .untagged:
                Picker("Ordenar faixas por", selection: $songSort) {
                    ForEach(SongSort.allCases) { Text($0.label).tag($0) }
                }
            case .versions:
                Text("Em ordem alfabética")
            case .spatial:
                if spatialGrouping == .tracks {
                    Picker("Ordenar faixas por", selection: $songSort) {
                        ForEach(SongSort.allCases) { Text($0.label).tag($0) }
                    }
                } else {
                    Picker("Ordenar grupos por", selection: $albumSort) {
                        ForEach(AlbumSort.allCases) { Text($0.label).tag($0) }
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Ordenar")
    }

    var body: some View {
        if fixedMode == nil {
            NavigationStack {
                content
                    // Título grande do sistema (como o app Música). Antes a barra ficava
                    // escondida e o título era desenhado pela tela, mas sem a barra o iOS 26
                    // não mostrava o "puxar para atualizar": a lista descia e voltava sem atualizar.
                    .navigationBarTitleDisplayMode(.large)
                    .navigationDestination(for: LibraryMode.self) { OfflineLibraryView(fixedMode: $0) }
            }
        } else {
            content
                // Puxar a lista para baixo mostra a busca, como no app Música. Na gaveta da barra de
                // cima: sem isso o iOS 26 põe o campo embaixo, junto do mini player.
                .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: searchPrompt)
                .overlay {
                    if hasNoSearchResults { ContentUnavailableView.search(text: searchText) }
                }
        }
    }

    private var searchPrompt: String {
        switch mode {
        case .albums: return "Buscar em Álbuns"
        case .artists: return "Buscar em Artistas"
        case .songs, .spatial, .untagged: return "Buscar músicas"
        case .versions: return "Buscar em Minhas versões"
        }
    }

    private var hasNoSearchResults: Bool {
        guard !searchText.isEmpty else { return false }
        switch mode {
        case .albums: return filteredAlbums.isEmpty
        case .artists: return filteredArtists.isEmpty
        case .songs: return filteredSongs.isEmpty
        case .untagged: return untaggedTracks.isEmpty
        case .spatial: return filteredSpatial.isEmpty
        case .versions: return VersionsListView.search(offline.versionGroups, query: searchText).isEmpty
        }
    }

    private var content: some View {
        Group {
            if offline.downloadedTracks.isEmpty && !offline.isScanningLocal {
                // Dentro de uma ScrollView para o "puxar para atualizar" funcionar também
                // com a biblioteca vazia (ex.: logo depois de copiar pelo Finder).
                ScrollView {
                    emptyLibraryView
                        .containerRelativeFrame(.vertical)
                }
            } else if fixedMode == nil {
                homeView
            } else {
                switch mode {
                case .albums:
                    albumsGridView
                case .artists:
                    artistsListView
                case .songs:
                    songsListView(filteredSongs)
                case .untagged:
                    untaggedListView
                case .versions:
                    VersionsListView(searchText: searchText)
                case .spatial:
                    if filteredSpatial.isEmpty && searchText.isEmpty {
                        ScrollView {
                            libraryHeader
                            ContentUnavailableView(
                                "Nenhuma faixa multicanal",
                                systemImage: "dot.radiowaves.left.and.right",
                                description: Text("Faixas 5.1, 7.1 e outras com mais de 2 canais aparecem aqui.")
                            )
                            .padding(.top, 40)
                        }
                    } else {
                        switch spatialGrouping {
                        case .albums:
                            groupedSpatialList(spatialAlbumGroups)
                        case .artists:
                            groupedSpatialList(spatialArtistGroups)
                        case .tracks:
                            songsListView(filteredSpatial)
                        }
                    }
                }
            }
        }
        .navigationTitle(fixedMode?.rawValue ?? "Biblioteca")
        .scrollEdgeEffectStyle(.soft, for: .top)
        .trackActionSheets($trackActions)
        .sheet(isPresented: $showBatchEdit) {
            // Só as marcadas que estão visíveis agora (a busca pode esconder algumas).
            BatchEditView(tracks: untaggedTracks.filter { untaggedSelection.contains($0.id) }) {
                untaggedSelection.removeAll()
            }
        }
        .toolbar {
            if fixedMode == nil {
                ToolbarItemGroup(placement: .topBarTrailing) { homeToolbarButtons }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                // Pouco usados: ficam no topo da tela, como no app Música, e não numa aba.
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Ajustes")
                }
            } else if fixedMode != .versions {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // "Sem informações" mostra tudo, com ou sem "Só espaciais": lá o filtro não vale.
                    if mode != .untagged && mode != .spatial { filterMenu }
                    sortMenu
                }
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.audio, .folder],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                Task { await offline.importExternalFiles(urls) }
            }
        }
        .navigationDestination(isPresented: $showWiFiSheet) {
            WiFiUploadSheet()
        }
        .navigationDestination(isPresented: $showOrganizer) {
            LibraryOrganizerView()
        }
        .refreshable {
            await offline.scanDocumentsFolder()
        }
        .onChange(of: listInputKey, initial: true) { _, _ in
            refreshLists()
        }
    }

    // MARK: - Tela inicial

    private var homeView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Erros de download/importação: antes só apareciam na aba Fontes (e só com
                // login), e quem importava pelo app Arquivos nunca via a falha.
                if let error = offline.errorMessage {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.footnote)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            offline.clearError()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Fechar aviso")
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                }
                VStack(spacing: 0) {
                    categoryRow(.albums, icon: "square.stack", count: filteredAlbums.count)
                    categoryRow(.artists, icon: "music.mic", count: filteredArtists.count)
                    categoryRow(.songs, icon: "music.note", count: filteredSongs.count)
                    NavigationLink {
                        PlaylistsView()
                    } label: {
                        categoryLabel("Playlists", icon: "music.note.list")
                    }
                    .buttonStyle(.plain)
                    if !offline.versionGroups.isEmpty {
                        categoryRow(.versions, icon: "square.on.square", count: offline.versionGroups.count)
                    }
                    if offline.untaggedCount > 0 {
                        categoryRow(.untagged, icon: "exclamationmark.circle", count: offline.untaggedCount)
                    }
                    if !offline.hiddenTrackIDs.isEmpty {
                        NavigationLink {
                            HiddenTracksView()
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "eye.slash")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 30)
                                Text("Ocultas")
                                    .font(.title3)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(height: 52)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)

                if !recentAlbums.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Adicionados recentemente")
                            .font(.title3.bold())
                        Spacer()
                        if onlySpatial {
                            Text("Só espaciais")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, 16) // alinhado às capas
                    .padding(.top, 24)
                    .padding(.bottom, 10)

                    LazyVGrid(columns: albumColumns, spacing: 20) {
                        ForEach(recentAlbums) { albumTile($0) }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 24)
        }
    }

    /// Filtros e adicionar músicas, na barra de cima da tela inicial
    /// (no iOS 26 o sistema junta os dois numa cápsula de vidro).
    @ViewBuilder
    private var homeToolbarButtons: some View {
        filterMenu
        Menu {
            addMenuContent
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Adicionar músicas")
    }

    private var filterMenu: some View {
        Menu {
            Toggle(isOn: $onlySpatial) {
                Label("Só espaciais", systemImage: "dot.radiowaves.left.and.right")
            }
            Toggle(isOn: $showFileNames) {
                Label("Mostrar nome do arquivo", systemImage: "doc.text")
            }
        } label: {
            Image(systemName: onlySpatial ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        .accessibilityLabel("Filtros")
    }

    @ViewBuilder
    private var addMenuContent: some View {
        Button {
            showWiFiSheet = true
        } label: {
            Label("Enviar do Computador (Wi-Fi)", systemImage: "wifi")
        }
        Button {
            showFileImporter = true
        } label: {
            Label("Importar do app Arquivos", systemImage: "folder.badge.plus")
        }
        Divider()
        Button {
            showOrganizer = true
        } label: {
            Label("Organizar biblioteca", systemImage: "square.stack.3d.down.right")
        }
        Button {
            Task { await offline.scanDocumentsFolder() }
        } label: {
            Label("Reescanear pasta local (Finder)", systemImage: "arrow.clockwise")
        }
    }

    /// Linha de categoria monocromática, sem contagem (como a Biblioteca do app Música).
    private func categoryRow(_ m: LibraryMode, icon: String, count: Int) -> some View {
        NavigationLink(value: m) { categoryLabel(m.rawValue, icon: icon) }
            .buttonStyle(.plain)
    }

    private func categoryLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.primary)
                .frame(width: 30)
            Text(title)
                .font(.title3)
                .foregroundStyle(.primary)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .frame(height: 52)
        .contentShape(Rectangle())
        // Divider num VStack: solto no overlay de um HStack ele herdava o eixo da linha
        // e virava um traço vertical no meio da lista.
        .overlay(alignment: .bottom) {
            VStack(spacing: 0) { Divider() }
                .padding(.leading, 44)
        }
    }

    /// Sem a fileira de chips: as categorias são abertas da tela inicial. Fica só o
    /// agrupamento dos Espaciais (modo antigo, mantido por compatibilidade).
    @ViewBuilder
    private var libraryHeader: some View {
        if mode == .spatial && !filteredSpatial.isEmpty {
            Picker("Agrupar", selection: $spatialGrouping) {
                ForEach(SpatialGrouping.allCases) { g in
                    Text(g.rawValue).tag(g)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    /// O cabeçalho como primeira linha de uma List (sem fundo, borda ou separador).
    private var libraryHeaderRow: some View {
        libraryHeader
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    private var emptyLibraryView: some View {
        ContentUnavailableView {
            Label("Sua biblioteca está vazia", systemImage: "music.note.house")
        } description: {
            Text("Baixe músicas na aba Fontes, envie pelo Wi-Fi do seu computador ou arraste arquivos pelo Finder (USB).")
        } actions: {
            HStack(spacing: 12) {
                Button {
                    showWiFiSheet = true
                } label: {
                    Label("Enviar via Wi-Fi", systemImage: "wifi")
                        .foregroundStyle(Color(.systemBackground))
                }
                .buttonStyle(.borderedProminent)

                Button {
                    showFileImporter = true
                } label: {
                    Label("Arquivos", systemImage: "folder")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var albumsGridView: some View {
        ScrollView {
            libraryHeader
            LazyVGrid(columns: albumColumns, spacing: 20) {
                ForEach(filteredAlbums) { albumTile($0) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    private func albumTile(_ album: AlbumGroup) -> some View {
        NavigationLink(destination: AlbumDetailView(album: album)
            .navigationTransition(.zoom(sourceID: album.id, in: albumZoom))) {
            VStack(alignment: .leading, spacing: 6) {
                ArtworkView(
                    filename: album.artworkFilename,
                    size: .medium,
                    cornerRadius: 10,
                    symbolName: "square.stack.fill"
                )
                .aspectRatio(1, contentMode: .fit)
                .matchedTransitionSource(id: album.id, in: albumZoom)
                // O fundo da página já fica pronto: calculado durante o zoom, a tela era refeita no meio dele.
                .task { _ = await offline.loadAlbumTint(for: album.artworkFilename) }
                .overlay(alignment: .bottomTrailing) {
                    if let badge = OctoFormat.albumBadge(for: album) {
                        ArtworkFormatBadge(text: badge)
                    }
                }
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)

                Text(album.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(album.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    private var artistsListView: some View {
        List {
            libraryHeaderRow
            ForEach(filteredArtists) { artist in
                NavigationLink(destination: ArtistDetailView(artist: artist)) {
                    HStack(spacing: 14) {
                        ArtworkView(
                            filename: artist.artworkFilename,
                            size: .thumb,
                            cornerRadius: 24,
                            symbolName: "person.fill"
                        )
                        .frame(width: 48, height: 48)
                        .clipShape(Circle())

                        VStack(alignment: .leading, spacing: 2) {
                            Text(artist.name)
                                .font(.body.weight(.semibold))
                                .lineLimit(1)
                            Text("\(Plural.count(artist.albums.count, "álbum", "álbuns")) • \(Plural.count(artist.tracks.count, "música", "músicas"))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .listStyle(.plain)
    }

    private struct SpatialGroup: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let tracks: [DriveItem]
    }

    private static func trackOrder(_ a: DriveItem, _ b: DriveItem) -> Bool {
        if a.displayAlbum != b.displayAlbum {
            return a.displayAlbum.localizedStandardCompare(b.displayAlbum) == .orderedAscending
        }
        return LibraryGrouping.trackOrder(a, b)
    }

    private func makeSpatialAlbumGroups(from spatial: [DriveItem]) -> [SpatialGroup] {
        // Mesmo agrupamento da biblioteca (artista do álbum), senão "feat." separava o álbum aqui também.
        let grouped = Dictionary(grouping: spatial) { offline.albumID(for: $0) }
        return grouped.map { key, tracks in
            let first = tracks[0]
            let badge = tracks.compactMap(\.channelBadge).first ?? ""
            return SpatialGroup(
                id: key,
                title: first.displayAlbum,
                subtitle: "\(offline.albumArtist(for: first)) · \(badge) · \(Plural.count(tracks.count, "música", "músicas"))",
                tracks: tracks.sorted(by: Self.trackOrder)
            )
        }
        .sorted { a, b in
            switch albumSort {
            case .title:
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case .artist:
                if a.subtitle != b.subtitle { return a.subtitle.localizedStandardCompare(b.subtitle) == .orderedAscending }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case .recent:
                return LibrarySorting.latest(a.tracks) > LibrarySorting.latest(b.tracks)
            }
        }
    }

    private func makeSpatialArtistGroups(from spatial: [DriveItem]) -> [SpatialGroup] {
        let grouped = Dictionary(grouping: spatial) { LibraryGrouping.normalize(offline.albumArtist(for: $0)) }
        return grouped.map { key, tracks in
            let albums = Set(tracks.map(\.displayAlbum)).count
            let artist = offline.albumArtist(for: tracks[0])
            return SpatialGroup(
                id: key,
                title: artist,
                subtitle: "\(Plural.count(albums, "álbum", "álbuns")) · \(Plural.count(tracks.count, "música", "músicas"))",
                tracks: tracks.sorted(by: Self.trackOrder)
            )
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func groupedSpatialList(_ groups: [SpatialGroup]) -> some View {
        List {
            Section { libraryHeaderRow }
            ForEach(groups) { group in
                Section {
                    ForEach(group.tracks) { track in
                        songRow(track, queue: group.tracks)
                            .contextMenu {
                                TrackContextMenu(track: track, actions: $trackActions)
                            }
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.title)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(group.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await player.play(track: group.tracks[0], in: group.tracks) }
                        } label: {
                            Image(systemName: "play.circle.fill")
                                .font(.title2)
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Tocar \(group.title)")
                    }
                    .textCase(nil)
                    .padding(.vertical, 4)
                }
            }
        }
        .listStyle(.plain)
    }

    /// Faixas sem artista/álbum: marcar várias e editar juntas.
    private var untaggedListView: some View {
        let tracks = untaggedTracks
        let allSelected = !tracks.isEmpty && tracks.allSatisfy { untaggedSelection.contains($0.id) }
        return List {
            libraryHeaderRow
            if tracks.isEmpty {
                // Com busca, quem avisa é o "Nenhum resultado" da tela.
                if searchText.isEmpty {
                    ContentUnavailableView(
                        "Tudo organizado",
                        systemImage: "checkmark.seal",
                        description: Text("Nenhuma faixa sem artista ou álbum.")
                    )
                    .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(tracks) { track in
                        let isOn = untaggedSelection.contains(track.id)
                        Button {
                            if isOn { untaggedSelection.remove(track.id) } else { untaggedSelection.insert(track.id) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.name)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(Self.missingSummary(track))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                } header: {
                    HStack {
                        Text("\(Plural.count(tracks.count, "música", "músicas")) sem artista ou álbum")
                            .textCase(nil)
                        Spacer()
                        Button(allSelected ? "Desmarcar todas" : "Marcar todas") {
                            if allSelected {
                                untaggedSelection.subtract(tracks.map(\.id))
                            } else {
                                untaggedSelection.formUnion(tracks.map(\.id))
                            }
                        }
                        .textCase(nil)
                        .font(.subheadline.weight(.semibold))
                    }
                }
            }
        }
        .listStyle(.plain)
        // Faixa arrumada (ou apagada) sai da seleção também. Escondida pela busca, continua marcada.
        .onChange(of: offline.libraryRevision) { _, _ in
            untaggedSelection.formIntersection(offline.libraryTracks.filter(offline.needsInfo).map(\.id))
        }
        .safeAreaInset(edge: .bottom) {
            let count = tracks.filter { untaggedSelection.contains($0.id) }.count
            if count > 0 {
                Button {
                    showBatchEdit = true
                } label: {
                    Label(count == 1 ? "Editar 1 música" : "Editar \(count) músicas", systemImage: "pencil")
                        .font(.headline)
                        .foregroundStyle(Color(.systemBackground))
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
        }
    }

    private static func missingSummary(_ t: DriveItem) -> String {
        let blank = { (s: String?) in (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var missing: [String] = []
        if blank(t.metaArtist) { missing.append("sem artista") }
        if blank(t.metaAlbum) { missing.append("sem álbum") }
        let folder = t.localRelativePath.map { ($0 as NSString).deletingLastPathComponent } ?? ""
        return ([t.formatBadge] + missing + (folder.isEmpty ? [] : [folder])).joined(separator: " · ")
    }

    private func songsListView(_ songs: [DriveItem]) -> some View {
        List {
            libraryHeaderRow
            ForEach(songs) { track in
                songRow(track, queue: songs)
                    .confirmDeleteTrack($pendingDelete, for: track)
                    .contextMenu {
                        TrackContextMenu(track: track, actions: $trackActions, onDelete: { pendingDelete = track })
                    }
                    .swipeActions(edge: .trailing) {
                        // Sem role .destructive: ele tira a linha da lista na hora, mas a faixa só sai dos
                        // dados depois da confirmação; a lista fica fora de sincronia e o app pode fechar.
                        Button {
                            pendingDelete = track
                        } label: {
                            Label("Apagar", systemImage: "trash")
                        }
                        .tint(.red)
                        Button {
                            offline.hide([track])
                        } label: {
                            Label("Ocultar", systemImage: "eye.slash")
                        }
                        .tint(.gray)
                    }
            }
        }
        .listStyle(.plain)
    }

    private func songRow(_ track: DriveItem, queue: [DriveItem]) -> some View {
        let isCurrent = player.currentTrack?.id == track.id
        return Button {
            Task { await player.play(track: track, in: queue) }
        } label: {
            HStack(spacing: 12) {
                ArtworkView(filename: track.artworkFilename, size: .thumb, cornerRadius: 8)
                    .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 2) {
                    Text(showFileNames ? track.name : track.displayTitle)
                        .font(.body.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                        .lineLimit(1)
                        // A versão fica no fim do nome ("[v12]", "[AoVivo3D]"): corta no meio.
                        .truncationMode(.middle)

                    Text("\(track.displayArtist) • \(track.displayAlbum)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let twin = offline.twinLabel(for: track) {
                        TwinLabelText(track: track, text: twin)
                    }
                }

                Spacer()

                if let badge = track.channelBadge {
                    Text(badge)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text(track.formatBadge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// O que diferencia esta faixa de outra com as mesmas tags. Ícone junto do texto: o `Label` dentro de
/// lista reserva a coluna larga dos ícones e empurrava também a linha divisória.
private struct TwinLabelText: View {
    let track: DriveItem
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "square.on.square")
                .imageScale(.small)
            Text(shown)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    /// Os canais já estão no selo ao lado: "M4A · 7.1" vira "M4A".
    private var shown: String {
        guard let badge = track.channelBadge, text.hasPrefix("\(track.formatBadge) · \(badge)") else { return text }
        return track.formatBadge + text.dropFirst("\(track.formatBadge) · \(badge)".count)
    }
}

struct AlbumDetailView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    @Environment(Surround714Player.self) private var surround714
    /// Álbum recebido na navegação (cópia congelada).
    private let initialAlbum: AlbumGroup
    @State private var trackIDs: Set<String>
    @State private var showAlbumEditor = false
    @State private var trackActions = TrackActionState()
    @State private var pendingDelete: DriveItem?
    @State private var confirmRemoveFromAlbum = false
    @AppStorage("libraryShowFileNames") private var showFileNames = false
    @Environment(\.dismiss) private var dismiss

    /// "Editar": escolher várias faixas e agir sobre elas de uma vez.
    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    @State private var batchAction: BatchAction?
    @State private var confirmDelete = false
    @State private var deleteRequest: DeleteRequest?
    @State private var backdrop = AlbumPageBackdrop()

    private enum BatchAction: String, Identifiable {
        case extract, move, versions, edit
        var id: String { rawValue }
    }

    init(album: AlbumGroup) {
        self.initialAlbum = album
        _trackIDs = State(initialValue: Set(album.tracks.map(\.id)))
    }

    /// Versão atual do álbum na biblioteca: apagar uma faixa aqui some da lista na hora
    /// (antes a tela mostrava a cópia antiga e a faixa apagada continuava tocável).
    /// Se o álbum foi renomeado, o id muda: reencontra pelas faixas.
    private var liveAlbum: AlbumGroup {
        let live = offline.albums.first { $0.id == initialAlbum.id }
            ?? offline.albums.first { album in album.tracks.contains { trackIDs.contains($0.id) } }
        return live ?? AlbumGroup(id: initialAlbum.id, title: initialAlbum.title, artist: initialAlbum.artist, artworkFilename: initialAlbum.artworkFilename, tracks: [])
    }

    var body: some View {
        let album = liveAlbum
        List {
            Section {
                VStack(spacing: 12) {
                    AlbumHeaderCover(backdrop: backdrop, filename: album.artworkFilename, isSelecting: isSelecting)

                    VStack(spacing: 2) {
                        Text(album.title)
                            .font(.title2.weight(.bold))
                            .multilineTextAlignment(.center)
                        Text(album.artist)
                            .font(.title3)
                            .foregroundStyle(Color.primary.opacity(0.78))
                        if let meta = Self.metaLine(album) {
                            Text(meta)
                                .font(.footnote)
                                .foregroundStyle(Color.primary.opacity(0.7))
                                .padding(.top, 2)
                        }
                    }
                    .foregroundStyle(.primary)

                    AlbumHeaderActions(isEmpty: album.tracks.isEmpty) {
                        Task { await player.playInOrder(list: album.tracks) }
                    } onShuffle: {
                        Task { await player.playShuffled(list: album.tracks) }
                    } menuItems: {
                        editMenuItems
                    }
                    .padding(.top, 6)
                    .disabled(isSelecting)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)
                .albumPageHeader(backdrop)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            Section {
                ForEach(Array(album.tracks.enumerated()), id: \.element.id) { idx, track in
                    let isCurrent714 = surround714.isFrontmost && surround714.current?.base.id == track.id
                    let isCurrent = isCurrent714 || (!surround714.isFrontmost && player.currentTrack?.id == track.id)
                    let isTrackPlaying = isCurrent714 ? surround714.isPlaying : player.isPlaying
                    let isChosen = selection.contains(track.id)
                    Button {
                        if isSelecting {
                            if isChosen { selection.remove(track.id) } else { selection.insert(track.id) }
                        } else {
                            Task { await player.play(track: track, in: album.tracks) }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Group {
                                if isSelecting {
                                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(isChosen ? Color.accentColor : Color.secondary)
                                        .contentTransition(.symbolEffect(.replace))
                                } else if isCurrent && isTrackPlaying {
                                    Image(systemName: "waveform")
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .symbolEffect(.variableColor.iterative)
                                } else {
                                    Text("\(track.trackNumber ?? (idx + 1))")
                                        .font(.body.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 26, alignment: .center)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(showFileNames ? track.name : track.displayTitle)
                                    .font(.body.weight(isCurrent ? .semibold : .regular))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                if let twin = offline.twinLabel(for: track) {
                                    TwinLabelText(track: track, text: twin)
                                }
                            }

                            Spacer()

                            if let badge = track.channelBadge {
                                Text(badge)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.4), lineWidth: 1))
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .confirmDeleteTrack($pendingDelete, for: track) { deleted in
                        trackIDs.remove(deleted.id)
                        if trackIDs.isEmpty { dismiss() }
                    }
                    .contextMenu {
                        TrackContextMenu(track: track, actions: $trackActions, onHide: { hideTrack(track) }, onDelete: { pendingDelete = track })
                    }
                    .swipeActions(edge: .trailing) {
                        if !isSelecting {
                            // Sem role .destructive: ele tira a linha da lista na hora, mas a faixa só sai dos
                            // dados depois da confirmação; a lista fica fora de sincronia e o app pode fechar.
                            Button {
                                pendingDelete = track
                            } label: {
                                Label("Apagar", systemImage: "trash")
                            }
                            .tint(.red)
                            Button {
                                hideTrack(track)
                            } label: {
                                Label("Ocultar", systemImage: "eye.slash")
                            }
                            .tint(.gray)
                        }
                    }
                    .listRowBackground(isChosen ? Color.accentColor.opacity(0.10) : Color.clear)
                }
            }
            .listSectionSeparator(.hidden, edges: .top)

            Text(AlbumFooterFormatter.format(trackCount: album.tracks.count, durations: album.tracks.map(\.durationSeconds)))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 6)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .albumPageBackground(backdrop, filename: album.artworkFilename, offline: offline)
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(isSelecting ? selectionTitle : (backdrop.isHeaderAway ? album.title : ""))
        .albumBackButton(isHidden: isSelecting || !backdrop.isHeaderAway, allowsSwipe: !isSelecting)
        .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    let all = Set(album.tracks.map(\.id))
                    Button(selection == all ? "Nenhuma" : "Todas") {
                        withAnimation(.snappy) { selection = selection == all ? [] : all }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("OK") { endSelection() }
                        .fontWeight(.semibold)
                }
            } else if backdrop.isHeaderAway {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { editMenuItems } label: {
                        Label("Mais", systemImage: "ellipsis")
                    }
                    .disabled(liveAlbum.tracks.isEmpty)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                batchBar(album: album)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(item: $batchAction) { action in
            let chosen = album.tracks.filter { selection.contains($0.id) }
            switch action {
            case .extract:
                ExtractAlbumView(
                    tracks: chosen, albumTitle: album.title, albumArtist: album.artist,
                    artworkFilename: album.artworkFilename,
                    existingTitles: offline.albums.filter { $0.artist == album.artist }.map(\.title)
                ) { tracksLeft(chosen) }
            case .move:
                MoveToAlbumView(tracks: chosen, currentAlbumID: album.baseID) { tracksLeft(chosen) }
            case .versions:
                VersionGroupComposerView(initialTracks: chosen) { endSelection() }
            case .edit:
                BatchEditView(tracks: chosen) { afterBatchEdit() }
            }
        }
        .sheet(isPresented: $showAlbumEditor) {
            AlbumEditView(album: liveAlbum)
        }
        .deleteWithCode($deleteRequest) {
            // Pelos ids: a esta altura as faixas já saíram da lista do álbum.
            trackIDs.subtract(selection)
            endSelection()
            if trackIDs.isEmpty { dismiss() }
        }
        .trackActionSheets($trackActions)
    }

    /// O mesmo menu no cabeçalho e, depois de rolar, na barra de cima.
    @ViewBuilder
    private var editMenuItems: some View {
        Button {
            withAnimation(.snappy) { isSelecting = true }
        } label: {
            Label("Selecionar músicas", systemImage: "checkmark.circle")
        }
        SelectVersionMenu(tracks: liveAlbum.tracks) { ids in
            withAnimation(.snappy) {
                selection = ids
                isSelecting = true
            }
        }
        Button {
            showAlbumEditor = true
        } label: {
            Label("Nome e capa do álbum…", systemImage: "square.and.pencil")
        }
        let album = liveAlbum
        AddToPlaylistButton(tracks: album.tracks, actions: $trackActions, title: "Adicionar álbum à playlist…")
        Button {
            trackActions.upload = album.tracks
        } label: {
            Label("Enviar álbum para o Drive…", systemImage: "icloud.and.arrow.up")
        }
        if album.part != nil {
            Button { setSeparateAtmos(false, for: album) } label: {
                Label("Juntar Atmos e outros formatos", systemImage: "square.stack")
            }
        } else if album.mixesAtmos, album.title != DriveItem.noAlbumTitle {
            Button { setSeparateAtmos(true, for: album) } label: {
                Label("Separar Atmos em outro álbum", systemImage: "square.split.2x1")
            }
        }
    }

    /// A tela passa a acompanhar só as faixas que ficaram nela (ou todas, ao juntar).
    private func setSeparateAtmos(_ separate: Bool, for album: AlbumGroup) {
        offline.setSeparateAtmos(separate, for: album)
        trackIDs = Set(liveAlbum.tracks.map(\.id))
    }

    private var selectionTitle: String {
        selection.isEmpty ? "Escolha as faixas" : "\(selection.count) selecionada\(selection.count == 1 ? "" : "s")"
    }

    private func endSelection() {
        withAnimation(.snappy) {
            isSelecting = false
            selection = []
        }
    }

    /// Ocultar pelo menu ou pelo deslizar: a tela fecha se era a última faixa (antes, pelo
    /// menu, ficava uma tela de álbum vazia).
    private func hideTrack(_ track: DriveItem) {
        offline.hide([track])
        tracksLeft([track])
    }

    /// Faixas que saíram do álbum (mudaram de álbum, foram tiradas ou apagadas).
    private func tracksLeft(_ tracks: [DriveItem]) {
        trackIDs.subtract(tracks.map(\.id))
        endSelection()
        if trackIDs.isEmpty { dismiss() }
    }

    /// A edição em lote pode ter mudado o álbum de algumas: segue com as que ficaram.
    private func afterBatchEdit() {
        if let same = offline.albums.first(where: { $0.id == initialAlbum.id }) {
            trackIDs = Set(same.tracks.map(\.id))
        }
        endSelection()
    }

    /// Barra de ações da seleção (em cima da barra de abas, que some enquanto escolhe).
    private func batchBar(album: AlbumGroup) -> some View {
        let empty = selection.isEmpty
        return HStack(spacing: 0) {
            batchButton("Extrair", icon: "square.stack.3d.up", disabled: empty || album.title == DriveItem.noAlbumTitle) {
                batchAction = .extract
            }
            // Playlist, mudar e tirar num botão só: com o Extrair, sete não cabiam na barra.
            Menu {
                AddToPlaylistButton(
                    tracks: album.tracks.filter { selection.contains($0.id) },
                    actions: $trackActions,
                    onAdded: { endSelection() }
                )
                Button { batchAction = .move } label: {
                    Label("Mudar para outro álbum…", systemImage: "rectangle.stack.badge.plus")
                }
                Button { confirmRemoveFromAlbum = true } label: {
                    Label("Tirar do álbum…", systemImage: "rectangle.stack.badge.minus")
                }
                .disabled(album.title == DriveItem.noAlbumTitle)
            } label: {
                BatchBarLabel(title: "Organizar", icon: "rectangle.stack")
            }
            .buttonStyle(.plain)
            .disabled(empty)
            .opacity(empty ? 0.4 : 1)
            .confirmationDialog(
                "Tirar \(Plural.count(selection.count, "música", "músicas")) do álbum?",
                isPresented: $confirmRemoveFromAlbum,
                titleVisibility: .visible
            ) {
                Button("Tirar do álbum", role: .destructive) {
                    let chosen = album.tracks.filter { selection.contains($0.id) }
                    // Sem álbum, sem artista do álbum e sem número: não fica resto do álbum antigo.
                    let edits = TrackEdits(album: TrackEdits.noAlbum, albumArtist: TrackEdits.noAlbum, trackNumber: TrackEdits.noNumber)
                    offline.applyEdits(edits, to: Set(chosen.map(\.id)))
                    tracksLeft(chosen)
                }
            } message: {
                Text("Os arquivos continuam no iPhone e aparecem em Músicas. Para voltar, use Mudar álbum ou Restaurar informações do arquivo.")
            }
            batchButton("Versões", icon: "square.on.square", disabled: empty) {
                batchAction = .versions
            }
            batchButton("Ocultar", icon: "eye.slash", disabled: empty) {
                let chosen = album.tracks.filter { selection.contains($0.id) }
                offline.hide(chosen)
                tracksLeft(chosen)
            }
            batchButton("Informações", icon: "pencil", disabled: empty) {
                batchAction = .edit
            }
            batchButton("Apagar", icon: "trash", role: .destructive, disabled: empty) {
                // Uma pede só confirmação; várias, o código (a mesma regra em todo o app).
                if selection.count > 1 {
                    let chosen = album.tracks.filter { selection.contains($0.id) }
                    deleteRequest = DeleteRequest(copies: offline.copies(of: chosen))
                } else {
                    confirmDelete = true
                }
            }
            .confirmDelete("Apagar esta música do iPhone?", isPresented: $confirmDelete) {
                let chosen = album.tracks.filter { selection.contains($0.id) }
                offline.delete(chosen)
                tracksLeft(chosen)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .octoGlass(in: Capsule(), interactive: true)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func batchButton(
        _ title: String, icon: String, role: ButtonRole? = nil, disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            BatchBarLabel(title: title, icon: icon, isDestructive: role == .destructive)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }

    /// "Atmos · 7.1" (formatos presentes no álbum).
    private static func metaLine(_ album: AlbumGroup) -> String? {
        var parts: [String] = []
        if album.tracks.contains(where: { $0.isAtmos == true }) { parts.append("Atmos") }
        for b in album.tracks.compactMap(\.channelBadge) where !parts.contains(b) && b != "Atmos" {
            parts.append(b)
        }
        return parts.isEmpty ? nil : parts.prefix(3).joined(separator: " · ")
    }
}

struct ArtistDetailView: View {
    /// Zoom da capa para a página do álbum (e de volta, puxando para baixo).
    @Namespace private var albumZoom
    @Environment(OfflineManager.self) private var offline
    @State private var trackActions = TrackActionState()
    @AppStorage("libraryShowFileNames") private var showFileNames = false
    @Environment(AudioPlayerManager.self) private var player
    private let initialArtist: ArtistGroup

    init(artist: ArtistGroup) {
        self.initialArtist = artist
    }

    /// Versão atual do artista na biblioteca (reflete faixas apagadas/adicionadas).
    private var liveArtist: ArtistGroup {
        offline.artists.first { $0.id == initialArtist.id }
            ?? ArtistGroup(name: initialArtist.name, albums: [], tracks: [], artworkFilename: initialArtist.artworkFilename)
    }

    var body: some View {
        let artist = liveArtist
        List {
            if !artist.albums.isEmpty {
                Section("Álbuns") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(artist.albums) { album in
                                NavigationLink(destination: AlbumDetailView(album: album)
                                    .navigationTransition(.zoom(sourceID: album.id, in: albumZoom))) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ArtworkView(
                                            filename: album.artworkFilename,
                                            size: .medium,
                                            cornerRadius: 10
                                        )
                                        .frame(width: 136, height: 136)
                                        .matchedTransitionSource(id: album.id, in: albumZoom)
                                        Text(album.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .frame(width: 136, alignment: .leading)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
            }

            Section("Músicas") {
                ForEach(artist.tracks) { track in
                    let isCurrent = player.currentTrack?.id == track.id
                    Button {
                        Task { await player.play(track: track, in: artist.tracks) }
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(filename: track.artworkFilename, size: .thumb, cornerRadius: 6)
                                .frame(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(showFileNames ? track.name : track.displayTitle)
                                    .font(.body.weight(isCurrent ? .semibold : .regular))
                                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                                    .lineLimit(1)
                                Text(track.displayAlbum)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if let twin = offline.twinLabel(for: track) {
                                    TwinLabelText(track: track, text: twin)
                                }
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        TrackContextMenu(track: track, actions: $trackActions)
                    }
                }
            }
        }
        .trackActionSheets($trackActions)
        .navigationTitle(artist.name)
    }
}

struct WiFiUploadSheet: View {
    /// O servidor foi ligado ao abrir esta tela (e não antes, em Fontes).
    @State private var startedHere = false
    @State private var copiedURL = false
    @Environment(WiFiUploadServer.self) private var wifiServer
    @Environment(OfflineManager.self) private var offline

    var body: some View {
        Group {
            Form {
                Section {
                    if wifiServer.isRunning, let url = wifiServer.serverURL {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Servidor Wi-Fi Ativo", systemImage: "wifi")
                                .font(.headline)
                                .foregroundStyle(.green)

                            Text("Abra este endereço no navegador do seu Mac ou PC (na mesma rede Wi-Fi) e arraste suas músicas:")
                                .font(.footnote)
                                .foregroundStyle(.secondary)

                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("Código para o navegador:")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                Text(wifiServer.pin)
                                    .font(.system(.title3, design: .monospaced).weight(.bold))
                                    .foregroundStyle(Color.accentColor)
                            }

                            HStack {
                                Text(url)
                                    .font(.body.monospaced().weight(.semibold))
                                    .textSelection(.enabled)
                                Spacer()
                                Button {
                                    UIPasteboard.general.string = url
                                    // Confirmação: o ícone vira ✓ por 1,5 s, com toque leve.
                                    withAnimation { copiedURL = true }
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.5))
                                        withAnimation { copiedURL = false }
                                    }
                                } label: {
                                    Label(copiedURL ? "Copiado" : "Copiar", systemImage: copiedURL ? "checkmark" : "doc.on.doc")
                                        .labelStyle(.iconOnly)
                                        .contentTransition(.symbolEffect(.replace))
                                }
                                .buttonStyle(.bordered)
                                .sensoryFeedback(.success, trigger: copiedURL) { _, new in new }
                            }
                            .padding(.top, 4)

                            if wifiServer.uploadedCount > 0 {
                                Text("Recebidos agora: \(Plural.count(wifiServer.uploadedCount, "arquivo", "arquivos"))")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.vertical, 4)

                        Button("Parar servidor Wi-Fi", role: .destructive) {
                            wifiServer.stop()
                        }
                    } else {
                        Button {
                            wifiServer.start(offlineManager: offline)
                        } label: {
                            Label("Iniciar Servidor Wi-Fi", systemImage: "antenna.radiowaves.left.and.right")
                                .fontWeight(.semibold)
                        }
                    }

                    if let err = wifiServer.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Via Navegador (Wi-Fi)")
                } footer: {
                    Text("Mantenha esta tela aberta enquanto envia arquivos grandes (FLAC/ALAC 7.1).")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Conecte o iPhone no Mac pelo cabo USB.")
                        Text("2. Abra o Finder → clique no seu iPhone → aba Arquivos → Octo.")
                        Text("3. Arraste suas pastas ou músicas (FLAC, ALAC, WAV, M4A) direto para lá.")
                        Text("4. Puxe a Biblioteca para baixo para atualizar.")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                } header: {
                    Text("Via Cabo USB (Finder / Arquivos)")
                }
            }
            .navigationTitle("Enviar do computador")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if !wifiServer.isRunning {
                    wifiServer.start(offlineManager: offline)
                    startedHere = true
                }
            }
            .onDisappear {
                // Só desliga se foi esta tela que ligou: quem ligou a chave em Fontes
                // perdia o servidor ao passar por aqui.
                if startedHere { wifiServer.stop() }
            }
        }
    }
}

private struct ConfirmDeleteTrack: ViewModifier {
    @Environment(OfflineManager.self) private var offline
    @Binding var pending: DriveItem?
    let track: DriveItem
    var onDeleted: (DriveItem) -> Void

    func body(content: Content) -> some View {
        content.confirmDelete("Apagar “\(track.displayTitle)” do iPhone?", isPresented: $pending.isRow(track)) {
            offline.delete(track)
            onDeleted(track)
        }
    }
}

extension View {
    /// Deslizar para apagar pede confirmação, como o apagar em lote (antes apagava na hora).
    /// Vai em cada linha, não na lista: ver `confirmDelete`.
    func confirmDeleteTrack(
        _ pending: Binding<DriveItem?>, for track: DriveItem,
        onDeleted: @escaping (DriveItem) -> Void = { _ in }
    ) -> some View {
        modifier(ConfirmDeleteTrack(pending: pending, track: track, onDeleted: onDeleted))
    }

    /// No iOS 26 a confirmação é um balão que aponta para a view em que está presa. Presa na lista
    /// inteira, aparecia no meio da tela, longe da música: prender na linha ou no botão tocado.
    func confirmDelete(
        _ title: String,
        message: String = "O arquivo sai do iPhone. No Drive nada muda.",
        isPresented: Binding<Bool>,
        action: @escaping () -> Void
    ) -> some View {
        confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible) {
            Button("Apagar", role: .destructive, action: action)
        } message: {
            Text(message)
        }
    }
}

extension Binding {
    /// Ligado só na linha do item que espera confirmação. Fechar uma linha não mexe na de outra.
    @MainActor
    func isRow<Item: Identifiable>(_ item: Item) -> Binding<Bool> where Value == Item? {
        Binding<Bool>(
            get: { wrappedValue?.id == item.id },
            set: { if !$0, wrappedValue?.id == item.id { wrappedValue = nil } }
        )
    }
}

/// Estado das folhas de ação por faixa (edição, detalhes, comparação e versões).
struct TrackActionState {
    var editing: DriveItem?
    var details: DriveItem?
    var compare: DriveItem?
    /// Música sem outras versões ainda: escolher com qual juntar.
    var version: DriveItem?
    /// Música com versões: mostra todas.
    var versions: VersionGroupRef?
    /// Músicas para enviar ao Drive, à espera da confirmação.
    var upload: [DriveItem]?
    /// Músicas para pôr numa playlist: abre a escolha de qual.
    var playlist: PlaylistRequest?
}

fileprivate struct TrackActionSheets: ViewModifier {
    @Binding var actions: TrackActionState

    func body(content: Content) -> some View {
        content
            .sheet(item: $actions.editing) { track in
                TrackEditView(track: track)
            }
            .sheet(item: $actions.details) { track in
                TrackDetailsSheet(track: track)
            }
            .sheet(item: $actions.compare) { track in
                CompareFlowView(first: track)
            }
            .sheet(item: $actions.version) { track in
                VersionGroupComposerView(initialTracks: [track])
            }
            .sheet(item: $actions.versions) { ref in
                VersionsSheet(groupID: ref.id)
            }
            .sheet(item: $actions.playlist) { request in
                AddToPlaylistView(tracks: request.tracks, onAdded: request.onAdded)
            }
            .driveUploadPrompt($actions.upload)
    }
}

extension View {
    /// Folhas de edição, detalhes, comparação e versões compartilhadas pelas listas da biblioteca e do Estúdio.
    func trackActionSheets(_ actions: Binding<TrackActionState>) -> some View {
        modifier(TrackActionSheets(actions: actions))
    }
}

/// Menu de contexto compartilhado pelas faixas da biblioteca.
struct TrackContextMenu: View {
    @Environment(OfflineManager.self) private var offline
    let track: DriveItem
    @Binding var actions: TrackActionState
    var onHide: (() -> Void)? = nil
    /// Pede a confirmação na linha. nil = a lista não apaga.
    var onDelete: (() -> Void)? = nil
    /// Só na tela de uma playlist: tira dela, sem apagar o arquivo.
    var onRemoveFromPlaylist: (() -> Void)? = nil

    var body: some View {
        QueueContextMenu(track: track)
        AddToPlaylistButton(tracks: [track], actions: $actions)
        if let onRemoveFromPlaylist {
            Button(action: onRemoveFromPlaylist) {
                Label("Tirar da playlist", systemImage: "text.badge.minus")
            }
        }
        Button {
            actions.details = track
        } label: {
            Label("Ver detalhes", systemImage: "info.circle")
        }
        Button {
            actions.compare = track
        } label: {
            Label("Comparar com…", systemImage: "arrow.left.arrow.right")
        }
        VersionsMenuButton(track: track, actions: $actions)
        Button {
            actions.upload = [track]
        } label: {
            Label("Enviar para o Drive…", systemImage: "icloud.and.arrow.up")
        }
        Button {
            if let onHide {
                onHide()
            } else {
                offline.hide([track])
            }
        } label: {
            Label("Ocultar da biblioteca", systemImage: "eye.slash")
        }
        Button {
            actions.editing = track
        } label: {
            Label("Editar informações", systemImage: "pencil")
        }
        if let onDelete { StudioDeleteButton(action: onDelete) }
    }
}

/// Músicas ocultas: continuam no iPhone, só não aparecem na Biblioteca.
struct HiddenTracksView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    @State private var pendingDelete: DriveItem?

    var body: some View {
        let tracks = offline.hiddenTracks
        List {
            Section {
                ForEach(tracks) { track in
                    LibraryTrackRow(track: track, subtitle: "\(track.displayArtist) · \(track.displayAlbum)")
                        .confirmDeleteTrack($pendingDelete, for: track)
                        .swipeActions(edge: .trailing) {
                            Button {
                                offline.unhide([track])
                            } label: {
                                Label("Mostrar", systemImage: "eye")
                            }
                            .tint(.accentColor)
                            // Sem role .destructive: ele tira a linha da lista na hora, mas a faixa só sai dos
                            // dados depois da confirmação; a lista fica fora de sincronia e o app pode fechar.
                            Button {
                                pendingDelete = track
                            } label: {
                                Label("Apagar", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                        .contextMenu {
                            Button {
                                offline.unhide([track])
                            } label: {
                                Label("Mostrar na biblioteca", systemImage: "eye")
                            }
                            Button {
                                Task { await player.play(track: track, in: [track]) }
                            } label: {
                                Label("Tocar", systemImage: "play")
                            }
                        }
                }
            } footer: {
                Text("Ocultar tira a música da Biblioteca, da busca e de Minhas versões sem apagar o arquivo. Deslize para mostrar de novo.")
            }
        }
        .navigationTitle("Ocultas")
        .toolbar {
            if !tracks.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Mostrar todas") { offline.unhide(tracks) }
                }
            }
        }
        .overlay {
            if tracks.isEmpty {
                ContentUnavailableView("Nenhuma música oculta", systemImage: "eye")
            }
        }
    }
}
