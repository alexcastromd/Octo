import SwiftUI

/// Linha simples de faixa (capa, título, subtítulo e selo de canais).
struct LibraryTrackRow: View {
    @Environment(AudioPlayerManager.self) private var player
    let track: DriveItem
    var title: String? = nil
    var subtitle: String? = nil

    var body: some View {
        let isCurrent = player.currentTrack?.id == track.id
        HStack(spacing: 12) {
            ArtworkView(filename: track.artworkFilename, size: .thumb, cornerRadius: 8)
                .frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(title ?? track.displayTitle)
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle ?? "\(track.displayArtist) • \(track.displayAlbum)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Text(track.channelBadge ?? track.formatBadge)
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(track.channelBadge == nil ? 0.08 : 0.16), in: Capsule())
                .foregroundStyle(track.channelBadge == nil ? Color.secondary : Color.accentColor)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Minhas versões

/// Faixas sem álbum juntas pelo nome da música.
struct VersionsListView: View {
    @Environment(OfflineManager.self) private var offline
    /// Busca da tela da Biblioteca que mostra esta lista.
    var searchText = ""
    @State private var creating = false

    var body: some View {
        List {
            Section {
                ForEach(Self.search(offline.versionGroups, query: searchText)) { group in
                    NavigationLink {
                        VersionDetailView(groupID: group.id)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(
                                filename: group.all.compactMap(\.artworkFilename).first, size: .thumb,
                                cornerRadius: 10,
                                symbolName: "square.on.square"
                            )
                            .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.title)
                                    .lineLimit(1)
                                Text(Self.summary(group))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            } footer: {
                Text("Faixas sem álbum, juntas pelo nome da música. Número no começo, “7.1”, “v11”, “Dolby”, “Binaural” e “(v2 Rear)” ficam de fora na hora de juntar. Para juntar à mão, toque em + e escolha as faixas (também as de álbum).")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Minhas versões")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    creating = true
                } label: {
                    Label("Nova música com versões", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $creating) {
            VersionGroupComposerView()
        }
        .overlay {
            if offline.versionGroups.isEmpty {
                ContentUnavailableView {
                    Label("Nenhuma versão ainda", systemImage: "square.on.square")
                } description: {
                    Text("Faixas sem álbum aparecem aqui juntas pelo nome. Você também pode juntar faixas à mão.")
                } actions: {
                    Button { creating = true } label: {
                        Text("Juntar versões").foregroundStyle(Color(.systemBackground))
                    }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    /// Pelo nome da música ou de qualquer arquivo dela.
    static func search(_ groups: [SongVersionGroup], query: String) -> [SongVersionGroup] {
        guard !query.isEmpty else { return groups }
        return groups.filter { group in
            group.title.localizedStandardContains(query)
                || group.all.contains { $0.name.localizedStandardContains(query) }
        }
    }

    static func summary(_ g: SongVersionGroup) -> String {
        let n = g.count
        // Uma faixa sozinha não é "1 versão": é só uma faixa sem álbum.
        var parts = [n == 1 ? "1 faixa" : "\(n) versões"]
        var badges: [String] = []
        for b in g.all.compactMap(\.channelBadge) where !badges.contains(b) { badges.append(b) }
        if !badges.isEmpty { parts.append(badges.prefix(3).joined(separator: " / ")) }
        if let album = g.official.first?.displayAlbum { parts.append("também em \(album)") }
        return parts.joined(separator: " · ")
    }
}

/// Todas as versões de uma música: rótulo curto em cima, arquivo embaixo.
struct VersionDetailView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    let groupID: String
    @Environment(\.dismiss) private var dismiss
    @State private var compareFrom: DriveItem?
    @State private var editing: DriveItem?
    @State private var moving: [DriveItem]?
    @State private var adding = false
    @State private var renaming = false
    @State private var newName = ""

    private var group: SongVersionGroup? {
        offline.versionGroups.first { $0.id == groupID }
    }

    var body: some View {
        List {
            if let group {
                if !group.loose.isEmpty {
                    Section {
                        ForEach(group.loose) { versionRow($0, in: group) }
                    } header: {
                        Text(VersionsListView.summary(group)).textCase(nil)
                    }
                }
                Section {
                    Button {
                        adding = true
                    } label: {
                        Label("Adicionar versões…", systemImage: "plus.circle.fill")
                    }
                }
                if !group.official.isEmpty {
                    Section("Em álbum") {
                        ForEach(group.official) { versionRow($0, in: group) }
                    }
                }
            }
        }
        .navigationTitle(group?.title ?? "Versões")
        .toolbar {
            if let group, group.count >= 2 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        compareFrom = group.all.first
                    } label: {
                        Label("Comparar A/B", systemImage: "arrow.left.arrow.right")
                    }
                }
            }
            if let group {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            newName = group.title
                            renaming = true
                        } label: {
                            Label("Renomear", systemImage: "pencil")
                        }
                        Button {
                            moving = group.all
                        } label: {
                            Label("Juntar com outra música", systemImage: "arrow.triangle.merge")
                        }
                    } label: {
                        Label("Mais", systemImage: "ellipsis")
                    }
                }
            }
        }
        .sheet(isPresented: $adding) {
            if let group {
                VersionGroupComposerView(addingTo: group)
            }
        }
        // O grupo deixou de existir (juntado com outra música, todas as faixas tiradas):
        // volta para a lista em vez de ficar numa tela vazia.
        .onChange(of: group == nil) { _, gone in
            if gone { dismiss() }
        }
        .alert("Nome da música", isPresented: $renaming) {
            TextField("Nome", text: $newName)
            Button("Cancelar", role: .cancel) {}
            Button("Salvar") { offline.renameVersionGroup(groupID, to: newName) }
        } message: {
            Text("Só muda o nome do grupo; as faixas continuam como estão.")
        }
        .sheet(item: $compareFrom) { first in
            CompareFlowView(first: first, suggested: group?.all)
        }
        .sheet(isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } })) {
            if let moving {
                VersionPickerView(tracks: moving, excludingGroupID: groupID)
            }
        }
        .sheet(item: $editing) { TrackEditView(track: $0) }
    }

    private func versionRow(_ track: DriveItem, in group: SongVersionGroup) -> some View {
        Button {
            Task { await player.play(track: track, in: group.all) }
        } label: {
            LibraryTrackRow(
                track: track,
                title: SongVersions.label(for: track),
                subtitle: SongVersions.isLoose(track) ? track.name : track.displayArtist
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            QueueContextMenu(track: track)
            Button { compareFrom = track } label: {
                Label("Comparar com…", systemImage: "arrow.left.arrow.right")
            }
            Button { editing = track } label: {
                Label("Editar informações", systemImage: "pencil")
            }
            Button { offline.hide([track]) } label: {
                Label("Ocultar da biblioteca", systemImage: "eye.slash")
            }
            Divider()
            Button { moving = [track] } label: {
                Label("Mover para outra música…", systemImage: "square.on.square")
            }
            if group.count > 1 {
                Button { offline.separateVersion(track) } label: {
                    Label("Tirar deste grupo", systemImage: "square.slash")
                }
            }
            if offline.hasManualVersionGroup(track) {
                Button { offline.resetVersionGroup(track) } label: {
                    Label("Voltar ao agrupamento automático", systemImage: "arrow.uturn.backward")
                }
            }
        }
    }
}

