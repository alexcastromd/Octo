import AppIntents
import SwiftUI
import WidgetKit

@main
struct OctoWidgetBundle: WidgetBundle {
    var body: some Widget {
        PlaylistsWidget()
    }
}

/// Última música e botões das playlists. Só no tamanho pequeno: é o único que o CarPlay mostra.
struct PlaylistsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.widgetKind, provider: PlaylistsProvider()) { entry in
            PlaylistsWidgetView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) { Color(.systemBackground) }
        }
        .configurationDisplayName("Playlists")
        .description("Toque suas playlists pela tela de início ou pelo CarPlay.")
        .supportedFamilies([.systemSmall])
    }
}

struct PlaylistsEntry: TimelineEntry {
    let date: Date
    /// nil = a instalação não liberou os dados do app: sobram os botões que não dependem deles.
    let snapshot: WidgetSnapshot?
}

struct PlaylistsProvider: TimelineProvider {
    func placeholder(in context: Context) -> PlaylistsEntry {
        PlaylistsEntry(date: .now, snapshot: Self.example)
    }

    func getSnapshot(in context: Context, completion: @escaping (PlaylistsEntry) -> Void) {
        let saved = WidgetSnapshot.load()
        // Na galeria de widgets, sem playlists ainda, mostra um exemplo.
        let isBlank = saved?.playlists.isEmpty ?? true
        completion(PlaylistsEntry(date: .now, snapshot: context.isPreview && isBlank ? Self.example : saved))
    }

    /// Sem horário para atualizar: o app avisa quando algo muda.
    func getTimeline(in context: Context, completion: @escaping (Timeline<PlaylistsEntry>) -> Void) {
        completion(Timeline(entries: [PlaylistsEntry(date: .now, snapshot: WidgetSnapshot.load())], policy: .never))
    }

    private static let example = WidgetSnapshot(
        title: "Sua música", artist: "Octo",
        playlists: [.init(id: "1", name: "Treino"), .init(id: "2", name: "Estrada")]
    )
}

struct PlaylistsWidgetView: View {
    let snapshot: WidgetSnapshot?

    private var playlists: [WidgetSnapshot.Button] {
        Array((snapshot?.playlists ?? []).prefix(WidgetSnapshot.buttonLimit))
    }

    var body: some View {
        VStack(spacing: 8) {
            header
            ForEach(playlists) { playlist in
                Button(intent: PlayPlaylistIntent(playlistID: playlist.id)) {
                    WidgetButtonLabel(title: playlist.name, icon: "play.fill")
                }
            }
            // Sempre dois botões: o que falta de playlist vira aleatório e tocar/pausar.
            if playlists.count < 2 {
                Button(intent: ShuffleLibraryIntent()) {
                    WidgetButtonLabel(title: "Aleatório", icon: "shuffle")
                }
            }
            if playlists.isEmpty {
                Button(intent: PlayPauseIntent()) {
                    WidgetButtonLabel(title: "Tocar/pausar", icon: "playpause.fill")
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var header: some View {
        HStack(spacing: 8) {
            cover
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                if let artist = snapshot?.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        guard let title = snapshot?.title, !title.isEmpty else { return "Octo" }
        return title
    }

    @ViewBuilder
    private var cover: some View {
        if let data = snapshot?.cover, let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                // Sem isto a capa vira uma mancha de uma cor só nos modos tingido e transparente.
                .widgetAccentedRenderingMode(.fullColor)
                .scaledToFill()
        } else {
            Image(systemName: "music.note")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary)
        }
    }
}

private struct WidgetButtonLabel: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        // Os dois dividem a altura que sobra: alvo maior para o dedo.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }
}
