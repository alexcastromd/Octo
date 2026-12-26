import SwiftUI

/// Prateleira do Estúdio: a capa de um lado e as músicas do álbum do outro. No Estúdio se escolhe uma
/// música para mexer, não um álbum para ouvir: ela fica a um toque, sem passar pela página do álbum.
struct StudioShelf<AlbumPage: View>: View {
    @Environment(OfflineManager.self) private var offline
    let album: StemsAlbum
    let zoomNamespace: Namespace.ID
    let onPlay: (StemsTrack) -> Void
    let onDelete: (StemsTrack) -> Void
    @Binding var actions: TrackActionState
    @ViewBuilder let albumPage: () -> AlbumPage

    private let coverSide: CGFloat = 124
    /// Até três cabem ao lado da capa. Com mais, a terceira linha vira "Mais N" e abre o álbum.
    private var visibleTracks: [StemsTrack] {
        album.tracks.count > 3 ? Array(album.tracks.prefix(2)) : album.tracks
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            cover

            VStack(alignment: .leading, spacing: 0) {
                Text("\(album.title) · \(album.artist)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.bottom, 2)

                ForEach(visibleTracks) { track in
                    StudioShelfTrack(track: track, actions: $actions) { onPlay(track) } onDelete: { onDelete(track) }
                }

                let hidden = album.tracks.count - visibleTracks.count
                if hidden > 0 {
                    NavigationLink(destination: albumPage) {
                        Text("Mais \(hidden)")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Mais \(hidden) músicas de \(album.title)")
                }
            }
            // Uma música só: no meio da altura da capa, para não sobrar um vazio embaixo.
            .frame(minHeight: coverSide, alignment: album.tracks.count == 1 ? .leading : .topLeading)
        }
    }

    /// Com uma música só, a capa toca ela; com várias, abre a página do álbum.
    @ViewBuilder
    private var cover: some View {
        if album.tracks.count == 1, let track = album.tracks.first {
            Button { onPlay(track) } label: { artwork }
                .buttonStyle(.plain)
                // A linha ao lado já diz o nome e faz o mesmo.
                .accessibilityHidden(true)
        } else {
            NavigationLink(destination: albumPage) { artwork }
                .buttonStyle(.plain)
                .accessibilityLabel("Abrir o álbum \(album.title)")
        }
    }

    private var artwork: some View {
        ArtworkView(
            filename: album.artworkFilename,
            size: .medium,
            cornerRadius: 14,
            symbolName: "square.stack.fill"
        )
        .frame(width: coverSide, height: coverSide)
        .matchedTransitionSource(id: album.id, in: zoomNamespace)
        // O fundo da página do álbum já fica pronto antes de ela abrir.
        .task { _ = await offline.loadAlbumTint(for: album.artworkFilename) }
        .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
    }
}

/// Uma música da prateleira: o nome e, só quando você mexeu nela, o que mudou ("Sem voz").
private struct StudioShelfTrack: View {
    @Environment(StemsPlayer.self) private var player
    @State private var confirmDelete = false
    let track: StemsTrack
    @Binding var actions: TrackActionState
    let onPlay: () -> Void
    /// Já confirmado: a pergunta aparece aqui, em cima da música.
    let onDelete: () -> Void

    var body: some View {
        let isCurrent = track.isSame(as: player.current)
        // A que está aberta vem do player, que avisa a tela quando muda; as outras, do que foi salvo.
        let mix = isCurrent && player.manifest != nil ? player.mix : StemsMixStore.load(for: track.id)
        let change = mix.shortSummary

        Button(action: onPlay) {
            HStack(spacing: 8) {
                Text(track.title)
                    .fontWeight(isCurrent ? .semibold : .medium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let change {
                    Text(change)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                if isCurrent && player.isPlaying {
                    Image(systemName: "waveform")
                        .font(.caption)
                        .symbolEffect(.variableColor.iterative)
                }
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(track.title)
        .accessibilityValue(change ?? "")
        .confirmDelete("Apagar “\(track.title)” do iPhone?", isPresented: $confirmDelete, action: onDelete)
        .contextMenu {
            StudioTrackMenu(track: track, actions: $actions)
            StudioDeleteButton { confirmDelete = true }
        }
    }
}
