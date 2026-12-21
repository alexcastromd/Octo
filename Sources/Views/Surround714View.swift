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
            case .albums: return "square.grid.2x2"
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

    private var subtitle: String {
        "\(grouping.rawValue) · \(sort == .recent ? "Recentes" : "A–Z")"
    }

    private var isEmpty: Bool {
        offline.stemsTracks.isEmpty
    }

    private let albumColumns = [
        GridItem(.flexible(), spacing: 16),
        GridItem(.flexible(), spacing: 16)
    ]

    var body: some View {
        NavigationStack {
            Group {
                if isEmpty {
                    List {
                        emptySection
                            .listRowBackground(StudioTheme.surface)
                    }
                    .scrollContentBackground(.hidden)
                    .background { StudioBackground() }
                } else if grouping == .albums {
                    ScrollView {
                        LazyVGrid(columns: albumColumns, spacing: 20) {
                            ForEach(sortedAlbums) { a in
                                let activeStemsPlayer = stemsPlayer
                                NavigationLink {
                                    StudioAlbumDetailView(
                                        badge: .stems,
                                        fallbackAccent: StudioTheme.stemsAccent,
                                        liveAlbum: { offline in
                                            let live = offline.stemsAlbums.first { $0.id == a.id }
                                            return StudioAlbumSnapshot(
                                                title: live?.title ?? a.title,
                                                artist: live?.artist ?? a.artist,
                                                artworkFilename: live?.artworkFilename ?? a.artworkFilename,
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
                                    .navigationTransition(.zoom(sourceID: a.id, in: albumZoom))
                                } label: {
                                    AlbumCard(
                                        title: a.title,
                                        artist: a.artist,
                                        artworkFilename: a.artworkFilename,
                                        badge: .stems,
                                        zoomID: a.id,
                                        zoomNamespace: albumZoom
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    }
                    .background { StudioBackground() }
                } else {
                    let list = sortedStemsTracks
                    List {
                        Section {
                            ForEach(list) { track in
                                stemsButton(track, in: list)
                                    .listRowBackground(StudioTheme.surface)
                            }
                        } header: {
                            Text("Stems · \(list.count) faixa(s)")
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background { StudioBackground() }
                }
            }
            .navigationTitle("Estúdio")
            .toolbar {
                if !isEmpty {
                    ToolbarItem(placement: .topBarTrailing) { filterMenu }
                }
            }
            .navigationSubtitle(isEmpty ? "" : subtitle)
            .toolbarColorScheme(.dark, for: .navigationBar, .tabBar)
            .tint(StudioTheme.accent)
        }
        .environment(\.colorScheme, .dark)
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
            Button(role: .destructive) {
                pendingStemsDelete = track
            } label: {
                Label("Apagar", systemImage: "trash")
            }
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

/// Cartão de álbum do Estúdio, fiel ao iOS mas adaptado ao fundo grafite escuro.
private struct AlbumCard: View {
    @Environment(OfflineManager.self) private var offline
    let title: String
    let artist: String
    let artworkFilename: String?
    let badge: StudioBadge.Style
    let zoomID: String
    let zoomNamespace: Namespace.ID

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkView(
                image: offline.artworkImage(for: artworkFilename, size: .medium),
                cornerRadius: 10,
                symbolName: "square.stack.fill"
            )
            .aspectRatio(1, contentMode: .fit)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(StudioTheme.hairline, lineWidth: 0.75)
            )
            .matchedTransitionSource(id: zoomID, in: zoomNamespace)
            .overlay(alignment: .bottomTrailing) {
                StudioBadge(style: badge, overArtwork: true)
                    .padding(8)
            }
            .shadow(color: .black.opacity(0.35), radius: 8, y: 4)

            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(artist)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}


/// Player of the 7.1.4 area: artwork, Palco with the 12 speakers, progress and controls.
struct Surround714PlayerView: View {
    @Environment(Surround714Player.self) private var player
    @Environment(OfflineManager.self) private var offline
    @State private var isMetering = false
    /// Capa ou Palco no quadrado do meio, como no player principal. Lembrado entre aberturas.
    @AppStorage("s714.panel") private var panelRaw = Panel.palco.rawValue

    enum Panel: String, CaseIterable, Identifiable {
        case capa, palco
        var id: String { rawValue }
        var title: String { self == .capa ? "Capa" : "Palco" }
    }

    private var panel: Panel { Panel(rawValue: panelRaw) ?? .palco }

    private var artwork: UIImage? {
        player.current.flatMap { offline.artworkImage(for: $0.base.artworkFilename) }
    }

    var body: some View {
        @Bindable var player = player
        FullPlayerLayout(
            artwork: artwork,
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

                            Button {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                    player.resetMixer()
                                }
                            } label: {
                                Label("Restaurar", systemImage: "arrow.counterclockwise")
                                    .stageCapsule()
                                    .fixedSize()
                            }
                            .buttonStyle(.plain)
                            .opacity(player.isMixerTouched ? 1 : 0)
                            .disabled(!player.isMixerTouched)
                            .accessibilityHidden(!player.isMixerTouched)
                            .popoverTip(StageTip(), arrowEdge: .bottom)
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
                    Picker("Saída", selection: $player.mode) {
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
