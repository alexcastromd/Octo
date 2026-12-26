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
    @Environment(\.dismiss) private var dismiss
    @State private var pendingDelete: Item?
    /// Escolher várias músicas para extrair, editar ou apagar juntas, como no álbum da Biblioteca.
    @State private var isSelecting = false
    /// Ids dos arquivos escolhidos.
    @State private var selection: Set<String> = []
    @State private var batchAction: StudioBatchAction?
    @State private var confirmDelete = false
    @State private var deleteRequest: DeleteRequest?
    let badge: StudioBadge.Style
    let liveAlbum: (OfflineManager) -> StudioAlbumSnapshot<Item>
    let itemFile: (Item) -> DriveItem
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
                    AlbumHeaderCover(backdrop: backdrop, filename: album.artworkFilename, isSelecting: isSelecting)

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
                    } menuItems: {
                        menuItems(album)
                    }
                    .padding(.top, 6)
                    .disabled(isSelecting)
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
                    let fileID = itemFile(item).id
                    let isChosen = selection.contains(fileID)
                    Button {
                        if isSelecting {
                            if isChosen { selection.remove(fileID) } else { selection.insert(fileID) }
                        } else {
                            onPlay(item, album.items)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Group {
                                if isSelecting {
                                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(isChosen ? Color.accentColor : Color.secondary)
                                        .contentTransition(.symbolEffect(.replace))
                                } else if current && isPlaying() {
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
                                .truncationMode(.middle)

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
                        // Era a última: fecha em vez de deixar a página vazia, como na Biblioteca.
                        if liveAlbum(offline).items.isEmpty { dismiss() }
                    }
                    .contextMenu {
                        itemMenu(item)
                        StudioDeleteButton { pendingDelete = item }
                    }
                    .swipeActions {
                        // Sem role .destructive: ele tira a linha da lista na hora, mas a faixa só sai dos
                        // dados depois da confirmação; a lista fica fora de sincronia e o app pode fechar.
                        if !isSelecting {
                            Button {
                                pendingDelete = item
                            } label: {
                                Label("Apagar", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                    }
                    .listRowBackground(isChosen ? Color.accentColor.opacity(0.10) : Color.clear)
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
        .navigationTitle(isSelecting ? selectionTitle : (backdrop.isHeaderAway ? album.title : ""))
        .albumBackButton(isHidden: isSelecting || !backdrop.isHeaderAway, allowsSwipe: !isSelecting)
        .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    let all = Set(album.items.map { itemFile($0).id })
                    Button(selection == all ? "Nenhuma" : "Todas") {
                        withAnimation(.snappy) { selection = selection == all ? [] : all }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("OK") { endSelection() }
                        .fontWeight(.semibold)
                }
            } else if backdrop.isHeaderAway {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { menuItems(album) } label: {
                        Label("Mais", systemImage: "ellipsis")
                    }
                    .disabled(album.items.isEmpty)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                batchBar(album)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(item: $batchAction) { action in
            let chosen = chosenFiles(album)
            switch action {
            case .extract:
                ExtractAlbumView(
                    tracks: chosen, albumTitle: album.title, albumArtist: album.artist,
                    artworkFilename: album.artworkFilename,
                    existingTitles: offline.stemsAlbums.filter { $0.artist == album.artist }.map(\.title),
                    onDone: finishBatch
                )
            case .edit:
                BatchEditView(tracks: chosen) { finishBatch() }
            }
        }
        .deleteWithCode($deleteRequest, onDeleted: finishBatch)
    }

    @ViewBuilder
    private func menuItems(_ album: StudioAlbumSnapshot<Item>) -> some View {
        Button {
            withAnimation(.snappy) { isSelecting = true }
        } label: {
            Label("Selecionar músicas", systemImage: "checkmark.circle")
        }
        SelectVersionMenu(tracks: album.items.map(itemFile)) { ids in
            withAnimation(.snappy) {
                selection = ids
                isSelecting = true
            }
        }
    }

    private func batchBar(_ album: StudioAlbumSnapshot<Item>) -> some View {
        HStack(spacing: 0) {
            Button { batchAction = .extract } label: {
                BatchBarLabel(title: "Extrair", icon: "square.stack.3d.up")
            }
            .disabled(album.title == DriveItem.noAlbumTitle)
            Button { batchAction = .edit } label: {
                BatchBarLabel(title: "Informações", icon: "pencil")
            }
            Button {
                // Uma pede só confirmação; várias, o código (a mesma regra em todo o app).
                if selection.count > 1 {
                    deleteRequest = DeleteRequest(copies: chosenFiles(album).map { DuplicateFinder.copy(of: $0) })
                } else {
                    confirmDelete = true
                }
            } label: {
                BatchBarLabel(title: "Apagar", icon: "trash", isDestructive: true)
            }
            .confirmDelete("Apagar esta música do iPhone?", isPresented: $confirmDelete) {
                if let item = album.items.first(where: { selection.contains(itemFile($0).id) }) { onDelete(item) }
                finishBatch()
            }
        }
        .buttonStyle(.plain)
        .disabled(selection.isEmpty)
        .opacity(selection.isEmpty ? 0.4 : 1)
        .padding(6)
        .octoGlass(in: Capsule(), interactive: true)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func chosenFiles(_ album: StudioAlbumSnapshot<Item>) -> [DriveItem] {
        album.items.map(itemFile).filter { selection.contains($0.id) }
    }

    private var selectionTitle: String {
        selection.isEmpty ? "Escolha as músicas" : Plural.count(selection.count, "selecionada", "selecionadas")
    }

    private func endSelection() {
        withAnimation(.snappy) {
            isSelecting = false
            selection = []
        }
    }

    /// As músicas podem ter saído todas deste álbum: aí a tela fecha em vez de ficar vazia.
    private func finishBatch() {
        endSelection()
        if liveAlbum(offline).items.isEmpty { dismiss() }
    }
}

private enum StudioBatchAction: String, Identifiable {
    case extract, edit
    var id: String { rawValue }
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

/// Segurar uma música no Estúdio: as ações da Biblioteca que valem para stems. Comparar e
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
        VersionsMenuButton(track: track.item, actions: $actions)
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
