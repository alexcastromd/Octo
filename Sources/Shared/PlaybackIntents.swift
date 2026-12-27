import AppIntents

// Ações usadas também pelos botões do widget. O arquivo entra nos dois alvos porque o botão precisa
// conhecer o tipo, mas `AudioPlaybackIntent` sempre roda no processo do app: no widget (OCTO_WIDGET)
// o `perform` fica vazio, e o player nem é compilado lá.

/// Botão de uma playlist no widget.
struct PlayPlaylistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Tocar playlist do widget"
    /// Recebe o id interno: não faz sentido solta no app Atalhos.
    static let isDiscoverable = false

    @Parameter(title: "Playlist")
    var playlistID: String

    init() {}

    init(playlistID: String) {
        self.playlistID = playlistID
    }

    #if !OCTO_WIDGET
    @Dependency private var player: AudioPlayerManager
    @Dependency private var offline: OfflineManager
    @Dependency private var playlists: PlaylistStore
    #endif

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !OCTO_WIDGET
        guard let playlist = playlists.playlist(playlistID) else { throw OctoIntentError.playlistNotFound }
        let tracks = playlists.rows(of: playlist, in: offline).map(\.track)
        guard !tracks.isEmpty else { throw OctoIntentError.emptyPlaylist }
        await player.playInOrder(list: tracks, playlist: playlist.name)
        #endif
        return .result()
    }
}

struct ShuffleLibraryIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Tocar a biblioteca no aleatório"
    static let description = IntentDescription("Mistura todas as músicas da biblioteca do Octo.")

    #if !OCTO_WIDGET
    @Dependency private var player: AudioPlayerManager
    @Dependency private var offline: OfflineManager
    #endif

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !OCTO_WIDGET
        let all = offline.albums.flatMap(\.tracks)
        guard !all.isEmpty else { throw OctoIntentError.emptyLibrary }
        await player.playShuffled(list: all)
        #endif
        return .result()
    }
}

struct PlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Tocar ou pausar"
    static let description = IntentDescription("Toca ou pausa a música do Octo; sem nada carregado, volta à última faixa.")

    #if !OCTO_WIDGET
    @Dependency private var player: AudioPlayerManager
    #endif

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !OCTO_WIDGET
        await player.handleExternalTogglePlayPause()
        #endif
        return .result()
    }
}
