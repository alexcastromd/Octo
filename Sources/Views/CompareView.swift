import SwiftUI

/// "Comparar com…": escolhe a segunda versão e abre o A/B. Uma folha só, com navegação.
struct CompareFlowView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss

    let first: DriveItem
    /// Versões já conhecidas (ex.: vindas de "Minhas versões"); senão, procura pelo critério abaixo.
    var suggested: [DriveItem]? = nil
    @State private var search = ""

    /// Outras versões da música: as de "Minhas versões"; sem elas, mesmo título, artista e
    /// álbum, o critério das faixas gêmeas. Duas "Saudade" de artistas diferentes não entram.
    private var sameSong: [DriveItem] {
        if let suggested { return suggested.filter { $0.id != first.id } }
        let known = offline.versionGroup(containing: first)?.library.filter { $0.id != first.id } ?? []
        if !known.isEmpty { return known }
        return offline.libraryTracks.filter { $0.id != first.id && Self.isSameSong(first, $0) }
    }

    /// Com artista e álbum nas duas: precisa bater título + artista + álbum.
    /// Se faltar artista ou álbum em alguma (ex.: importada só com o nome do arquivo):
    /// mesmo título e duração com até 3 s de diferença.
    private static func isSameSong(_ a: DriveItem, _ b: DriveItem) -> Bool {
        let complete = { (t: DriveItem) in t.metaArtist != nil && t.metaAlbum != nil }
        if complete(a) && complete(b) {
            return songKey(a) == songKey(b)
        }
        guard normalized(a.displayTitle) == normalized(b.displayTitle),
              let da = a.durationSeconds, let db = b.durationSeconds, da > 0, db > 0 else { return false }
        return abs(da - db) <= 3
    }

    private static func songKey(_ t: DriveItem) -> String {
        [t.displayTitle, t.displayArtist, t.displayAlbum].map(normalized).joined(separator: "\u{1F}")
    }

    private var others: [DriveItem] {
        let ids = Set(sameSong.map(\.id))
        let base = offline.libraryTracks.filter { $0.id != first.id && !ids.contains($0.id) }
        guard !search.isEmpty else { return base }
        return base.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(search)
                || $0.displayAlbum.localizedCaseInsensitiveContains(search)
                || $0.name.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    CompareTrackRow(track: first, detail: offline.twinLabel(for: first) ?? first.formatBadge)
                } header: {
                    Text("Versão A")
                }

                if !sameSong.isEmpty {
                    Section("Outras versões desta música") {
                        ForEach(sameSong) { track in
                            NavigationLink {
                                CompareView(a: first, b: track, onClose: { dismiss() })
                            } label: {
                                CompareTrackRow(track: track, detail: versionDetail(track))
                            }
                        }
                    }
                }

                Section(sameSong.isEmpty ? "Escolha a versão B" : "Outras faixas") {
                    ForEach(others) { track in
                        NavigationLink {
                            CompareView(a: first, b: track, onClose: { dismiss() })
                        } label: {
                            CompareTrackRow(track: track, detail: "\(track.displayAlbum) · \(track.formatBadge)")
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Buscar a versão B")
            .navigationTitle("Comparar com…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { dismiss() }
                }
            }
        }
    }

    /// "v12 Rear · 7.1 · Ariana Remixed": o que muda de uma versão para a outra.
    private func versionDetail(_ track: DriveItem) -> String {
        guard offline.versionGroup(containing: first)?.tracks.contains(where: { $0.id == track.id }) == true else {
            return offline.twinLabel(for: track) ?? Self.where_(track)
        }
        return [SongVersions.label(for: track), SongVersions.badge(for: track), SongVersions.detail(for: track, among: [first] + sameSong)]
            .joined(separator: " · ")
    }

    private static func normalized(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func where_(_ t: DriveItem) -> String {
        let folder = t.localRelativePath.map { ($0 as NSString).deletingLastPathComponent } ?? ""
        return folder.isEmpty ? t.formatBadge : "\(t.formatBadge) · \(folder)"
    }
}

