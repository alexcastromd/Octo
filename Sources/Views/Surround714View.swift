import SwiftUI
import TipKit

/// Aba "Estúdio": músicas em stems ("[stems]"), uma faixa por instrumento, para ir tirando instrumentos.
/// As faixas 7.1.4 agora vivem naturalmente na Biblioteca junto das outras músicas multicanal.
struct Surround714View: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(StemsPlayer.self) private var stemsPlayer
    @Namespace private var albumZoom
    var onOpenStemsPlayer: () -> Void = {}
    @State private var pendingStemsDelete: StemsTrack?
    @State private var trackActions = TrackActionState()
    @State private var sortedAlbums: [StemsAlbum] = []
    @State private var sortedStemsTracks: [StemsTrack] = []
    @State private var searchText = ""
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
        let query: String
    }

    private var studioListKey: StudioListKey {
        StudioListKey(revision: offline.libraryRevision, sort: sort, grouping: grouping, query: query)
    }

    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Cada palavra pode estar num campo diferente ("jao santo" acha "Santo", de Jão).
    private func matches(_ track: StemsTrack) -> Bool {
        let fields = [track.title, track.artist, track.albumTitle, track.item.name]
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            fields.contains { $0.localizedStandardContains(word) }
        }
    }

    private func refreshStudioLists() {
        // Buscando, sempre a lista de músicas: a prateleira mostra só duas ou três de cada álbum e a
        // encontrada podia ficar escondida em "Mais N".
        guard query.isEmpty else {
            sortedStemsTracks = makeSortedStemsTracks().filter(matches)
            return
        }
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
                } else if grouping == .albums && query.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 28) {
                            ForEach(sortedAlbums) { album in
                                StudioShelf(
                                    album: album,
                                    zoomNamespace: albumZoom,
                                    onPlay: { playStems($0, album.tracks) },
                                    onDelete: deleteStems,
                                    actions: $trackActions,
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
                            if !list.isEmpty { Text(Plural.count(list.count, "música", "músicas")).textCase(nil) }
                        }
                    }
                    // O mesmo fundo da visualização por álbuns (e da Biblioteca).
                    .listStyle(.plain)
                }
            }
            // Sempre à vista. Na gaveta de cima: sem isso o iOS 26 põe o campo junto do mini player.
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Música, artista ou álbum"
            )
            .overlay {
                if !query.isEmpty && !offline.stemsTracks.contains(where: matches) {
                    ContentUnavailableView.search(text: query)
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
        .trackActionSheets($trackActions)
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
            itemFile: \.item,
            itemTitle: \.title,
            itemTrackNumber: \.item.trackNumber,
            itemDuration: \.duration,
            isCurrent: { $0.isSame(as: activeStemsPlayer.current) },
            isPlaying: { activeStemsPlayer.isPlaying },
            onPlay: playStems,
            itemMenu: { StudioTrackMenu(track: $0, actions: $trackActions) },
            onDelete: deleteStems
        )
        .navigationTransition(.zoom(sourceID: album.id, in: albumZoom))
    }

    private func deleteStems(_ track: StemsTrack) {
        stemsPlayer.forget(track)
        offline.delete([track.item])
    }

    private func playStems(_ track: StemsTrack, _ list: [StemsTrack]) {
        stemsPlayer.play(track, in: list)
        onOpenStemsPlayer()
    }

    private func stemsButton(_ track: StemsTrack, in list: [StemsTrack]) -> some View {
        Button {
            playStems(track, list)
        } label: {
            StudioTrackRow(track: track)
        }
        .buttonStyle(.plain)
        .confirmDelete("Apagar “\(track.title)” do iPhone?", isPresented: $pendingStemsDelete.isRow(track)) {
            deleteStems(track)
        }
        .contextMenu {
            StudioTrackMenu(track: track, actions: $trackActions)
            StudioDeleteButton { pendingStemsDelete = track }
        }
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
                Label("Nenhum stem no Estúdio ainda", systemImage: "guitars.fill")
                    .font(.headline)
                Text("**Stems:** no Mac, rode `tools/octo-stems.py` na pasta dos stems. Ele gera um \"… [stems].m4a\" por música. Envie para o app.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
        }
    }
}

