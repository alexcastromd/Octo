import SwiftUI

/// Fila de reprodução: faixa atual, "A seguir" com arrastar para reordenar,
/// deslizar para remover e toque para pular.
struct QueueView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        Group {
            List {
                if let current = player.currentTrack {
                    Section("Tocando agora") {
                        QueueRow(
                            track: current,
                            artwork: player.currentArtwork,
                            isCurrent: true,
                            isPlaying: player.isPlaying,
                            accent: .primary
                        )
                    }
                }

                Section {
                    if player.upNext.isEmpty {
                        Text(player.repeatMode == .all ? "Fim da fila: volta ao início (repetir tudo)." : "Nada depois desta faixa.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Self.rowKeys(player.upNext)) { row in
                            let offset = row.offset
                            let track = row.track
                            Button {
                                Task { await player.jumpToUpNext(offset: offset) }
                            } label: {
                                QueueRow(
                                    track: track,
                                    artwork: nil,
                                    isCurrent: false,
                                    isPlaying: false,
                                    accent: .primary
                                )
                            }
                            .buttonStyle(.plain)
                        }
                        .onMove { source, destination in
                            player.moveUpNext(fromOffsets: source, toOffset: destination)
                        }
                        .onDelete { offsets in
                            player.removeUpNext(atOffsets: offsets)
                        }
                    }
                } header: {
                    HStack {
                        Text("A seguir")
                        Spacer()
                        if !player.upNext.isEmpty {
                            Text(Plural.count(player.upNext.count, "música", "músicas"))
                                .textCase(nil)
                            Button("Limpar") { confirmClear = true }
                                .font(.subheadline.weight(.semibold))
                                .textCase(nil)
                                .padding(.leading, 8)
                                .confirmationDialog(
                                    "Tirar todas as músicas de A seguir?",
                                    isPresented: $confirmClear,
                                    titleVisibility: .visible
                                ) {
                                    Button("Limpar a fila", role: .destructive) { player.clearUpNext() }
                                } message: {
                                    Text("A música atual continua tocando. Nada é apagado do iPhone.")
                                }
                        }
                    }
                } footer: {
                    if !player.upNext.isEmpty {
                        Text("Segure uma faixa e arraste para reordenar. Deslize para a esquerda para remover.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background {
                ArtworkBlurBackground(artwork: player.currentArtwork)
            }
            .navigationTitle("Fila")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        player.toggleShuffle()
                    } label: {
                        Image(systemName: "shuffle")
                            .foregroundStyle(player.isShuffled ? .primary : .secondary)
                    }
                    .accessibilityLabel("Aleatório")
                    .accessibilityValue(player.isShuffled ? "Ligado" : "Desligado")

                    Button {
                        player.cycleRepeatMode()
                    } label: {
                        Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                            .foregroundStyle(player.repeatMode == .off ? .secondary : .primary)
                    }
                    .accessibilityLabel("Repetir")
                }
            }
        }
    }

    /// Chave de cada linha: o id da faixa e, se ela se repete na fila, qual repetição.
    /// Antes a chave era a posição: ao mover ou apagar, as linhas trocavam de identidade
    /// (animação errada e a linha errada sumindo).
    struct UpNextRow: Identifiable {
        let id: String
        let offset: Int
        let track: DriveItem
    }

    static func rowKeys(_ tracks: [DriveItem]) -> [UpNextRow] {
        var seen: [String: Int] = [:]
        return tracks.enumerated().map { offset, track in
            let n = seen[track.id, default: 0]
            seen[track.id] = n + 1
            return UpNextRow(id: n == 0 ? track.id : "\(track.id)#\(n)", offset: offset, track: track)
        }
    }
}

private struct QueueRow: View {
    let track: DriveItem
    let artwork: UIImage?
    let isCurrent: Bool
    let isPlaying: Bool
    let accent: Color

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(
                filename: track.artworkFilename,
                size: .thumb,
                cornerRadius: 10,
                fallbackImage: artwork
            )
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayTitle)
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? accent : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(track.displayArtist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let badge = track.channelBadge {
                Text(badge)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }

            if isCurrent && isPlaying {
                Image(systemName: "waveform")
                    .foregroundStyle(accent)
                    .symbolEffect(.variableColor.iterative, isActive: true)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Itens "Tocar a seguir" / "Adicionar à fila" para menus de contexto.
struct QueueContextMenu: View {
    @Environment(AudioPlayerManager.self) private var player
    let track: DriveItem

    var body: some View {
        Button {
            Task { await player.playNext(track) }
        } label: {
            Label("Tocar a seguir", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button {
            Task { await player.addToQueue(track) }
        } label: {
            Label("Adicionar ao fim da fila", systemImage: "text.line.last.and.arrowtriangle.forward")
        }
    }
}
