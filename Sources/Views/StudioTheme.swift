import SwiftUI

/// Letra do Estúdio: monoespaçada, como mostrador de equipamento. É o que diferencia a aba; cores,
/// fundo e componentes são os mesmos da Biblioteca.
enum StudioTheme {
    static let titleFont = Font.system(.largeTitle, design: .monospaced, weight: .bold)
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
    @State private var backdrop = AlbumPageBackdrop()
    @State private var pendingDelete: Item?
    let badge: StudioBadge.Style
    let liveAlbum: (OfflineManager) -> StudioAlbumSnapshot<Item>
    let itemTitle: (Item) -> String
    let itemTrackNumber: (Item) -> Int?
    let itemDuration: (Item) -> Double?
    let isCurrent: (Item) -> Bool
    let isPlaying: () -> Bool
    let onPlay: (Item, [Item]) -> Void
    let itemMenu: (Item) -> StudioTrackMenu
    /// Já confirmado: a pergunta aparece aqui, em cima da música.
    let onDelete: (Item) -> Void

    var body: some View {
        let album = liveAlbum(offline)
        List {
            Section {
                VStack(spacing: 12) {
                    AlbumHeaderCover(backdrop: backdrop, filename: album.artworkFilename)

                    VStack(spacing: 4) {
                        Text(album.title)
                            .font(.title2.weight(.bold))
                            .multilineTextAlignment(.center)
                        Text(album.artist)
                            .font(.title3)
                            .foregroundStyle(Color.primary.opacity(0.78))
                        StudioBadge(style: badge)
                            .padding(.top, 2)
                    }
                    .foregroundStyle(.primary)

                    AlbumHeaderActions(isEmpty: album.items.isEmpty) {
                        if let first = album.items.first { onPlay(first, album.items) }
                    } onShuffle: {
                        let shuffled = album.items.shuffled()
                        if let first = shuffled.first { onPlay(first, shuffled) }
                    }
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)
                .albumPageHeader(backdrop)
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

                            // "Stems" já está no cabeçalho; repetido em cada linha não dizia nada.
                            if let duration = itemDuration(item), duration.isFinite, duration > 0 {
                                Text(DurationFormatter.rounded(duration))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .confirmDelete("Apagar “\(itemTitle(item))” do iPhone?", isPresented: $pendingDelete.isRow(item)) {
                        onDelete(item)
                    }
                    .contextMenu {
                        itemMenu(item)
                        StudioDeleteButton { pendingDelete = item }
                    }
                    .swipeActions {
                        // Sem role .destructive: ele tira a linha da lista na hora, mas a faixa só sai dos
                        // dados depois da confirmação; a lista fica fora de sincronia e o app pode fechar.
                        Button {
                            pendingDelete = item
                        } label: {
                            Label("Apagar", systemImage: "trash")
                        }
                        .tint(.red)
                    }
                    .listRowBackground(Color.clear)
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
        .albumPageBackground(backdrop, filename: album.artworkFilename, offline: offline)
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(backdrop.isHeaderAway ? album.title : "")
        .albumBackButton(isHidden: !backdrop.isHeaderAway, allowsSwipe: true)
    }
}

/// Linha de uma música do Estúdio (lista "Faixas" e Buscar): artista, duração e o que mudou na mistura.
struct StudioTrackRow: View {
    @Environment(StemsPlayer.self) private var player
    let track: StemsTrack

    var body: some View {
        let isCurrent = track.isSame(as: player.current)
        // A que está aberta vem do player, que avisa a tela quando muda; as outras, do que foi salvo.
        let mix = isCurrent && player.manifest != nil ? player.mix : StemsMixStore.load(for: track.id)
        let details = [
            track.artist,
            track.duration.flatMap { $0.isFinite && $0 > 0 ? DurationFormatter.rounded($0) : nil } ?? "",
            mix.shortSummary ?? ""
        ].filter { !$0.isEmpty }.joined(separator: " · ")
        HStack(spacing: 12) {
            ArtworkView(filename: track.item.artworkFilename, size: .thumb, cornerRadius: 8)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !details.isEmpty {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// Segurar uma música no Estúdio: as ações da Biblioteca que valem para stems. Comparar, agrupar versões e
/// ocultar ficam de fora: são das listas da Biblioteca e do player comum.
struct StudioTrackMenu: View {
    @Environment(StemsPlayer.self) private var player
    let track: StemsTrack
    @Binding var actions: TrackActionState

    var body: some View {
        // A fila do Estúdio só existe com ele tocando.
        if player.isFrontmost, player.current != nil, !track.isSame(as: player.current) {
            Button { player.playNext(track) } label: {
                Label("Tocar a seguir", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button { player.addToQueue(track) } label: {
                Label("Adicionar ao fim da fila", systemImage: "text.line.last.and.arrowtriangle.forward")
            }
        }
        Button { actions.details = track.item } label: {
            Label("Ver detalhes", systemImage: "info.circle")
        }
        Button { actions.upload = [track.item] } label: {
            Label("Enviar para o Drive…", systemImage: "icloud.and.arrow.up")
        }
        Button { actions.editing = track.item } label: {
            Label("Editar informações", systemImage: "pencil")
        }
    }
}

/// "Apagar" no fim do menu; quem usa pede a confirmação.
struct StudioDeleteButton: View {
    let action: () -> Void

    var body: some View {
        Divider()
        Button(role: .destructive, action: action) {
            Label("Apagar", systemImage: "trash")
        }
    }
}
