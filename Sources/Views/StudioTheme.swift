import SwiftUI

/// Identidade visual sutil do modo Estúdio: sempre escuro, em grafite profundo,
/// para diferenciar imediatamente da Biblioteca sem fugir do visual nativo do iOS.
enum StudioTheme {
    /// Grafite de console (mais profundo e levemente frio que o fundo padrão do iOS).
    static let background = Color(red: 0.055, green: 0.063, blue: 0.075)
    /// Superfície elevada para linhas/cartões em listas do Estúdio.
    static let surface = Color(red: 0.098, green: 0.110, blue: 0.129)
    /// Cor de destaque do Estúdio (menus, botões, seleção): o azul-claro do 7.1.4.
    static let accent = Color(red: 0.44, green: 0.80, blue: 0.96)
    /// Cor discreta para o selo 7.1.4.
    static let surroundAccent = Color(red: 0.44, green: 0.80, blue: 0.96)
    /// Cor discreta para o selo Stems.
    static let stemsAccent = Color(red: 0.95, green: 0.72, blue: 0.34)
    /// Borda hairline discreta para separar capas/elementos no grafite.
    static let hairline = Color.white.opacity(0.09)
}

/// Fundo grafite do Estúdio. Com `tint`, aplica um véu suave da capa apenas no topo
/// que desaparece no grafite antes da lista de faixas.
struct StudioBackground: View {
    var tint: Color? = nil

    var body: some View {
        ZStack {
            StudioTheme.background
            if let tint {
                let stable = ArtworkTint.stableSRGB(tint)
                LinearGradient(
                    stops: [
                        .init(color: stable.opacity(0.42), location: 0),
                        .init(color: stable.opacity(0.18), location: 0.30),
                        .init(color: .clear, location: 0.58)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                RadialGradient(
                    colors: [Color.white.opacity(0.055), .clear],
                    center: .top,
                    startRadius: 20,
                    endRadius: 420
                )
            }
        }
        .ignoresSafeArea()
    }
}

/// Selo técnico discreto do Estúdio (`7.1.4` ou `Stems`) em fonte monoespaçada.
struct StudioBadge: View {
    enum Style {
        case surround
        case stems

        var text: String {
            switch self {
            case .surround: return "7.1.4"
            case .stems: return "Stems"
            }
        }

        var color: Color {
            switch self {
            case .surround: return StudioTheme.surroundAccent
            case .stems: return StudioTheme.stemsAccent
            }
        }
    }

    let style: Style
    var overArtwork: Bool = false

    var body: some View {
        Text(style.text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(style.color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                overArtwork ? Color.black.opacity(0.62) : style.color.opacity(0.14),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(style.color.opacity(overArtwork ? 0.45 : 0.35), lineWidth: 0.75)
            )
    }
}

/// Dados vivos de um álbum do Estúdio (7.1.4 ou stems) para a tela de detalhe compartilhada.
struct StudioAlbumSnapshot<Item> {
    let title: String
    let artist: String
    let artworkFilename: String?
    let items: [Item]
}

/// Tela de álbum compartilhada do Estúdio (7.1.4 e stems), no visual grafite escuro com um
/// véu suave da capa no topo.
struct StudioAlbumDetailView<Item: Identifiable>: View {
    @Environment(OfflineManager.self) private var offline
    let badge: StudioBadge.Style
    let fallbackAccent: Color
    let liveAlbum: (OfflineManager) -> StudioAlbumSnapshot<Item>
    let itemTitle: (Item) -> String
    let itemTrackNumber: (Item) -> Int?
    let itemDuration: (Item) -> Double?
    let isCurrent: (Item) -> Bool
    let isPlaying: () -> Bool
    let onPlay: (Item, [Item]) -> Void
    let onDelete: (Item) -> Void

    var body: some View {
        let album = liveAlbum(offline)
        let artwork = offline.artworkImage(for: album.artworkFilename)
        let rawTint = offline.artworkTint(for: album.artworkFilename)
        let tintColor = rawTint.map { Color(uiColor: $0) }
        let accent = ArtworkTint.readable(tintColor, dark: true) ?? fallbackAccent
        List {
            Section {
                VStack(spacing: 12) {
                    ArtworkView(image: artwork, cornerRadius: 12, symbolName: "square.stack.fill")
                        .frame(width: 250, height: 250)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(StudioTheme.hairline, lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 24, y: 14)

                    VStack(spacing: 4) {
                        Text(album.title)
                            .font(.title2.weight(.bold))
                            .multilineTextAlignment(.center)
                        Text(album.artist)
                            .font(.title3)
                            .foregroundStyle(Color.white.opacity(0.72))
                        StudioBadge(style: badge)
                            .padding(.top, 2)
                    }
                    .foregroundStyle(Color.white)

                    OctoGlassContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            AlbumHeaderButton("Reproduzir", icon: "play.fill") {
                                if let first = album.items.first { onPlay(first, album.items) }
                            }
                            AlbumHeaderButton("Aleatório", icon: "shuffle") {
                                let shuffled = album.items.shuffled()
                                if let first = shuffled.first { onPlay(first, shuffled) }
                            }
                        }
                    }
                    .padding(.top, 6)
                    .disabled(album.items.isEmpty)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
                .padding(.bottom, 22)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            Section {
                ForEach(Array(album.items.enumerated()), id: \.element.id) { idx, item in
                    let current = isCurrent(item)
                    Button {
                        onPlay(item, album.items)
                    } label: {
                        HStack(spacing: 12) {
                            Group {
                                if current && isPlaying() {
                                    Image(systemName: "waveform")
                                        .font(.subheadline)
                                        .foregroundStyle(accent)
                                        .symbolEffect(.variableColor.iterative)
                                } else {
                                    Text("\(itemTrackNumber(item) ?? (idx + 1))")
                                        .font(.body.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 26, alignment: .center)

                            Text(itemTitle(item))
                                .font(.body.weight(current ? .semibold : .regular))
                                .foregroundStyle(current ? accent : .primary)
                                .lineLimit(1)

                            Spacer()

                            StudioBadge(style: badge)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button(role: .destructive) {
                            onDelete(item)
                        } label: {
                            Label("Apagar", systemImage: "trash")
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(Color.white.opacity(0.09))
                }
            }
            .listSectionSeparator(.hidden, edges: .top)

            Text(AlbumFooterFormatter.format(trackCount: album.items.count, durations: album.items.map(itemDuration)))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 6)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.colorScheme, .dark)
        .background { StudioBackground(tint: tintColor) }
        .toolbarColorScheme(.dark, for: .navigationBar, .tabBar)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Linha de faixa compartilhada nas listas "Músicas" e "Faixas" do Estúdio (7.1.4 e stems).
struct StudioTrackRow: View {
    @Environment(OfflineManager.self) private var offline
    let artworkFilename: String?
    let title: String
    let artist: String
    let badge: StudioBadge.Style
    let bytes: Int64
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(image: offline.artworkImage(for: artworkFilename, size: .thumb), cornerRadius: 8)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if !artist.isEmpty { Text(artist).lineLimit(1) }
                    Text(badge.text).fontWeight(.semibold).foregroundStyle(badge.color)
                    if bytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
