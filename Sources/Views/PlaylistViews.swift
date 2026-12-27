import SwiftUI
import UniformTypeIdentifiers

/// Músicas à espera da escolha da playlist.
struct PlaylistRequest: Identifiable {
    let id = UUID()
    let tracks: [DriveItem]
    var onAdded: () -> Void = {}
}

/// "Adicionar à playlist…" dos menus de música e de álbum.
struct AddToPlaylistButton: View {
    let tracks: [DriveItem]
    @Binding var actions: TrackActionState
    var title = "Adicionar à playlist…"
    var onAdded: () -> Void = {}

    var body: some View {
        Button {
            actions.playlist = PlaylistRequest(tracks: tracks, onAdded: onAdded)
        } label: {
            Label(title, systemImage: "text.badge.plus")
        }
    }
}

/// Escolhe quais playlists viram botão no widget (tela de início e CarPlay).
private struct WidgetToggle: View {
    @Environment(PlaylistStore.self) private var store
    let playlist: Playlist

    var body: some View {
        Toggle(isOn: Binding(
            get: { playlist.widgetPinnedAt != nil },
            set: { store.setInWidget($0, playlist.id) }
        )) {
            Label("Mostrar no widget", systemImage: "widget.small")
        }
    }
}

/// Capa da playlist: quatro capas diferentes em mosaico ou, com menos que isso, a primeira.
struct PlaylistCover: View {
    let filenames: [String]
    var size: ArtworkSize = .thumb
    let cornerRadius: CGFloat

    /// Até quatro capas diferentes, na ordem das músicas.
    static func artworks(of tracks: [DriveItem]) -> [String] {
        var found: [String] = []
        for case let art? in tracks.lazy.map(\.artworkFilename) where !art.isEmpty && !found.contains(art) {
            found.append(art)
            if found.count == 4 { break }
        }
        return found
    }

    var body: some View {
        if filenames.count >= 4 {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    tile(0)
                    tile(1)
                }
                HStack(spacing: 0) {
                    tile(2)
                    tile(3)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            ArtworkView(filename: filenames.first, size: size, cornerRadius: cornerRadius, symbolName: "music.note.list")
        }
    }

    private func tile(_ index: Int) -> some View {
        ArtworkView(filename: filenames[index], size: size, cornerRadius: 0)
    }
}

private struct PlaylistRow: View {
    let name: String
    let tracks: [DriveItem]

