import SwiftUI

/// Aba "Estúdio": músicas em stems ("[stems]"), uma faixa por instrumento, para ir tirando instrumentos.
struct StudioView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(StemsPlayer.self) private var stemsPlayer
    @Namespace private var albumZoom
    var onOpenStemsPlayer: () -> Void = {}
    @State private var pendingStemsDelete: StemsTrack?
    @State private var sortedAlbums: [StemsAlbum] = []
    @State private var sortedStemsTracks: [StemsTrack] = []
    @AppStorage("s714.grouping") private var groupingRaw: String = Grouping.albums.rawValue
    @AppStorage("studio.sort") private var sort: StudioSort = .recent

    private var grouping: Grouping {
        Grouping(rawValue: groupingRaw) ?? .albums
    }

    private var groupingBinding: Binding<Grouping> {
        Binding(get: { grouping }, set: { groupingRaw = $0.rawValue })
    }

    /// Ordem do Estúdio: começa nos adicionados mais recentemente (o que acabou de chegar
    /// é o que se quer ouvir); a alfabética fica no menu.
    enum StudioSort: String, CaseIterable, Identifiable {
        case recent, title
        var id: String { rawValue }
        var label: String { self == .recent ? "Adicionados recentemente" : "Ordem alfabética" }
        var symbol: String { self == .recent ? "clock" : "textformat" }
    }

    private static func latest(_ items: [DriveItem]) -> Date {
        LibrarySorting.latest(items)
    }

    private static func less(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }

    enum Grouping: String, CaseIterable, Identifiable {
        case albums = "Álbuns"
        case tracks = "Faixas"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .albums: return "rectangle.grid.1x2"
            case .tracks: return "list.bullet"
            }
        }
    }

    private struct StudioListKey: Hashable {
        let revision: Int
        let sort: StudioSort
        let grouping: Grouping
    }

    private var studioListKey: StudioListKey {
        StudioListKey(revision: offline.libraryRevision, sort: sort, grouping: grouping)
    }

    private func refreshStudioLists() {
        switch grouping {
        case .albums:
            sortedAlbums = makeSortedAlbums()
        case .tracks:
            sortedStemsTracks = makeSortedStemsTracks()
        }
    }

    private func makeSortedAlbums() -> [StemsAlbum] {
        let byTitle: (StemsAlbum, StemsAlbum) -> Bool = { a, b in
            if a.title != b.title { return Self.less(a.title, b.title) }
            return Self.less(a.artist, b.artist)
        }
        switch sort {
        case .title:
            return offline.stemsAlbums.sorted(by: byTitle)
        case .recent:
            return offline.stemsAlbums.sorted { a, b in
                let da = Self.latest(a.tracks.map(\.item))
                let db = Self.latest(b.tracks.map(\.item))
                return da != db ? da > db : byTitle(a, b)
            }
        }
    }

    private func makeSortedStemsTracks() -> [StemsTrack] {
        let list = offline.stemsAlbums.flatMap(\.tracks)
        switch sort {
        case .title: return list.sorted { Self.less($0.title, $1.title) }
        case .recent:
            return list.sorted { a, b in
                let da = a.item.addedAt ?? .distantPast, db = b.item.addedAt ?? .distantPast
                return da != db ? da > db : Self.less(a.title, b.title)
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("Mostrar", selection: groupingBinding) {
                ForEach(Grouping.allCases) { g in
                    Label(g.rawValue, systemImage: g.symbol).tag(g)
                }
            }
            .pickerStyle(.inline)
            Section("Ordenar por") {
                Picker("Ordenar por", selection: $sort) {
                    ForEach(StudioSort.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
        }
        .accessibilityLabel("Mostrar e ordenar")
    }

    private var isEmpty: Bool {
        offline.stemsTracks.isEmpty
    }

    var body: some View {
        NavigationStack {
            Group {
                if isEmpty {
                    List { emptySection }
                } else if grouping == .albums {
                    ScrollView {
                        LazyVStack(spacing: 28) {
                            ForEach(sortedAlbums) { album in
                                StudioShelf(
                                    album: album,
                                    zoomNamespace: albumZoom,
                                    onPlay: { playStems($0, album.tracks) },
                                    onDelete: { pendingStemsDelete = $0 },
                                    albumPage: { albumPage(album) }
                                )
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                    }
                } else {
                    let list = sortedStemsTracks
                    List {
                        Section {
                            ForEach(list) { track in
                                stemsButton(track, in: list)
                            }
                        } header: {
                            Text("Stems · \(list.count) faixa(s)")
                        }
                    }
                }
            }
            .navigationTitle("Estúdio")
            .toolbar {
                // Só o título grande muda de letra. O pequeno, ao rolar, é o do sistema: com um próprio
                // aqui ele ficava sempre visível e o nome aparecia duas vezes.
                ToolbarItem(placement: .largeTitle) {
                    Text("Estúdio")
                        .font(StudioTheme.titleFont)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !isEmpty {
                    ToolbarItem(placement: .topBarTrailing) { filterMenu }
                }
            }
            // Sem a faixa com borda marcada no topo: o conteúdo só esmaece sob a barra.
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .onChange(of: studioListKey, initial: true) { _, _ in
            refreshStudioLists()
        }
        .confirmationDialog(
            "Apagar esta música em stems do iPhone?",
            isPresented: Binding(get: { pendingStemsDelete != nil }, set: { if !$0 { pendingStemsDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingStemsDelete
        ) { track in
            Button("Apagar \(track.title)", role: .destructive) {
                stemsPlayer.forget(track)
                offline.delete([track.item])
                pendingStemsDelete = nil
            }
        }
    }

    private func albumPage(_ album: StemsAlbum) -> some View {
        let activeStemsPlayer = stemsPlayer
        return StudioAlbumDetailView(
            badge: .stems,
            liveAlbum: { offline in
                let live = offline.stemsAlbums.first { $0.id == album.id }
                return StudioAlbumSnapshot(
                    title: live?.title ?? album.title,
                    artist: live?.artist ?? album.artist,
                    artworkFilename: live?.artworkFilename ?? album.artworkFilename,
                    items: live?.tracks ?? []
                )
            },
            itemTitle: \.title,
            itemTrackNumber: \.item.trackNumber,
            itemDuration: \.duration,
            isCurrent: { $0.isSame(as: activeStemsPlayer.current) },
            isPlaying: { activeStemsPlayer.isPlaying },
            onPlay: playStems,
            onDelete: { pendingStemsDelete = $0 }
        )
        .navigationTransition(.zoom(sourceID: album.id, in: albumZoom))
    }

    private func playStems(_ track: StemsTrack, _ list: [StemsTrack]) {
        stemsPlayer.play(track, in: list)
        onOpenStemsPlayer()
    }

    private func stemsButton(_ track: StemsTrack, in list: [StemsTrack]) -> some View {
        Button {
            playStems(track, list)
        } label: {
            StudioTrackRow(
                artworkFilename: track.item.artworkFilename,
                title: track.title,
                artist: track.artist,
                badge: .stems,
                bytes: track.bytes,
                isCurrent: track.isSame(as: stemsPlayer.current)
            )
        }
        .buttonStyle(.plain)
        .swipeActions {
            // Sem role .destructive: ele tira a linha da lista na hora, mas a faixa só sai dos
            // dados depois da confirmação; a lista fica fora de sincronia e o app pode fechar.
            Button {
                pendingStemsDelete = track
            } label: {
                Label("Apagar", systemImage: "trash")
            }
            .tint(.red)
        }
    }

    private var emptySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label("Nenhum stem no Estúdio ainda", systemImage: "slider.horizontal.3")
                    .font(.headline)
                Text("**Stems:** no Mac, rode `tools/octo-stems.py` na pasta dos stems. Ele gera um \"… [stems].m4a\" por música. Envie para o app.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
        }
    }
}