private struct CompareTrackRow: View {
    let track: DriveItem
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(track.displayTitle)
                .lineLimit(1)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

/// A/B entre duas versões: as duas tocam juntas e a troca é no mesmo ponto.
struct CompareView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    @State private var compare = ComparePlayer()

    let a: DriveItem
    let b: DriveItem
    var onClose: (() -> Void)? = nil

    @State private var scrubValue: Double?

    private var tracks: [DriveItem] { [a, b] }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                HStack(spacing: 12) {
                    sideCard(0)
                    sideCard(1)
                }

                Button {
                    compare.toggleSide()
                } label: {
                    Label("Trocar para \(compare.selected == 0 ? "B" : "A")", systemImage: "arrow.left.arrow.right")
                        .font(.headline)
                        .foregroundStyle(Color(.systemBackground))
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)

                VStack(spacing: 6) {
                    Slider(
                        value: Binding(
                            get: { scrubValue ?? compare.currentTime },
                            set: { scrubValue = $0 }
                        ),
                        in: 0...max(compare.duration, 1),
                        onEditingChanged: { editing in
                            if editing {
                                compare.beginScrub()
                            } else if let value = scrubValue {
                                compare.seek(to: value)
                                scrubValue = nil
                            }
                        }
                    )
                    HStack {
                        Text(DurationFormatter.clock(scrubValue ?? compare.currentTime))
                        Spacer()
                        Text(DurationFormatter.clock(compare.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                HStack(spacing: 40) {
                    Button {
                        compare.seek(to: compare.currentTime - 10)
                    } label: {
                        Image(systemName: "gobackward.10").font(.title)
                    }
                    .accessibilityLabel("Voltar 10 segundos")

                    Button {
                        compare.togglePlay()
                    } label: {
                        Image(systemName: compare.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 64))
                    }
                    .accessibilityLabel(compare.isPlaying ? "Pausar" : "Tocar")

                    Button {
                        compare.seek(to: compare.currentTime + 10)
                    } label: {
                        Image(systemName: "goforward.10").font(.title)
                    }
                    .accessibilityLabel("Avançar 10 segundos")
                }
                .foregroundStyle(.primary)

                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: Binding(get: { compare.isBlind }, set: { compare.setBlind($0) })) {
                        Label("Teste cego", systemImage: "eye.slash")
                    }
                    if compare.isBlind && !compare.isRevealed {
                        Button("Revelar qual é qual") { compare.reveal() }
                    }
                    Text("No teste cego, A e B são sorteados e os nomes ficam escondidos até você revelar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                if let error = compare.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.red)
                }

                Text("As duas versões tocam juntas e só a escolhida tem som; a troca é instantânea, no mesmo ponto. Se uma versão começar alguns segundos depois da outra, o trecho não vai bater.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Comparar A/B")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onClose {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fechar") { onClose() }
                }
            }
        }
        .task {
            // A comparação passa a ter a vez: os outros players param (para não tocar junto)
            // e play/pausa do fone e da tela bloqueada vêm para cá.
            player.router.activate(compare)
            let urls = tracks.compactMap { offline.localURL(for: $0) }
            await compare.load(urls: urls)
        }
        .onDisappear {
            compare.stop()
            player.router.release(compare)
        }
    }

    @ViewBuilder
    private func sideCard(_ side: Int) -> some View {
        let isOn = compare.selected == side
        let track = tracks[compare.mapping[side]]
        let hidden = compare.isBlind && !compare.isRevealed
        Button {
            compare.select(side)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(side == 0 ? "A" : "B")
                        .font(.system(size: 34, weight: .heavy, design: .rounded))
                    Spacer()
                    if isOn {
                        Image(systemName: "speaker.wave.2.fill")
                            .symbolEffect(.variableColor.iterative, isActive: compare.isPlaying)
                    }
                }
                Text(hidden ? "Versão oculta" : track.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(hidden ? "Teste cego" : (offline.twinLabel(for: track) ?? track.formatBadge))
                    .font(.caption)
                    .lineLimit(2)
                    .opacity(0.8)
            }
            .foregroundStyle(isOn ? Color(.systemBackground) : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(isOn ? Color.accentColor : Color(.secondarySystemGroupedBackground))
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Versão \(side == 0 ? "A" : "B")")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