    var body: some View {
        HStack(spacing: 14) {
            PlaylistCover(filenames: PlaylistCover.artworks(of: tracks), cornerRadius: 8)
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .lineLimit(1)
                Text(tracks.isEmpty ? "Vazia" : Plural.count(tracks.count, "música", "músicas"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Pergunta o nome: criar ou renomear.
    fileprivate func playlistNameAlert(
        _ title: String, isPresented: Binding<Bool>, name: Binding<String>, confirm: String,
        action: @escaping () -> Void
    ) -> some View {
        alert(title, isPresented: isPresented) {
            TextField("Nome da playlist", text: name)
            Button("Cancelar", role: .cancel) {}
            Button(confirm, action: action)
        }
    }
}

/// Planilha com as playlists. Só é montada quando a pessoa escolhe para onde enviar.
private struct PlaylistFileToShare: Transferable {
    let name: String
    let playlists: [PlaylistCSV.Exported]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Playlists", isDirectory: true)
            return SentTransferredFile(try PlaylistCSV.write(file.playlists, named: file.name, to: folder))
        }
    }
}

private struct PlaylistShareLink: View {
    let title: String
    let file: PlaylistFileToShare

    var body: some View {
        ShareLink(item: file, preview: SharePreview("\(file.name).csv")) {
            Label(title, systemImage: "square.and.arrow.up")
        }
    }
}

// MARK: - Lista

struct PlaylistsView: View {
    enum Sort: String, CaseIterable, Identifiable {
        case name, recent
        var id: String { rawValue }
        var label: String { self == .name ? "Nome" : "Mexidas recentemente" }
    }

    @Environment(PlaylistStore.self) private var store
    @Environment(OfflineManager.self) private var offline
    @AppStorage("playlists.sort") private var sort: Sort = .name
    @State private var searchText = ""
    /// Playlist recém-criada: já abre a escolha das músicas.
    @State private var filling: Playlist?
    @State private var creating = false
    @State private var newName = ""
    @State private var renaming: Playlist?
    @State private var pendingDelete: Playlist?
    @State private var choosingFile = false
    @State private var review: PlaylistImportReview?
    @State private var importError: String?

    private var shown: [Playlist] {
        let all = sort == .name ? store.byName : store.byRecentUse
        return searchText.isEmpty ? all : all.filter { $0.name.localizedStandardContains(searchText) }
    }

    var body: some View {
        List {
            if let error = store.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if !store.playlists.isEmpty, searchText.isEmpty {
                topActions
            }
            ForEach(shown) { playlist in
                link(playlist)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Playlists")
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Buscar em Playlists")
        .overlay {
            emptyNote
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    if store.playlists.count > 1 {
                        Picker("Ordenar por", selection: $sort) {
                            ForEach(Sort.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.menu)
                    }
                    importButton
                    if !store.playlists.isEmpty {
                        PlaylistShareLink(title: "Exportar todas (CSV)", file: file(for: store.byName, named: "Playlists do Octo"))
                    }
                } label: {
                    Label("Mais", systemImage: "ellipsis")
                }
                Button { askName() } label: {
                    Label("Nova playlist", systemImage: "plus")
                }
            }
        }
        .playlistNameAlert("Nova playlist", isPresented: $creating, name: $newName, confirm: "Criar") {
            filling = store.create(named: newName)
        }
        .sheet(item: $filling) { PlaylistSongPicker(playlistID: $0.id) }
        .playlistNameAlert(
            "Renomear playlist",
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
            name: $newName, confirm: "Salvar"
        ) { [renaming] in
            if let renaming { store.rename(renaming.id, to: newName) }
        }
        .fileImporter(
            isPresented: $choosingFile,
            allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]
        ) { result in
            switch result {
            case .success(let url): read(url)
            case .failure(let error): importError = error.localizedDescription
            }
        }
        .sheet(item: $review) { PlaylistImportView(review: $0) }
        .alert(
            "Não deu para importar",
            isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    private var importButton: some View {
        Button { choosingFile = true } label: {
            Label("Importar planilha (CSV)…", systemImage: "square.and.arrow.down")
        }
    }

    /// Criar e importar à vista, sem depender do menu ⋯.
    private var topActions: some View {
        HStack(spacing: 12) {
            topAction("Nova playlist", icon: "plus") { askName() }
            topAction("Importar", icon: "square.and.arrow.down") { choosingFile = true }
                .accessibilityHint("Lê uma planilha CSV com uma ou mais playlists")
        }
        .padding(.vertical, 4)
        .listRowSeparator(.hidden)
    }

    private func topAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
        }
        // Dois botões na mesma linha da lista: sem um estilo próprio, um toque acionaria os dois.
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private func link(_ playlist: Playlist) -> some View {
        NavigationLink {
            PlaylistDetailView(playlistID: playlist.id)
        } label: {
            PlaylistRow(name: playlist.name, tracks: tracks(of: playlist))
        }
        .confirmDelete(
            "Apagar a playlist “\(playlist.name)”?",
            message: "As músicas continuam no iPhone.",
            isPresented: $pendingDelete.isRow(playlist)
        ) {
            store.delete(playlist.id)
        }
        .contextMenu {
            renameButton(playlist)
            WidgetToggle(playlist: playlist)
            PlaylistShareLink(title: "Exportar planilha (CSV)", file: file(for: [playlist], named: playlist.name))
            Button(role: .destructive) {
                pendingDelete = playlist
            } label: {
                Label("Apagar playlist", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing) {
            // Sem role .destructive: a linha só sai depois da confirmação.
            Button {
                pendingDelete = playlist
            } label: {
                Label("Apagar", systemImage: "trash")
            }
            .tint(.red)
            renameButton(playlist)
                .tint(.gray)
        }
    }

    @ViewBuilder
    private var emptyNote: some View {
        if store.playlists.isEmpty {
            ContentUnavailableView {
                Label("Nenhuma playlist", systemImage: "music.note.list")
            } description: {
                Text("Crie uma aqui, importe de uma planilha (CSV) ou segure uma música e toque em Adicionar à playlist.")
            } actions: {
                Button { askName() } label: {
                    Text("Nova playlist").foregroundStyle(Color(.systemBackground))
                }
                .buttonStyle(.borderedProminent)
                importButton
                    .buttonStyle(.bordered)
            }
        } else if shown.isEmpty {
            ContentUnavailableView.search(text: searchText)
        }
    }

    private func tracks(of playlist: Playlist) -> [DriveItem] {
        store.rows(of: playlist, in: offline).map(\.track)
    }

    private func file(for playlists: [Playlist], named name: String) -> PlaylistFileToShare {
        PlaylistFileToShare(
            name: name,
            playlists: playlists.map { PlaylistCSV.Exported(name: $0.name, tracks: tracks(of: $0)) }
        )
    }

    private func askName() {
        newName = ""
        creating = true
    }

    private func renameButton(_ playlist: Playlist) -> some View {
        Button {
            newName = playlist.name
            renaming = playlist
        } label: {
            Label("Renomear", systemImage: "pencil")
        }
    }

    private func read(_ url: URL) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let name = url.deletingPathExtension().lastPathComponent
            let playlists = try PlaylistCSV.read(Data(contentsOf: url), fallbackName: name, library: offline.libraryTracks)
            review = PlaylistImportReview(playlists: playlists)
        } catch {
            importError = error.localizedDescription
        }
    }
}

// MARK: - Importar

struct PlaylistImportReview: Identifiable {
    let id = UUID()
    let playlists: [PlaylistCSV.Imported]
}

/// Conferência antes de importar: o que entra, o que não foi achado e o que já existe.
private struct PlaylistImportView: View {
    @Environment(PlaylistStore.self) private var store
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss
    let review: PlaylistImportReview
    @State private var updatesExisting = true

    private var hasExisting: Bool {
        review.playlists.contains { store.existing(named: $0.name) != nil }
    }

    var body: some View {
        NavigationStack {
            List {
                if hasExisting {
                    Section {
                        Picker("Playlists que já existem", selection: $updatesExisting) {
                            Text("Atualizar").tag(true)
                            Text("Criar outra").tag(false)
                        }
                    } footer: {
                        Text(updatesExisting
                            ? "A playlist fica igual à planilha: mesmas músicas, na mesma ordem."
                            : "A atual não muda; a da planilha entra com um número no nome.")
                    }
                }
                ForEach(review.playlists) { playlist in
                    Section {
                        PlaylistRow(name: playlist.name, tracks: playlist.tracks)
                        issues("Não encontradas na Biblioteca", playlist.missing, icon: "exclamationmark.triangle")
                        issues("Mais de uma versão: entrou a primeira", playlist.ambiguous, icon: "square.on.square")
                        issues("ID e título de músicas diferentes: valeu o ID", playlist.conflicting, icon: "number")
                    } footer: {
                        Text(status(of: playlist))
                    }
                }
            }
            .navigationTitle("Importar playlists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Importar") {
                        store.apply(review.playlists, updatesExisting: updatesExisting, in: offline)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!review.playlists.contains(where: \.canImport))
                }
            }
        }
    }

    @ViewBuilder
    private func issues(_ title: String, _ list: [PlaylistCSV.Issue], icon: String) -> some View {
        if !list.isEmpty {
            DisclosureGroup {
                ForEach(list) { issue in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.label)
                            .font(.subheadline)
                        Text("Linha \(issue.line)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } label: {
                Label("\(title) (\(list.count))", systemImage: icon)
                    .font(.subheadline)
            }
        }
    }

    private func status(of playlist: PlaylistCSV.Imported) -> String {
        if !playlist.canImport { return "Nenhuma música encontrada: esta não será importada." }
        guard store.existing(named: playlist.name) != nil else { return "Playlist nova." }
        return updatesExisting ? "Atualiza a que já existe." : "Entra como outra playlist."
    }
}

// MARK: - Uma playlist

struct PlaylistDetailView: View {
    @Environment(PlaylistStore.self) private var store
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    @Environment(\.dismiss) private var dismiss
    @AppStorage("libraryShowFileNames") private var showFileNames = false
    let playlistID: String
    @State private var trackActions = TrackActionState()
    @State private var backdrop = AlbumPageBackdrop()
    @State private var editMode: EditMode = .inactive
    @State private var addingSongs = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    /// Ordem de antes do "Ordenar por", para poder voltar atrás enquanto a tela está aberta.
    @State private var orderBeforeSort: [String]?

    private var isReordering: Bool { editMode.isEditing }

    var body: some View {
        // Calculado uma vez por desenho: a lista, o cabeçalho e os menus usam o mesmo resultado.
        let playlist = store.playlist(playlistID)
        let rows = playlist.map { store.rows(of: $0, in: offline) } ?? []
        Group {
            if let playlist {
                if rows.isEmpty {
                    empty(playlist)
                } else {
                    songs(playlist, rows)
                }
            }
        }
        .sheet(isPresented: $addingSongs) { PlaylistSongPicker(playlistID: playlistID) }
        .trackActionSheets($trackActions)
        .playlistNameAlert("Renomear playlist", isPresented: $renaming, name: $newName, confirm: "Salvar") {
            store.rename(playlistID, to: newName)
        }
        .alert("Apagar esta playlist?", isPresented: $confirmDelete) {
            Button("Cancelar", role: .cancel) {}
            Button("Apagar", role: .destructive) {
                store.delete(playlistID)
                dismiss()
            }
        } message: {
            Text("As músicas continuam no iPhone.")
        }
    }

    private func empty(_ playlist: Playlist) -> some View {
        ContentUnavailableView {
            Label("Playlist vazia", systemImage: "music.note.list")
        } description: {
            Text(missingNote(playlist, shown: 0) ?? "Escolha as músicas da sua Biblioteca.")
        } actions: {
            Button { addingSongs = true } label: {
                Text("Adicionar músicas").foregroundStyle(Color(.systemBackground))
            }
            .buttonStyle(.borderedProminent)
        }
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu { menuItems(playlist, []) } label: { Label("Mais", systemImage: "ellipsis") }
            }
        }
    }

