import SwiftUI
import TipKit

/// Aba "Estúdio": o que não é música comum da Biblioteca e tem player próprio.
/// - pares 7.1.4 do Cavernize ("[7.1.4 base]" + "[7.1.4 alturas]"), tocados como uma faixa de 12 canais;
/// - músicas em stems ("[stems]"), uma faixa por instrumento, para ir tirando instrumentos.
/// Os dois aparecem juntos, cada álbum com o seu selo: o app sabe o que é cada um.
struct Surround714View: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var mainPlayer
    @Environment(Surround714Player.self) private var player
    @Environment(StemsPlayer.self) private var stemsPlayer
    @Namespace private var albumZoom
    var onOpen714Player: () -> Void = {}
    var onOpenStemsPlayer: () -> Void = {}
    @State private var pendingDelete: Surround714Pair?
    @State private var pendingStemsDelete: StemsTrack?
    @State private var studioAlbums: [StudioAlbum] = []
    @State private var studioSongs: [StudioSong] = []
    @State private var sortedPairs: [Surround714Pair] = []
    @State private var sortedStemsTracks: [StemsTrack] = []
    @AppStorage("s714.grouping") private var grouping: Grouping = .albums
    @AppStorage("studio.sort") private var sort: StudioSort = .recent

    /// Ordem do Estúdio: começa nos adicionados mais recentemente (o que acabou de chegar
    /// é o que se quer ouvir); a alfabética fica no menu.
    enum StudioSort: String, CaseIterable, Identifiable {
        case recent, title
        var id: String { rawValue }
        var label: String { self == .recent ? "Adicionados recentemente" : "Ordem alfabética" }
        var symbol: String { self == .recent ? "clock" : "textformat" }
    }

    /// Data mais recente em que um arquivo entrou no app (sem data: vai para o fim).
    private static func latest(_ items: [DriveItem]) -> Date {
        LibrarySorting.latest(items)
    }

    private static func less(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }

    enum Grouping: String, CaseIterable, Identifiable {
        case albums = "Álbuns"
        case songs = "Músicas"
        case tracks = "Faixas"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .albums: return "square.grid.2x2"
            case .songs: return "music.note.list"
            case .tracks: return "list.bullet"
            }
        }
    }

    /// Um álbum do Estúdio: 7.1.4 ou stems.
    private enum StudioAlbum: Identifiable {
        case surround(Surround714Album)
        case stems(StemsAlbum)

        var id: String {
            switch self {
            case .surround(let a): return "714|" + a.id
            case .stems(let a): return "stems|" + a.id
            }
        }
        var title: String {
            switch self {
            case .surround(let a): return a.title
            case .stems(let a): return a.title
            }
        }
        var artist: String {
            switch self {
            case .surround(let a): return a.artist
            case .stems(let a): return a.artist
            }
        }
        var addedAt: Date {
            switch self {
            case .surround(let a): return Surround714View.latest(a.pairs.flatMap { [$0.base, $0.heights] })
            case .stems(let a): return Surround714View.latest(a.tracks.map(\.item))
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
            studioAlbums = makeStudioAlbums()
        case .songs:
            studioSongs = makeStudioSongs()
        case .tracks:
            sortedPairs = makeSortedPairs()
            sortedStemsTracks = makeSortedStemsTracks()
        }
    }

    private func makeStudioAlbums() -> [StudioAlbum] {
        let byTitle: (StudioAlbum, StudioAlbum) -> Bool = { a, b in
            if a.title != b.title { return Self.less(a.title, b.title) }
            return Self.less(a.artist, b.artist)
        }
        let all = offline.surroundAlbums.map(StudioAlbum.surround) + offline.stemsAlbums.map(StudioAlbum.stems)
        switch sort {
        case .title:
            return all.sorted(by: byTitle)
        case .recent:
            return all.sorted { a, b in
                let da = a.addedAt, db = b.addedAt
                return da != db ? da > db : byTitle(a, b)
            }
        }
    }

    /// Uma música do Estúdio na lista única ("Músicas"): 7.1.4 ou stems.
    private enum StudioSong: Identifiable {
        case surround(Surround714Pair)
        case stems(StemsTrack)

        var id: String {
            switch self {
            case .surround(let p): return "714|" + p.id
            case .stems(let t): return "stems|" + t.id
            }
        }
        var title: String {
            switch self {
            case .surround(let p): return p.title
            case .stems(let t): return t.title
            }
        }
        var artist: String {
            switch self {
            case .surround(let p): return p.artist
            case .stems(let t): return t.artist
            }
        }
        var addedAt: Date {
            switch self {
            case .surround(let p): return Surround714View.latest([p.base, p.heights])
            case .stems(let t): return Surround714View.latest([t.item])
            }
        }
    }

    private func makeStudioSongs() -> [StudioSong] {
        let byTitle: (StudioSong, StudioSong) -> Bool = { a, b in
            let t = a.title.localizedStandardCompare(b.title)
            if t != .orderedSame { return t == .orderedAscending }
            let ar = a.artist.localizedStandardCompare(b.artist)
            if ar != .orderedSame { return ar == .orderedAscending }
            return a.id < b.id
        }
        let all = offline.surroundPairs.map(StudioSong.surround) + offline.stemsAlbums.flatMap(\.tracks).map(StudioSong.stems)
        switch sort {
        case .title:
            return all.sorted(by: byTitle)
        case .recent:
            return all.sorted { a, b in
                let da = a.addedAt, db = b.addedAt
                return da != db ? da > db : byTitle(a, b)
            }
        }
    }

    /// Faixas 7.1.4 e de stems na ordem escolhida (aba "Faixas").
    private func makeSortedPairs() -> [Surround714Pair] {
        switch sort {
        case .title: return offline.surroundPairs.sorted { Self.less($0.title, $1.title) }
        case .recent:
            return offline.surroundPairs.sorted { a, b in
                let da = Self.latest([a.base, a.heights]), db = Self.latest([b.base, b.heights])
                return da != db ? da > db : Self.less(a.title, b.title)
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

    /// Menu de filtro nativo, como o do app Música/Fotos: o que mostrar e em que ordem.
    /// Substitui o seletor segmentado que ficava no topo da lista.
    private var filterMenu: some View {
        Menu {
            Picker("Mostrar", selection: $grouping) {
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

    /// Embaixo do título: o que está aparecendo e em que ordem.
    private var subtitle: String {
        "\(grouping.rawValue) · \(sort == .recent ? "Recentes" : "A–Z")"
    }

    private var isEmpty: Bool {
        offline.surroundPairs.isEmpty && offline.stemsTracks.isEmpty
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
                        orphansSection
                            .listRowBackground(StudioTheme.surface)
                    }
                    .scrollContentBackground(.hidden)
                    .background { StudioBackground() }
                } else if grouping == .albums {
                    ScrollView {
                        VStack(spacing: 14) {
                            LazyVGrid(columns: albumColumns, spacing: 20) {
                                ForEach(studioAlbums) { album in
                                    switch album {
                                    case .surround(let a):
                                        let surroundPlayer = player
                                        NavigationLink {
                                            StudioAlbumDetailView(
                                                badge: .surround,
                                                fallbackAccent: StudioTheme.surroundAccent,
                                                liveAlbum: { offline in
                                                    let live = offline.surroundAlbums.first { $0.id == a.id }
                                                    return StudioAlbumSnapshot(
                                                        title: live?.title ?? a.title,
                                                        artist: live?.artist ?? a.artist,
                                                        artworkFilename: live?.artworkFilename ?? a.artworkFilename,
                                                        items: live?.pairs ?? []
                                                    )
                                                },
                                                itemTitle: \.title,
                                                itemTrackNumber: \.base.trackNumber,
                                                itemDuration: \.duration,
                                                isCurrent: { $0.isSame(as: surroundPlayer.current) },
                                                isPlaying: { surroundPlayer.isPlaying },
                                                onPlay: play,
                                                onDelete: { pendingDelete = $0 }
                                            )
                                            .navigationTransition(.zoom(sourceID: album.id, in: albumZoom))
                                        } label: {
                                            AlbumCard(title: a.title, artist: a.artist,
                                                      artworkFilename: a.artworkFilename, badge: .surround,
                                                      zoomID: album.id, zoomNamespace: albumZoom)
                                        }
                                        .buttonStyle(.plain)
                                    case .stems(let a):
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
                                            .navigationTransition(.zoom(sourceID: album.id, in: albumZoom))
                                        } label: {
                                            AlbumCard(title: a.title, artist: a.artist,
                                                      artworkFilename: a.artworkFilename, badge: .stems,
                                                      zoomID: album.id, zoomNamespace: albumZoom)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            if !offline.surroundOrphans.isEmpty {
                                Label("\(offline.surroundOrphans.count) arquivo(s) sem a outra metade · veja em Faixas", systemImage: "exclamationmark.triangle")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    }
                    .background { StudioBackground() }
                } else if grouping == .songs {
                    let songs = studioSongs
                    let stemsList = offline.stemsAlbums.flatMap(\.tracks)
                    List {
                        Section {
                            ForEach(songs) { song in
                                switch song {
                                case .surround(let pair):
                                    pairButton(pair, in: offline.surroundPairs)
                                        .listRowBackground(StudioTheme.surface)
                                case .stems(let track):
                                    stemsButton(track, in: stemsList)
                                        .listRowBackground(StudioTheme.surface)
                                }
                            }
                        } header: {
                            Text("\(songs.count) música(s)")
                        }
                        orphansSection
                            .listRowBackground(StudioTheme.surface)
                    }
                    .scrollContentBackground(.hidden)
                    .background { StudioBackground() }
                } else {
                    List {
                        if !offline.surroundPairs.isEmpty {
                            let pairs = sortedPairs
                            Section {
                                ForEach(pairs) { pair in
                                    pairButton(pair, in: pairs)
                                        .listRowBackground(StudioTheme.surface)
                                }
                            } header: {
                                Text("7.1.4 · \(offline.surroundPairs.count) faixa(s)")
                            }
                        }
                        if !offline.stemsTracks.isEmpty {
                            let list = sortedStemsTracks
                            Section {
                                ForEach(list) { track in
                                    stemsButton(track, in: list)
                                        .listRowBackground(StudioTheme.surface)
                                }
                            } header: {
                                Text("Stems · \(list.count) faixa(s)")
                            }
                        }
                        orphansSection
                            .listRowBackground(StudioTheme.surface)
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
            // Cor própria do Estúdio (botões, menu, seleção), separada do resto do app.
            .tint(StudioTheme.accent)
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: studioListKey, initial: true) { _, _ in
            refreshStudioLists()
        }
        .confirmationDialog(
            "Apagar os dois arquivos desta faixa do iPhone?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { pair in
            Button("Apagar \(pair.title)", role: .destructive) {
                player.forget(pair)
                offline.delete([pair.base, pair.heights])
                pendingDelete = nil
            }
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

    private func play(_ pair: Surround714Pair, _ list: [Surround714Pair]) {
        player.play(pair, in: list)
        onOpen714Player()
    }

    private func playStems(_ track: StemsTrack, _ list: [StemsTrack]) {
        stemsPlayer.play(track, in: list)
        onOpenStemsPlayer()
    }


    private func pairButton(_ pair: Surround714Pair, in list: [Surround714Pair]) -> some View {
        Button {
            play(pair, list)
        } label: {
            StudioTrackRow(
                artworkFilename: pair.base.artworkFilename,
                title: pair.title,
                artist: pair.artist,
                badge: .surround,
                bytes: pair.totalBytes,
                isCurrent: pair.isSame(as: player.current)
            )
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button(role: .destructive) {
                pendingDelete = pair
            } label: {
                Label("Apagar", systemImage: "trash")
            }
        }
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
                Label("Nada no Estúdio ainda", systemImage: "slider.horizontal.3")
                    .font(.headline)
                Text("**7.1.4:** no Cavernize do Mac, escolha o formato **7.1.4 para o Drive71**. Ele gera dois FLACs, \"… [7.1.4 base]\" e \"… [7.1.4 alturas]\". Envie os dois para o app.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("**Stems:** no Mac, rode `tools/octo-stems.py` na pasta dos stems. Ele gera um \"… [stems].m4a\" por música. Envie para o app.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var orphansSection: some View {
        if !offline.surroundOrphans.isEmpty {
            Section {
                ForEach(offline.surroundOrphans) { item in
                    Label(item.name, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .swipeActions {
                            Button(role: .destructive) {
                                offline.delete(item)
                            } label: {
                                Label("Apagar", systemImage: "trash")
                            }
                        }
                }
            } header: {
                Text("Falta a outra metade")
            } footer: {
                Text("Cada faixa precisa dos dois arquivos com o mesmo nome antes da marca [7.1.4 …].")
            }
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var tint: Color?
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

    private var accent: Color {
        ArtworkTint.readable(tint, dark: colorScheme == .dark) ?? Color.accentColor
    }

    private static let paneTransition: AnyTransition = .asymmetric(
        insertion: .scale(scale: 0.92).combined(with: .opacity)
            .animation(.spring(response: 0.4, dampingFraction: 0.85).delay(0.1)),
        removal: .opacity.animation(.easeOut(duration: 0.1))
    )

    // Mesmo desenho do "Tocando agora": quadrado (Capa | Palco), botões do Palco, título,
    // selo + seletor, progresso, controles grandes sem círculo e a barra de vidro embaixo.
    var body: some View {
        @Bindable var player = player
        VStack(spacing: 0) {
            Spacer(minLength: 8)

            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 400, maxHeight: 400)
                .overlay {
                    ZStack {
                        if panel == .palco {
                            LiveChannelStage(
                                meter: player.meter,
                                labels: player.labels,
                                muted: player.mutedChannels,
                                isPlaying: player.isPlaying,
                                onTap: { player.toggleMute(channel: $0); StageTip.done() },
                                onLongPress: { player.solo(channel: $0); StageTip.done() }
                            )
                            .padding(6)
                            .transition(Self.paneTransition)
                        } else {
                            ArtworkView(image: artwork, cornerRadius: 14)
                                .aspectRatio(1, contentMode: .fit)
                                .scaleEffect(player.isPlaying ? 1.0 : 0.9)
                                .shadow(
                                    color: tint.map { $0.opacity(player.isPlaying ? 0.55 : 0.25) } ?? Color.black.opacity(player.isPlaying ? 0.32 : 0.14),
                                    radius: player.isPlaying ? 32 : 12,
                                    y: player.isPlaying ? 16 : 6
                                )
                                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: player.isPlaying)
                                .transition(Self.paneTransition)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: panelRaw)

            if panel == .palco {
                VStack(spacing: 8) {
                    TipView(StageTip())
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
                    }
                    .foregroundStyle(.primary)
                }
                .font(.caption)
                .padding(.top, 8)
                .animation(.easeInOut(duration: 0.2), value: player.isMixerTouched)
            }

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.current?.title ?? "Nenhuma faixa")
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(player.current?.artist ?? "")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 24)

            // Selo do formato + seletor de saída, no lugar de "Áudio Espacial" + Espacial | Estéreo.
            HStack(spacing: 10) {
                PlayerFormatBadge(icon: "hifispeaker.2.fill", title: "7.1.4", detail: "12 canais", accent: accent)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                GlassSegmented(
                    options: [(Surround714Player.Mode.headphones3D, "3D"), (.system, "Sistema")],
                    selection: $player.mode,
                    tint: tint
                )
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Saída")
                .accessibilityHint(player.mode == .headphones3D
                    ? "O app posiciona as 12 caixas em volta de você, com as 4 alturas por cima."
                    : "Os 12 canais vão para o iOS como 7.1.4 e o sistema decide como tocar.")
            }
            .padding(.top, 12)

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

            PlayerProgressSection(
                clock: player.clock,
                duration: player.duration,
                accent: accent
            ) { player.seek(to: $0) }
            .padding(.top, 16)

            PlayerTransportControls(
                isPlaying: player.isPlaying,
                onPrevious: { player.previous() },
                onPlayPause: { player.togglePlayPause() },
                onNext: { player.next() }
            )
            .padding(.top, 14)

            Spacer(minLength: 16)

            StudioPanelBar(
                titles: Panel.allCases.map(\.title),
                selected: Panel.allCases.firstIndex(of: panel) ?? 1,
                tint: tint
            ) { index in
                panelRaw = Panel.allCases[index].rawValue
            }
            .padding(.bottom, 10)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ArtworkBlurBackground(artwork: artwork, fallbackTint: tint, darker: true)
        }
        .task(id: player.current?.id) {
            tint = offline.artworkTint(for: player.current?.base.artworkFilename).map { ArtworkTint.stableSRGB(Color($0)) }
        }
        .onAppear {
            syncMetering(panel == .palco)
        }
        .onDisappear {
            syncMetering(false)
        }
        .onChange(of: panelRaw) { _, _ in
            syncMetering(panel == .palco)
        }
        .navigationBarBackButtonHidden(true)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                // Seta para baixo, como no app Música: a tela fecha descendo (ou puxando).
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                }
                .accessibilityLabel("Fechar")
            }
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
