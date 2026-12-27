import SwiftUI

/// Linha simples de faixa (capa, título, subtítulo e selo de canais).
struct LibraryTrackRow: View {
    @Environment(AudioPlayerManager.self) private var player
    let track: DriveItem
    var title: String? = nil
    var subtitle: String? = nil
    /// Selo à direita, no lugar do formato do arquivo.
    var badge: String? = nil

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
            Text(badge ?? track.channelBadge ?? track.formatBadge)
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(track.channelBadge == nil ? 0.08 : 0.16), in: Capsule())
                .foregroundStyle(track.channelBadge == nil ? Color.secondary : Color.accentColor)
        }
        .contentShape(Rectangle())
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
            ? offline.versionGroups.filter { matches($0.title) || matches($0.artist) }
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
                            ForEach(matchedVersionGroups.prefix(scope == .songs ? 100 : 4)) { group in
                                NavigationLink(destination: VersionDetailView(groupID: group.id)) {
                                    VersionGroupRow(group: group)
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
                                .contextMenu {
                                    QueueContextMenu(track: track)
                                    AddToPlaylistButton(tracks: [track], actions: $trackActions)
                                }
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