    private func songs(_ playlist: Playlist, _ rows: [PlaylistResolver.Row]) -> some View {
        let tracks = rows.map(\.track)
        let artworks = PlaylistCover.artworks(of: tracks)
        return List {
            Section {
                VStack(spacing: 12) {
                    AlbumHeaderCover(
                        backdrop: backdrop, filename: artworks.first, mosaic: artworks, isSelecting: isReordering
                    )
                    Text(playlist.name)
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.primary)
                    AlbumHeaderActions(isEmpty: false) {
                        Task { await player.playInOrder(list: tracks, playlist: playlist.name) }
                    } onShuffle: {
                        Task { await player.playShuffled(list: tracks, playlist: playlist.name) }
                    } menuItems: {
                        menuItems(playlist, rows)
                    }
                    .padding(.top, 6)
                    .disabled(isReordering)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)
                .albumPageHeader(backdrop)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            Section {
                ForEach(rows) { row in
                    songRow(row, queue: tracks, playlistName: playlist.name)
                }
                .onMove { source, destination in
                    orderBeforeSort = nil
                    store.move(in: playlistID, visible: rows.map(\.id), fromOffsets: source, toOffset: destination)
                }
            }
            .listSectionSeparator(.hidden, edges: .top)

            VStack(alignment: .leading, spacing: 6) {
                Text(AlbumFooterFormatter.format(trackCount: tracks.count, durations: tracks.map(\.durationSeconds)))
                if let note = missingNote(playlist, shown: rows.count) { Text(note) }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.top, 6)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, $editMode)
        .albumPageBackground(backdrop, filename: artworks.first, offline: offline)
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(isReordering ? "Reordenar" : (backdrop.isHeaderAway ? playlist.name : ""))
        .albumBackButton(isHidden: isReordering || !backdrop.isHeaderAway, allowsSwipe: !isReordering)
        .toolbar {
            if isReordering {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("OK") { withAnimation { editMode = .inactive } }
                        .fontWeight(.semibold)
                }
            } else if backdrop.isHeaderAway {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { menuItems(playlist, rows) } label: { Label("Mais", systemImage: "ellipsis") }
                }
            }
        }
    }

    private func songRow(_ row: PlaylistResolver.Row, queue: [DriveItem], playlistName: String) -> some View {
        Button {
            guard !isReordering else { return }
            Task { await player.play(track: row.track, in: queue, playlist: playlistName) }
        } label: {
            LibraryTrackRow(track: row.track, title: showFileNames ? row.track.name : nil)
        }
        .buttonStyle(.plain)
        .contextMenu {
            TrackContextMenu(track: row.track, actions: $trackActions, onRemoveFromPlaylist: { remove(row) })
        }
        .swipeActions(edge: .trailing) {
            // "Tirar", e não "Apagar": o arquivo continua no iPhone, por isso não pede confirmação.
            Button { remove(row) } label: {
                Label("Tirar", systemImage: "text.badge.minus")
            }
            .tint(.red)
        }
        .listRowBackground(Color.clear)
    }

    private func remove(_ row: PlaylistResolver.Row) {
        withAnimation { store.remove([row.id], from: playlistID) }
    }

    private func apply(_ sort: OfflineLibraryView.SongSort, to rows: [PlaylistResolver.Row]) {
        // O id guardado na playlist pode ser diferente do id atual da faixa.
        let rowIDs = Dictionary(rows.map { ($0.track.id, $0.id) }, uniquingKeysWith: { a, _ in a })
        let sorted = LibrarySorting.songs(rows.map(\.track), by: sort).compactMap { rowIDs[$0.id] }
        // Ordenar de novo mantém a primeira: é a que a pessoa montou à mão.
        if orderBeforeSort == nil { orderBeforeSort = rows.map(\.id) }
        withAnimation { store.reorder(playlistID, visible: sorted) }
    }

    /// A ordem antiga, sem as que saíram e com as que entraram depois no fim.
    private func restored(_ old: [String], _ rows: [PlaylistResolver.Row]) -> [String] {
        let current = rows.map(\.id)
        let known = Set(old), present = Set(current)
        return old.filter { present.contains($0) } + current.filter { !known.contains($0) }
    }

    /// Apagadas ou ocultas continuam guardadas na playlist: voltam ao lugar se a música voltar.
    private func missingNote(_ playlist: Playlist, shown: Int) -> String? {
        let missing = playlist.entries.count - shown
        guard missing > 0 else { return nil }
        return "\(Plural.count(missing, "música não aparece", "músicas não aparecem")): apagada do iPhone ou oculta. Se voltar à Biblioteca, volta para a playlist."
    }

    @ViewBuilder
    private func menuItems(_ playlist: Playlist, _ rows: [PlaylistResolver.Row]) -> some View {
        Button { addingSongs = true } label: {
            Label("Adicionar músicas…", systemImage: "plus")
        }
        if rows.count > 1 {
            Button { withAnimation { editMode = .active } } label: {
                Label("Reordenar arrastando", systemImage: "line.3.horizontal")
            }
            Menu {
                ForEach(OfflineLibraryView.SongSort.allCases) { sort in
                    Button(sort.label) { apply(sort, to: rows) }
                }
                if let orderBeforeSort {
                    Divider()
                    Button {
                        withAnimation { store.reorder(playlistID, visible: restored(orderBeforeSort, rows)) }
                        self.orderBeforeSort = nil
                    } label: {
                        Label("Voltar à ordem anterior", systemImage: "arrow.uturn.backward")
                    }
                }
            } label: {
                Label("Ordenar por", systemImage: "arrow.up.arrow.down")
            }
        }
        Button {
            newName = playlist.name
            renaming = true
        } label: {
            Label("Renomear", systemImage: "pencil")
        }
        WidgetToggle(playlist: playlist)
        PlaylistShareLink(
            title: "Exportar planilha (CSV)",
            file: PlaylistFileToShare(
                name: playlist.name,
                playlists: [PlaylistCSV.Exported(name: playlist.name, tracks: rows.map(\.track))]
            )
        )
        if playlist.entries.count > rows.count {
            Button {
                let shown = Set(rows.map(\.id))
                store.remove(Set(playlist.entries.map(\.id)).subtracting(shown), from: playlistID)
            } label: {
                Label("Esquecer as que não aparecem", systemImage: "eraser")
            }
        }
        Button(role: .destructive) { confirmDelete = true } label: {
            Label("Apagar playlist", systemImage: "trash")
        }
    }
}

