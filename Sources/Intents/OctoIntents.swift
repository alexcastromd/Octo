import AppIntents
import Foundation

// Ações do Octo para a Siri, o app Atalhos, o Spotlight, o Botão de Ação e a Central de
// Controle (pelo controle "Atalho" do sistema). Rodam dentro do próprio app: as de tocar
// são `AudioPlaybackIntent`, que o iOS deixa abrir o app em segundo plano para tocar.
// O player e a biblioteca chegam por `@Dependency`, registrados no início do app.

// MARK: - Álbum como parâmetro ("Tocar Superturnê no Octo")

struct AlbumEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Álbum"
    static let defaultQuery = AlbumQuery()

    let id: String
    let title: String
    let artist: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artist)")
    }

    init(_ album: AlbumGroup) {
        id = album.id
        title = album.title
        // As metades de um álbum separado têm o mesmo título: a Siri mostra qual é qual.
        artist = album.part == .atmos ? "\(album.artist) · Atmos" : album.artist
    }
}

struct AlbumQuery: EntityStringQuery {
    @Dependency private var offline: OfflineManager

    @MainActor
    func entities(for identifiers: [String]) async throws -> [AlbumEntity] {
        offline.albums.filter { identifiers.contains($0.id) }.map(AlbumEntity.init)
    }

    /// Busca por título ou artista, sem diferenciar acento e maiúsculas.
    @MainActor
    func entities(matching string: String) async throws -> [AlbumEntity] {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return offline.albums
            .filter { $0.title.range(of: string, options: options) != nil || $0.artist.range(of: string, options: options) != nil }
            .map(AlbumEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [AlbumEntity] {
        offline.albums.map(AlbumEntity.init)
    }
}

// MARK: - Tocar

struct PlayAlbumIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Tocar álbum"
    static let description = IntentDescription("Toca um álbum da biblioteca do Octo.")

    @Parameter(title: "Álbum")
    var album: AlbumEntity

    @Parameter(title: "Aleatório", default: false)
    var shuffled: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Tocar \(\.$album)") {
            \.$shuffled
        }
    }

    @Dependency private var player: AudioPlayerManager
    @Dependency private var offline: OfflineManager

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let group = offline.albums.first(where: { $0.id == album.id }) else {
            throw OctoIntentError.albumNotFound
        }
        if shuffled {
            await player.playShuffled(list: group.tracks)
        } else {
            await player.playInOrder(list: group.tracks)
        }
        return .result()
    }
}

struct ShuffleLibraryIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Tocar a biblioteca no aleatório"
    static let description = IntentDescription("Mistura todas as músicas da biblioteca do Octo.")

    @Dependency private var player: AudioPlayerManager
    @Dependency private var offline: OfflineManager

    @MainActor
    func perform() async throws -> some IntentResult {
        let all = offline.albums.flatMap(\.tracks)
        guard !all.isEmpty else { throw OctoIntentError.emptyLibrary }
        await player.playShuffled(list: all)
        return .result()
    }
}

struct PlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Tocar ou pausar"
    static let description = IntentDescription("Toca ou pausa a música do Octo; sem nada carregado, volta à última faixa.")

    @Dependency private var player: AudioPlayerManager

    @MainActor
    func perform() async throws -> some IntentResult {
        await player.handleExternalTogglePlayPause()
        return .result()
    }
}

struct NextTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Próxima música"
    static let description = IntentDescription("Pula para a próxima música no Octo.")

    @Dependency private var player: AudioPlayerManager

    @MainActor
    func perform() async throws -> some IntentResult {
        await player.handleExternalNextTrack()
        return .result()
    }
}

struct PreviousTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Música anterior"
    static let description = IntentDescription("Volta para a música anterior no Octo.")

    @Dependency private var player: AudioPlayerManager

    @MainActor
    func perform() async throws -> some IntentResult {
        await player.handleExternalPreviousTrack()
        return .result()
    }
}

// MARK: - Abrir o Estúdio

/// Aba que o app deve mostrar ao abrir (lida pela `ContentView`; -1 = nenhuma).
enum PendingTab {
    static let key = "octo.pendingTab"
    static let studio = 3
}

struct OpenStudioIntent: AppIntent {
    static let title: LocalizedStringResource = "Abrir o Estúdio"
    static let description = IntentDescription("Abre o Octo na aba Estúdio (7.1.4 e stems).")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        UserDefaults.standard.set(PendingTab.studio, forKey: PendingTab.key)
        return .result()
    }
}

// MARK: - Erros

enum OctoIntentError: Error, CustomLocalizedStringResourceConvertible {
    case albumNotFound, emptyLibrary

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .albumNotFound: return "Esse álbum não está mais na biblioteca do Octo."
        case .emptyLibrary: return "A biblioteca do Octo está vazia."
        }
    }
}

// MARK: - Frases da Siri e atalhos prontos

/// Aparecem sozinhos no app Atalhos e no Spotlight, sem o usuário montar nada.
struct OctoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayAlbumIntent(),
            phrases: [
                "Tocar \(\.$album) no \(.applicationName)",
                "Ouvir \(\.$album) no \(.applicationName)"
            ],
            shortTitle: "Tocar álbum",
            systemImageName: "square.stack.fill"
        )
        AppShortcut(
            intent: ShuffleLibraryIntent(),
            phrases: [
                "Tocar aleatório no \(.applicationName)",
                "Misturar as músicas do \(.applicationName)"
            ],
            shortTitle: "Aleatório",
            systemImageName: "shuffle"
        )
        AppShortcut(
            intent: PlayPauseIntent(),
            phrases: [
                "Tocar ou pausar o \(.applicationName)",
                "Pausar o \(.applicationName)"
            ],
            shortTitle: "Tocar/pausar",
            systemImageName: "playpause.fill"
        )
        AppShortcut(
            intent: NextTrackIntent(),
            phrases: ["Próxima música no \(.applicationName)"],
            shortTitle: "Próxima",
            systemImageName: "forward.fill"
        )
        AppShortcut(
            intent: PreviousTrackIntent(),
            phrases: ["Música anterior no \(.applicationName)"],
            shortTitle: "Anterior",
            systemImageName: "backward.fill"
        )
        AppShortcut(
            intent: OpenStudioIntent(),
            phrases: ["Abrir o Estúdio no \(.applicationName)"],
            shortTitle: "Estúdio",
            systemImageName: "slider.horizontal.3"
        )
    }
}
