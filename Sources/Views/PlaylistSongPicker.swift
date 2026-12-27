import SwiftUI

/// Escolhe o que entra na playlist: por álbum, por artista ou música por música.
struct PlaylistSongPicker: View {
    enum Mode: String, CaseIterable, Identifiable {
        case albums = "Álbuns"
        case artists = "Artistas"
        case songs = "Músicas"
        var id: String { rawValue }
    }

    @Environment(PlaylistStore.self) private var store
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss
    let playlistID: String

    // Lembrados entre aberturas, separados dos da Biblioteca: mexer aqui não muda as listas de lá.
    @AppStorage("playlistPicker.mode") private var mode: Mode = .albums
    @AppStorage("playlistPicker.albumSort") private var albumSort: OfflineLibraryView.AlbumSort = .title
    @AppStorage("playlistPicker.artistSort") private var artistSort: OfflineLibraryView.ArtistSort = .name
    @AppStorage("playlistPicker.songSort") private var songSort: OfflineLibraryView.SongSort = .title
    @AppStorage("playlistPicker.onlySpatial") private var onlySpatial = false

    @State private var query = ""
    @State private var selection = PlaylistSelection()
    @State private var didLoad = false
    @State private var albums: [AlbumGroup] = []
    @State private var artists: [ArtistGroup] = []
    @State private var songs: [DriveItem] = []

    private struct ListKey: Hashable {
        let revision: Int
        let query: String
        let onlySpatial: Bool
        let albumSort: OfflineLibraryView.AlbumSort
        let artistSort: OfflineLibraryView.ArtistSort
        let songSort: OfflineLibraryView.SongSort
    }

    private var listKey: ListKey {
        ListKey(
            revision: offline.libraryRevision, query: query, onlySpatial: onlySpatial,
            albumSort: albumSort, artistSort: artistSort, songSort: songSort
        )
    }

    private var isSearching: Bool { !query.isEmpty }