/// Escolhe à mão o grupo de "Minhas versões" de uma ou mais faixas.
struct VersionPickerView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss
    let tracks: [DriveItem]
    var excludingGroupID: String? = nil
    @State private var query = ""
    @State private var composing = false

    private var currentGroupID: String? {
        excludingGroupID ?? tracks.first.flatMap { offline.versionGroup(containing: $0)?.id }
    }

    private var groups: [SongVersionGroup] {
        offline.versionGroups.filter { g in
            g.id != currentGroupID
                && (query.isEmpty || g.title.localizedStandardContains(query)
                    || g.all.contains { $0.name.localizedStandardContains(query) })
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        composing = true
                    } label: {
                        Label("Nova música com \(tracks.count == 1 ? "esta faixa" : "estas faixas")…", systemImage: "plus.square.on.square")
                    }
                }
                Section {
                    if groups.isEmpty {
                        if query.isEmpty {
                            ContentUnavailableView(
                                "Nenhuma outra música com versões",
                                systemImage: "square.on.square",
                                description: Text("Crie uma nova música acima para juntar estas faixas.")
                            )
                            .listRowBackground(Color.clear)
                        } else {
                            ContentUnavailableView.search(text: query)
                                .listRowBackground(Color.clear)
                        }
                    } else {
                        ForEach(groups) { group in
                            Button {
                                offline.moveVersions(tracks, toGroup: group.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(
                                        filename: group.all.compactMap(\.artworkFilename).first, size: .thumb,
                                        cornerRadius: 8,
                                        symbolName: "square.on.square"
                                    )
                                    .frame(width: 40, height: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.title).foregroundStyle(.primary).lineLimit(1)
                                        Text(VersionsListView.summary(group))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text(tracks.count == 1
                         ? "Juntar “\(tracks[0].name)” com:"
                         : "Juntar \(tracks.count) faixas com:")
                        .textCase(nil)
                }
            }
            .navigationTitle("Agrupar versões")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Nome da música")
            .sheet(isPresented: $composing) {
                VersionGroupComposerView(initialTracks: tracks) { dismiss() }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Juntar versões à mão

/// Cria uma música em "Minhas versões" escolhendo as faixas (ou adiciona a uma que já existe).
/// Faixas de álbum também podem entrar: continuam no álbum e aparecem em "Em álbum".
struct VersionGroupComposerView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss

    /// Grupo que recebe as faixas (nil = criar um novo).
    var addingTo: SongVersionGroup? = nil
    var onDone: () -> Void = {}

    @State private var name: String
    @State private var selected: [DriveItem]
    @State private var query = ""
    /// Nome de música de cada faixa, lido uma vez (a cada letra digitada só compara textos).
    @State private var songKeys: [String: String] = [:]

    init(initialTracks: [DriveItem] = [], addingTo: SongVersionGroup? = nil, onDone: @escaping () -> Void = {}) {
        self.addingTo = addingTo
        self.onDone = onDone
        _selected = State(initialValue: initialTracks)
        _name = State(initialValue: initialTracks.first.map { SongVersions.split($0.displayTitle).song } ?? "")
    }

    private var selectedIDs: Set<String> { Set(selected.map(\.id)) }
    private var excludedIDs: Set<String> { Set(addingTo?.all.map(\.id) ?? []) }

    /// Parecidas com o nome digitado (ex.: "Catedral" acha "Catedral (5.1)" do álbum).
    private var suggestions: [DriveItem] {
        guard query.isEmpty else { return [] }
        let base = addingTo?.title ?? name
        let key = SongVersions.key(base)
        guard key.count >= 2 else { return [] }
        return offline.libraryTracks.filter { t in
            !selectedIDs.contains(t.id) && !excludedIDs.contains(t.id)
                && (songKeys[t.id] ?? "").contains(key)
        }
    }

    private var results: [DriveItem] {
        guard !query.isEmpty else { return [] }
        return offline.libraryTracks.filter { t in
            !excludedIDs.contains(t.id)
                && (t.displayTitle.localizedStandardContains(query)
                    || t.displayArtist.localizedStandardContains(query)
                    || t.displayAlbum.localizedStandardContains(query)
                    || t.name.localizedStandardContains(query))
        }
    }

    private var canSave: Bool {
        !selected.isEmpty && (addingTo != nil || !name.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        NavigationStack {
            List {
                if addingTo == nil {
                    Section {
                        TextField("Nome da música (ex.: Catedral)", text: $name)
                            .font(.title3.weight(.semibold))
                            .textInputAutocapitalization(.words)
                    } header: {
                        Text("Música")
                    }
                }

                Section {
                    if selected.isEmpty {
                        Text("Busque ou toque nas sugestões para escolher as versões.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(selected) { track in
                        row(track, isSelected: true)
                    }
                } header: {
                    Text(selected.isEmpty ? "Versões" : "Versões escolhidas (\(selected.count))")
                }

                if !suggestions.isEmpty {
                    Section("Parecidas") {
                        ForEach(suggestions) { row($0, isSelected: false) }
                    }
                }

                if !query.isEmpty {
                    Section("Na biblioteca") {
                        ForEach(results) { row($0, isSelected: selectedIDs.contains($0.id)) }
                    }
                }
            }
            .task {
                songKeys = Dictionary(
                    offline.libraryTracks.map { ($0.id, SongVersions.key($0.displayTitle)) },
                    uniquingKeysWith: { a, _ in a }
                )
            }
            .navigationTitle(addingTo.map { "Adicionar a “\($0.title)”" } ?? "Juntar versões")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Buscar faixas")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(addingTo == nil ? "Criar" : "Adicionar") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
        }
    }

    private func row(_ track: DriveItem, isSelected: Bool) -> some View {
        Button {
            withAnimation(.snappy) {
                if isSelected {
                    selected.removeAll { $0.id == track.id }
                } else if !selectedIDs.contains(track.id) {
                    selected.append(track)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                LibraryTrackRow(
                    track: track,
                    subtitle: composerSubtitle(track)
                )
            }
        }
        .buttonStyle(.plain)
    }

    /// Arquivo (ou álbum) e, se já estiver em outra música com versões, qual: ao salvar
    /// ela sai de lá.
    private func composerSubtitle(_ track: DriveItem) -> String {
        let base = SongVersions.isLoose(track) ? track.name : "\(track.displayAlbum) · \(track.displayArtist)"
        if let other = offline.versionGroup(containing: track), other.id != addingTo?.id, other.count > 1 {
            return "\(base) · sai de “\(other.title)”"
        }
        return base
    }

    private func save() {
        if let addingTo {
            offline.moveVersions(selected, toGroup: addingTo.id)
        } else {
            offline.createVersionGroup(named: name, tracks: selected)
        }
        dismiss()
        onDone()
    }
}

// MARK: - Buscar

/// Aba de busca (no iOS 26 vira a lupa de vidro ao lado da barra de abas).
struct LibrarySearchView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    @Environment(StemsPlayer.self) private var stemsPlayer
    private let onOpenStemsPlayer: () -> Void
    @State private var trackActions = TrackActionState()
    /// Músicas do Estúdio: não ficam na Biblioteca, mas a busca tem que achar.
    @State private var stems: [StemsTrack] = []
    @State private var query = ""
    /// Últimas buscas, uma por linha (a mais nova primeiro).
    @AppStorage("search.recent") private var recentRaw = ""
    @State private var scope: Scope = .all
    /// Campo de busca ativo (teclado aberto). Não abre sozinho ao entrar na aba: um toque
    /// errado na Busca subia o teclado e travava a tela; agora só abre ao tocar no campo.
    @State private var searchActive = false
    @State private var albums: [AlbumGroup] = []
    @State private var artists: [ArtistGroup] = []
    @State private var versionGroups: [SongVersionGroup] = []
    @State private var songs: [DriveItem] = []

    init(onOpenStemsPlayer: @escaping () -> Void = {}) {
        self.onOpenStemsPlayer = onOpenStemsPlayer
    }

    enum Scope: String, CaseIterable, Identifiable {
        case all = "Tudo", albums = "Álbuns", artists = "Artistas", songs = "Músicas"
        var id: String { rawValue }
    }

    private var recent: [String] { recentRaw.split(separator: "\n").map(String.init) }

    /// Guarda ao confirmar no teclado ou ao tocar num resultado, não a cada letra.
    private func rememberSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        guard !text.isEmpty else { return }
        let others = recent.filter { $0.localizedCaseInsensitiveCompare(text) != .orderedSame }
        recentRaw = ([text] + others).prefix(8).joined(separator: "\n")
    }

    private struct SearchKey: Hashable {
        let revision: Int
        let query: String
        let scope: Scope
    }

    private var searchKey: SearchKey {
        SearchKey(revision: offline.libraryRevision, query: query, scope: scope)
    }

    /// Ignora maiúsculas e acentos: "jao" acha "Jão".
    private func matches(_ s: String) -> Bool { s.localizedStandardContains(query) }

    private func refreshResults() {
        guard !query.isEmpty else {
            albums = []
            artists = []
            versionGroups = []
            songs = []
            stems = []
            return
        }
        albums = (scope == .all || scope == .albums)
            ? offline.albums.filter { matches($0.title) || matches($0.artist) }
            : []
        artists = (scope == .all || scope == .artists)
            ? offline.artists.filter { matches($0.name) }
            : []
        versionGroups = (scope == .all || scope == .songs)
            ? offline.versionGroups.filter { $0.count > 1 && matches($0.title) }
            : []
        songs = (scope == .all || scope == .songs)
            ? offline.libraryTracks.filter {
                matches($0.displayTitle) || matches($0.displayArtist) || matches($0.displayAlbum) || matches($0.name)
            }
            : []
        stems = (scope == .all || scope == .songs)
            ? offline.stemsTracks.filter {
                matches($0.title) || matches($0.artist) || matches($0.albumTitle) || matches($0.item.name)
            }
            : []
    }

    var body: some View {
        let matchedAlbums = albums
        let matchedArtists = artists
        let matchedVersionGroups = versionGroups
        let matchedSongs = songs
        let hasNoResults = matchedAlbums.isEmpty && matchedArtists.isEmpty && matchedVersionGroups.isEmpty && matchedSongs.isEmpty && stems.isEmpty

        NavigationStack {
            List {
                if query.isEmpty, !recent.isEmpty {
                    Section {
                        ForEach(recent, id: \.self) { text in
                            Button { query = text } label: {
                                Label(text, systemImage: "clock")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        HStack {
                            Text("Buscas recentes")
                            Spacer()
                            Button("Limpar") { recentRaw = "" }
                                .font(.subheadline)
                        }
                        .textCase(nil)
                    }
                }
                if !query.isEmpty {
                    if !matchedAlbums.isEmpty {
                        Section("Álbuns") {
                            ForEach(matchedAlbums.prefix(scope == .albums ? 200 : 6)) { album in
                                NavigationLink(destination: AlbumDetailView(album: album)) {
                                    HStack(spacing: 12) {
                                        ArtworkView(filename: album.artworkFilename, size: .thumb, cornerRadius: 8, symbolName: "square.stack.fill")
                                            .frame(width: 46, height: 46)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(album.title).lineLimit(1)
                                            Text(album.part == nil ? album.artist : "\(album.artist) · \(OctoFormat.albumBadge(for: album) ?? "Estéreo")").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if !matchedArtists.isEmpty {
                        Section("Artistas") {
                            ForEach(matchedArtists.prefix(scope == .artists ? 200 : 4)) { artist in
                                NavigationLink(destination: ArtistDetailView(artist: artist)) {
                                    Text(artist.name)
                                }
                            }
                        }
                    }
                    if !matchedVersionGroups.isEmpty {
                        Section("Minhas versões") {
                            ForEach(matchedVersionGroups) { group in
                                NavigationLink(destination: VersionDetailView(groupID: group.id)) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.title)
                                        Text(VersionsListView.summary(group)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    // Antes das músicas: com muitas, o Estúdio ficaria escondido lá embaixo.
                    if !stems.isEmpty {
                        Section("Estúdio") {
                            ForEach(stems.prefix(scope == .songs ? 100 : 6)) { track in
                                Button {
                                    rememberSearch()
                                    stemsPlayer.play(track, in: stems)
                                    onOpenStemsPlayer()
                                } label: {
                                    StudioTrackRow(track: track)
                                }
                                .buttonStyle(.plain)
                                .contextMenu { StudioTrackMenu(track: track, actions: $trackActions) }
                            }
                        }
                    }
                    if !matchedSongs.isEmpty {
                        Section("Músicas") {
                            ForEach(matchedSongs.prefix(scope == .songs ? 300 : 30)) { track in
                                Button {
                                    rememberSearch()
                                    Task { await player.play(track: track, in: matchedSongs) }
                                } label: {
                                    LibraryTrackRow(track: track)
                                }
                                .buttonStyle(.plain)
                                .contextMenu { QueueContextMenu(track: track) }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if query.isEmpty && recent.isEmpty {
                    ContentUnavailableView(
                        "Buscar na biblioteca",
                        systemImage: "magnifyingglass",
                        description: Text("Álbuns, artistas, músicas, versões e o Estúdio.")
                    )
                } else if !query.isEmpty && hasNoResults {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle("Buscar")
            .trackActionSheets($trackActions)
            .searchable(text: $query, isPresented: $searchActive, prompt: "Álbuns, artistas ou músicas")
            .onSubmit(of: .search) { rememberSearch() }
            .searchScopes($scope) {
                ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
            }
            .onChange(of: searchKey, initial: true) { _, _ in
                refreshResults()
            }
        }
    }
}
