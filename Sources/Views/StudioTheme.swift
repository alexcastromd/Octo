import SwiftUI

/// Letra do Estúdio: monoespaçada, como mostrador de equipamento. É o que diferencia a aba; cores,
/// fundo e componentes são os mesmos da Biblioteca.
enum StudioTheme {
    static let titleFont = Font.system(.largeTitle, design: .monospaced, weight: .bold)
    static let inlineTitleFont = Font.system(.headline, design: .monospaced, weight: .semibold)
}

/// Selo do que o arquivo do Estúdio é (`7.1.4` ou `Stems`), no desenho do selo de canais da Biblioteca.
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
    }

    let style: Style

    var body: some View {
        Text(style.text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.4), lineWidth: 1))
    }
}

/// Dados vivos de um álbum do Estúdio (7.1.4 ou stems) para a tela de detalhe compartilhada.
struct StudioAlbumSnapshot<Item> {
    let title: String
    let artist: String
    let artworkFilename: String?
    let items: [Item]
}

/// Tela de álbum compartilhada do Estúdio (7.1.4 e stems), pintada com a cor da capa como na Biblioteca.
struct StudioAlbumDetailView<Item: Identifiable>: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(\.colorScheme) private var colorScheme
    @State private var loadedTint: UIColor?
    @State private var loadedTintFilename: String?
    let badge: StudioBadge.Style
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
        let rawTint = offline.cachedArtworkTint(for: album.artworkFilename)
            ?? (loadedTintFilename == album.artworkFilename ? loadedTint : nil)
        let tint = ArtworkTint.panelColor(rawTint)
        let onTint = tint != nil
        List {
            Section {
                VStack(spacing: 12) {
                    ArtworkView(
                        filename: album.artworkFilename,
                        size: .full,
                        cornerRadius: 12,
                        symbolName: "square.stack.fill"
                    )
                    .frame(width: 250, height: 250)
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 14)

                    VStack(spacing: 4) {
                        Text(album.title)
                            .font(.title2.weight(.bold))
                            .multilineTextAlignment(.center)
                        Text(album.artist)
                            .font(.title3)
                            .foregroundStyle(onTint ? Color.white.opacity(0.75) : Color.secondary)
                        StudioBadge(style: badge)
                            .padding(.top, 2)
                    }
                    .foregroundStyle(onTint ? Color.white : Color.primary)

                    OctoGlassContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            AlbumHeaderButton("Reproduzir", icon: "play.fill", foreground: onTint ? Color.white : Color.primary) {
                                if let first = album.items.first { onPlay(first, album.items) }
                            }
                            AlbumHeaderButton("Aleatório", icon: "shuffle", foreground: onTint ? Color.white : Color.primary) {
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
                                        .foregroundStyle(.primary)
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
                                .foregroundStyle(.primary)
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
                    .listRowSeparatorTint(onTint ? Color.white.opacity(0.16) : nil)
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
        .task(id: album.artworkFilename) {
            let filename = album.artworkFilename
            let tint = await offline.loadArtworkTint(for: filename)
            guard !Task.isCancelled else { return }
            loadedTint = tint
            loadedTintFilename = filename
        }
        .environment(\.colorScheme, onTint ? .dark : colorScheme)
        .background { AlbumTintBackground(tint: tint) }
        .darkScreen(onTint)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Linha de faixa compartilhada nas listas "Músicas" e "Faixas" do Estúdio (7.1.4 e stems).
struct StudioTrackRow: View {
    let artworkFilename: String?
    let title: String
    let artist: String
    let badge: StudioBadge.Style
    let bytes: Int64
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(filename: artworkFilename, size: .thumb, cornerRadius: 8)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if !artist.isEmpty { Text(artist).lineLimit(1) }
                    Text(badge.text).fontWeight(.semibold)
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