// MARK: - Adicionar à playlist

/// Escolher em qual playlist pôr as músicas, ou criar uma na hora.
struct AddToPlaylistView: View {
    @Environment(PlaylistStore.self) private var store
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss
    let tracks: [DriveItem]
    var onAdded: () -> Void = {}
    @State private var creating = false
    @State private var newName = ""
    /// Playlist que acabou de receber: mostra o ✓ por um instante antes de fechar.
    @State private var addedTo: String?
    /// Ordem de quando a folha abriu: adicionar muda a data e a linha tocada pularia para o topo.
    @State private var order: [String] = []

    var body: some View {
        NavigationStack {
            List {
                Button {
                    newName = ""
                    creating = true
                } label: {
                    Label("Nova playlist…", systemImage: "plus")
                }
                ForEach(order.compactMap { store.playlist($0) }) { playlist in
                    row(playlist)
                }
            }
            .disabled(addedTo != nil)
            .navigationTitle(tracks.count == 1 ? "Adicionar à playlist" : "Adicionar \(tracks.count) músicas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
            }
            .playlistNameAlert("Nova playlist", isPresented: $creating, name: $newName, confirm: "Criar") {
                let playlist = store.create(named: newName, with: tracks)
                order.insert(playlist.id, at: 0)
                finish(playlist.id)
            }
        }
        .presentationDetents([.medium, .large])
        .sensoryFeedback(.success, trigger: addedTo) { _, new in new != nil }
        .onAppear { if order.isEmpty { order = store.byRecentUse.map(\.id) } }
    }

    private func row(_ playlist: Playlist) -> some View {
        let known = Set(playlist.entries.map(\.id))
        let hasAll = tracks.allSatisfy { known.contains($0.id) }
        return Button {
            store.add(tracks, to: playlist.id)
            finish(playlist.id)
        } label: {
            HStack {
                PlaylistRow(name: playlist.name, tracks: store.rows(of: playlist, in: offline).map(\.track))
                Spacer()
                if addedTo == playlist.id {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .accessibilityLabel("Adicionada")
                } else if hasAll {
                    Text("Já está")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(hasAll)
    }

    private func finish(_ id: String) {
        withAnimation(.snappy) { addedTo = id }
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            dismiss()
            onAdded()
        }
    }
}