    private var isEmpty: Bool {
        if isSearching { return albums.isEmpty && artists.isEmpty && songs.isEmpty }
        switch mode {
        case .albums: return albums.isEmpty
        case .artists: return artists.isEmpty
        case .songs: return songs.isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if isSearching {
                    searchResults
                } else {
                    modePicker
                    switch mode {
                    case .albums: albumRows
                    case .artists: artistRows
                    case .songs: songRows
                    }
                }
            }
            .listStyle(.plain)
            .overlay { emptyNote }
            .navigationTitle("Adicionar músicas")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $query, placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Álbuns, artistas ou músicas"
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) { sortMenu }
            }
            .playlistPickerBar(count: selection.chosen.count, action: finish)
        }
        // Arrastar a folha sem querer jogaria fora o que já foi marcado.
        .interactiveDismissDisabled(!selection.chosen.isEmpty)
        .onAppear(perform: loadKnown)
        .onChange(of: listKey, initial: true) { _, _ in refresh() }
    }

    // MARK: Listas

    private var modePicker: some View {
        Picker("Mostrar", selection: $mode) {
            ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .listRowSeparator(.hidden)
    }

    private var albumRows: some View {
        ForEach(albums) { album in
            PickerAlbumRow(album: album, selection: $selection, onFinish: finish)
        }
    }

    private var artistRows: some View {
        ForEach(artists) { artist in
            NavigationLink {
                PickerArtistPage(artist: artist, selection: $selection, onFinish: finish)
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(filename: artist.artworkFilename, size: .thumb, cornerRadius: 23, symbolName: "music.mic")
                        .frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(artist.name)
                            .lineLimit(1)
                        Text(Plural.count(artist.tracks.count, "música", "músicas"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var songRows: some View {
        ForEach(songs) { PickerSongRow(track: $0, selection: $selection) }
    }

    /// A busca olha tudo de uma vez: quem digita o nome de uma música não precisa trocar de aba antes.
    @ViewBuilder
    private var searchResults: some View {
        if !artists.isEmpty {
            Section("Artistas") { artistRows }
        }
        if !albums.isEmpty {
            Section("Álbuns") { albumRows }
        }
        if !songs.isEmpty {
            Section {
                songRows
            } header: {
                PickerSectionHeader(title: "Músicas", tracks: songs, selection: $selection)
            }
        }
    }

    @ViewBuilder
    private var emptyNote: some View {
        if isEmpty {
            if isSearching {
                ContentUnavailableView.search(text: query)
            } else if onlySpatial {
                ContentUnavailableView(
                    "Nada em multicanal", systemImage: "dot.radiowaves.left.and.right",
                    description: Text("Desligue “Só espaciais” no menu de ordenar para ver tudo.")
                )
            } else {
                ContentUnavailableView(
                    "Biblioteca vazia", systemImage: "music.note",
                    description: Text("Baixe ou importe músicas para montar a playlist.")
                )
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            if isSearching {
                songSortPicker
            } else {
                switch mode {
                case .albums:
                    Picker("Ordenar álbuns por", selection: $albumSort) {
                        ForEach(OfflineLibraryView.AlbumSort.allCases) { Text($0.label).tag($0) }
                    }
                case .artists:
                    Picker("Ordenar artistas por", selection: $artistSort) {
                        ForEach(OfflineLibraryView.ArtistSort.allCases) { Text($0.label).tag($0) }
                    }
                case .songs:
                    songSortPicker
                }
            }
            Divider()
            Toggle(isOn: $onlySpatial) {
                Label("Só espaciais", systemImage: "dot.radiowaves.left.and.right")
            }
        } label: {
            Label("Ordenar", systemImage: "arrow.up.arrow.down")
        }
    }

    private var songSortPicker: some View {
        Picker("Ordenar músicas por", selection: $songSort) {
            ForEach(OfflineLibraryView.SongSort.allCases) { Text($0.label).tag($0) }
        }
    }

    // MARK: Dados

    private func loadKnown() {
        guard !didLoad else { return }
        didLoad = true
        let rows = store.playlist(playlistID).map { store.rows(of: $0, in: offline) } ?? []
        selection = PlaylistSelection(known: Set(rows.map(\.track.id)))
    }

    private func finish() {
        store.add(selection.chosen, to: playlistID)
        dismiss()
    }

    private func refresh() {
        func matches(_ text: String) -> Bool { query.isEmpty || text.localizedStandardContains(query) }

        let allAlbums = onlySpatial ? offline.albums.compactMap(Self.spatialOnly) : offline.albums
        albums = LibrarySorting.albums(allAlbums.filter { matches($0.title) || matches($0.artist) }, by: albumSort)

        let allArtists = onlySpatial ? offline.artists.compactMap(Self.spatialOnly) : offline.artists
        artists = LibrarySorting.artists(allArtists.filter { matches($0.name) }, by: artistSort)

        let allSongs = onlySpatial ? offline.libraryTracks.filter(\.isMultichannel) : offline.libraryTracks
        songs = LibrarySorting.songs(allSongs.filter {
            matches($0.displayTitle) || matches($0.displayArtist) || matches($0.displayAlbum) || matches($0.name)
        }, by: songSort)
    }

    /// Só as faixas multicanal: marcar o álbum inteiro não pode trazer as que o filtro esconde.
    nonisolated private static func spatialOnly(_ album: AlbumGroup) -> AlbumGroup? {
        let tracks = album.tracks.filter(\.isMultichannel)
        guard !tracks.isEmpty else { return nil }
        return AlbumGroup(
            id: album.id, title: album.title, artist: album.artist,
            artworkFilename: album.artworkFilename, tracks: tracks, part: album.part
        )
    }

    nonisolated private static func spatialOnly(_ artist: ArtistGroup) -> ArtistGroup? {
        let tracks = artist.tracks.filter(\.isMultichannel)
        guard !tracks.isEmpty else { return nil }
        return ArtistGroup(
            name: artist.name, albums: artist.albums.compactMap(spatialOnly),
            tracks: tracks, artworkFilename: artist.artworkFilename
        )
    }
}

// MARK: - Páginas

/// Músicas de um álbum, na ordem do disco.
private struct PickerAlbumPage: View {
    let album: AlbumGroup
    @Binding var selection: PlaylistSelection
    let onFinish: () -> Void

    var body: some View {
        List {
            Section {
                ForEach(album.tracks) {
                    PickerSongRow(track: $0, subtitle: $0.displayArtist, selection: $selection)
                }
            } header: {
                PickerSectionHeader(
                    title: Plural.count(album.tracks.count, "música", "músicas"),
                    tracks: album.tracks, selection: $selection
                )
            }
        }
        .listStyle(.plain)
        .navigationTitle(album.title)
        .navigationBarTitleDisplayMode(.inline)
        .playlistPickerBar(count: selection.chosen.count, action: onFinish)
    }
}

/// Tudo de um artista, separado por álbum.
private struct PickerArtistPage: View {
    private struct Part: Identifiable {
        let id: String
        let title: String
        let tracks: [DriveItem]
    }

    let artist: ArtistGroup
    @Binding var selection: PlaylistSelection
    let onFinish: () -> Void

    private var parts: [Part] {
        var left = Set(artist.tracks.map(\.id))
        var parts: [Part] = []
        for album in artist.albums {
            let tracks = album.tracks.filter { left.remove($0.id) != nil }
            if !tracks.isEmpty { parts.append(Part(id: album.id, title: album.title, tracks: tracks)) }
        }
        let others = artist.tracks.filter { left.contains($0.id) }
        if !others.isEmpty { parts.append(Part(id: "outras", title: "Outras músicas", tracks: others)) }
        return parts
    }

    var body: some View {
        List {
            ForEach(parts) { part in
                Section {
                    ForEach(part.tracks) {
                        PickerSongRow(track: $0, selection: $selection)
                    }
                } header: {
                    PickerSectionHeader(title: part.title, tracks: part.tracks, selection: $selection)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(artist.name)
        .navigationBarTitleDisplayMode(.inline)
        .playlistPickerBar(count: selection.chosen.count, action: onFinish)
    }
}

// MARK: - Peças

private struct PickerCheck: View {
    let mark: PlaylistSelection.Mark

    var body: some View {
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(mark == .none ? Color.secondary : Color.accentColor)
    }

    private var symbol: String {
        switch mark {
        case .none: return "circle"
        case .some: return "minus.circle.fill"
        case .all: return "checkmark.circle.fill"
        }
    }
}

private struct PickerSongRow: View {
    let track: DriveItem
    var subtitle: String? = nil
    @Binding var selection: PlaylistSelection

    var body: some View {
        let isInside = selection.isKnown(track)
        let isMarked = selection.isMarked(track)
        Button { selection.toggle(track) } label: {
            HStack(spacing: 12) {
                PickerCheck(mark: isMarked ? .all : .none)
                LibraryTrackRow(track: track, subtitle: isInside ? "Já está na playlist" : subtitle)
            }
        }
        .buttonStyle(.plain)
        .disabled(isInside)
        .opacity(isInside ? 0.45 : 1)
        .accessibilityAddTraits(isMarked ? .isSelected : [])
    }
}

/// O círculo marca o álbum inteiro; o resto da linha abre as músicas dele.
private struct PickerAlbumRow: View {
    let album: AlbumGroup
    @Binding var selection: PlaylistSelection
    let onFinish: () -> Void

    var body: some View {
        let mark = selection.mark(of: album.tracks)
        let allInside = album.tracks.allSatisfy(selection.isKnown)
        NavigationLink {
            PickerAlbumPage(album: album, selection: $selection, onFinish: onFinish)
        } label: {
            HStack(spacing: 12) {
                Button { selection.toggle(album.tracks) } label: {
                    PickerCheck(mark: mark)
                        .frame(minWidth: 28, minHeight: 46)
                        .contentShape(Rectangle())
                }
                // Estilo próprio: assim o toque no círculo não abre o álbum.
                .buttonStyle(.borderless)
                .disabled(allInside)
                .opacity(allInside ? 0.45 : 1)
                .accessibilityLabel(mark == .all ? "Desmarcar o álbum" : "Marcar o álbum inteiro")
                ArtworkView(
                    filename: album.artworkFilename, size: .thumb, cornerRadius: 8, symbolName: "square.stack.fill"
                )
                .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.title)
                        .lineLimit(1)
                    Text(detail(allInside: allInside))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func detail(allInside: Bool) -> String {
        if allInside { return "Já está na playlist" }
        var parts = [album.artist, Plural.count(album.tracks.count, "música", "músicas")]
        // Álbum separado em Atmos e outros: o título é igual nas duas metades.
        if album.part != nil { parts.append(OctoFormat.albumBadge(for: album) ?? "Estéreo") }
        return parts.joined(separator: " · ")
    }
}

private struct PickerSectionHeader: View {
    let title: String
    let tracks: [DriveItem]
    @Binding var selection: PlaylistSelection

    var body: some View {
        HStack {
            Text(title)
                .lineLimit(1)
            Spacer()
            if !tracks.allSatisfy(selection.isKnown) {
                Button(selection.mark(of: tracks) == .all ? "Desmarcar todas" : "Marcar todas") {
                    selection.toggle(tracks)
                }
                .font(.subheadline)
            }
        }
        .textCase(nil)
    }
}

extension View {
    /// Botão de concluir, igual em todas as páginas da escolha: dá para terminar de dentro de um álbum.
    fileprivate func playlistPickerBar(count: Int, action: @escaping () -> Void) -> some View {
        safeAreaInset(edge: .bottom) {
            if count > 0 {
                Button(action: action) {
                    Text("Adicionar \(Plural.count(count, "música", "músicas"))")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(.systemBackground))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
        }
    }
}