/// Player of the 7.1.4 area: artwork, Palco with the 12 speakers, progress and controls.
struct Surround714PlayerView: View {
    @Environment(Surround714Player.self) private var player
    @State private var isMetering = false
    /// Capa ou Palco no quadrado do meio, como no player principal. Lembrado entre aberturas.
    @AppStorage("s714.panel") private var panelRaw = Panel.palco.rawValue

    enum Panel: String, CaseIterable, Identifiable {
        case capa, palco
        var id: String { rawValue }
        var title: String { self == .capa ? "Capa" : "Palco" }
    }

    private var panel: Panel { Panel(rawValue: panelRaw) ?? .palco }

    var body: some View {
        FullPlayerLayout(
            artwork: player.artwork,
            title: player.current?.title ?? "Nenhuma faixa",
            subtitle: player.current?.artist ?? "",
            isPlaying: player.isPlaying,
            showAlternatePanel: panel == .palco,
            clock: player.clock,
            duration: player.duration,
            onSeek: { player.seek(to: $0) },
            onPrevious: { player.previous() },
            onPlayPause: { player.togglePlayPause() },
            onNext: { player.next() },
            panelTitles: Panel.allCases.map(\.title),
            selectedPanelIndex: Panel.allCases.firstIndex(of: panel) ?? 1,
            onSelectPanel: { index in
                panelRaw = Panel.allCases[index].rawValue
            },
            alternatePanel: {
                LiveChannelStage(
                    meter: player.meter,
                    labels: player.labels,
                    muted: player.mutedChannels,
                    isPlaying: player.isPlaying,
                    onTap: { player.toggleMute(channel: $0); StageTip.done() },
                    onLongPress: { player.solo(channel: $0); StageTip.done() }
                )
                .padding(6)
            },
            underStage: {
                if panel == .palco {
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            ChannelPresetButton(
                                labels: player.labels,
                                activeID: player.activePresetID,
                                hasEdits: player.isMixerTouched,
                                onApply: { player.applyPreset($0) },
                                onClear: { player.resetMixer() }
                            )
                            .popoverTip(StageTip(), arrowEdge: .bottom)

                            if player.isMixerTouched {
                                StageResetButton { player.resetMixer() }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    .font(.caption)
                    .padding(.top, 8)
                    .animation(.easeInOut(duration: 0.2), value: player.isMixerTouched)
                }
            },
            formatRow: {
                HStack(spacing: 10) {
                    PlayerFormatBadge(icon: "hifispeaker.2.fill", title: "7.1.4", detail: "12 canais")
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    Picker("Saída", selection: Binding(get: { player.mode }, set: { player.mode = $0 })) {
                        Text("3D").tag(Surround714Player.Mode.headphones3D)
                        Text("Sistema").tag(Surround714Player.Mode.system)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Saída")
                    .accessibilityHint(player.mode == .headphones3D
                        ? "O app posiciona as 12 caixas em volta de você, com as 4 alturas por cima."
                        : "Os 12 canais vão para o iOS como 7.1.4 e o sistema decide como tocar.")
                }
            },
            notices: {
                if player.isMixerTouched && panel != .palco {
                    StageEditsNotice(mutedCount: player.mutedChannels.count) { panelRaw = Panel.palco.rawValue }
                }

                if player.fellBackFrom3D {
                    Label("O modo 3D falhou na última vez e foi trocado por Sistema.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }

                if let error = player.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }
            },
            secondaryControls: {
                EmptyView()
            },
            barTrailing: {
                EmptyView()
            }
        )
        .onAppear {
            syncMetering(panel == .palco)
        }
        .onDisappear {
            syncMetering(false)
        }
        .onChange(of: panelRaw) { _, _ in
            syncMetering(panel == .palco)
        }
    }

    private func syncMetering(_ shouldMeter: Bool) {
        if shouldMeter && !isMetering {
            player.beginMetering()
            isMetering = true
        } else if !shouldMeter && isMetering {
            player.endMetering()
            isMetering = false
        }
    }
}
