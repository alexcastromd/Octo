import AppIntents
import SwiftUI
import TipKit

@main
struct OctoApp: App {
    @State private var authService: GoogleAuthService
    @State private var offlineManager: OfflineManager
    @State private var playerManager: AudioPlayerManager
    @State private var wifiServer = WiFiUploadServer()
    @State private var surround714: Surround714Player
    @State private var stems: StemsPlayer
    @State private var presetStore: ChannelPresetStore
    @State private var driveUploads: DriveUploadManager
    @State private var playlists: PlaylistStore
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appTheme") private var appThemeRaw: String = AppTheme.system.rawValue

    init() {
        // Dicas do sistema (TipKit), ex.: a do Palco.
        try? Tips.configure()

        // Criados aqui (e não só na tela) porque os atalhos da Siri e da Central de Controle
        // podem abrir o app em segundo plano, sem janela: o player precisa estar ligado à
        // biblioteca mesmo assim.
        let auth = GoogleAuthService()
        #if DEBUG
        let isDemoLibrary = ProcessInfo.processInfo.arguments.contains("-uiTestDemoLibrary")
        let offline = OfflineManager(scanOnInit: !isDemoLibrary)
        if isDemoLibrary {
            offline.loadUITestDemoLibrary()
        } else {
            offline.resumeBackgroundDownloads()
        }
        #else
        let offline = OfflineManager()
        offline.resumeBackgroundDownloads()
        #endif
        let uploads = DriveUploadManager(auth: auth, offline: offline)
        #if DEBUG
        // A biblioteca de demonstração não mexe nas playlists de verdade.
        let playlistStore = PlaylistStore(url: isDemoLibrary ? nil : offline.playlistsURL)
        if !isDemoLibrary { uploads.resume() }
        #else
        let playlistStore = PlaylistStore(url: offline.playlistsURL)
        uploads.resume()
        #endif
        let player = AudioPlayerManager()
        let surround = Surround714Player()
        let stemsPlayer = StemsPlayer()
        let presets = ChannelPresetStore()
        player.bind(auth: auth, offline: offline)
        player.presetStore = presets
        // Restaura a última sessão já na inicialização (e não só no onAppear da janela):
        // se o iOS acordar o app em segundo plano pelo botão Play da tela bloqueada ou
        // Central de Controle, a faixa já está pronta para tocar em vez de cair no Apple Music.
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTestSampleTrack") {
            player.loadUITestSampleTrack()
        } else {
            player.restoreSession()
        }
        #else
        player.restoreSession()
        #endif
        surround.offline = offline
        surround.mainPlayer = player
        player.surround714Player = surround
        stemsPlayer.offline = offline
        stemsPlayer.mainPlayer = player
        player.stemsPlayer = stemsPlayer
        _authService = State(initialValue: auth)
        _offlineManager = State(initialValue: offline)
        _playerManager = State(initialValue: player)
        _surround714 = State(initialValue: surround)
        _stems = State(initialValue: stemsPlayer)
        _presetStore = State(initialValue: presets)
        _driveUploads = State(initialValue: uploads)
        _playlists = State(initialValue: playlistStore)

        // O que as ações (App Intents) recebem por @Dependency.
        AppDependencyManager.shared.add { player }
        AppDependencyManager.shared.add { offline }
        AppDependencyManager.shared.add { playlistStore }
    }

    private var selectedTheme: AppTheme {
        AppTheme(rawValue: appThemeRaw) ?? .system
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(authService)
                .environment(offlineManager)
                .environment(playerManager)
                .environment(wifiServer)
                .environment(surround714)
                .environment(stems)
                .environment(presetStore)
                .environment(driveUploads)
                .environment(playlists)
                .preferredColorScheme(selectedTheme.colorScheme)
                .onAppear {
                    // Atualiza os álbuns que a Siri reconhece em "Tocar <álbum> no Octo"
                    // de forma assíncrona e coalescida com a carga inicial da biblioteca.
                    offlineManager.syncAppShortcutsIfNeeded()
                }
                // "Abrir com Octo" / Compartilhar → Octo no app Arquivos, AirDrop, anexos
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    Task { await offlineManager.importExternalFiles([url]) }
                }
                // Entrou de novo no Google: os envios parados continuam.
                .onChange(of: authService.canUpload) { _, canUpload in
                    if canUpload { driveUploads.start() }
                }
                .onChange(of: scenePhase) { _, phase in
                    // O app fica vivo em segundo plano tocando música; não deixa
                    // o servidor Wi-Fi aberto na rede sem ninguém olhando.
                    if phase == .background {
                        playerManager.saveSession()
                        playerManager.flushSession()
                        // As misturas do Estúdio também são gravadas em segundo plano.
                        StemsMixStore.flush()
                        // O índice é gravado em segundo plano: garante a última gravação
                        // antes de o iOS poder encerrar o app.
                        offlineManager.flushIndex()
                        wifiServer.stop()
                    }
                }
        }
        // Os downloads do Drive terminaram com o app suspenso ou fechado.
        .backgroundTask(.urlSession(OfflineManager.downloadSessionID)) {
            await offlineManager.finishBackgroundDownloads()
        }
        // Um envio ao Drive terminou com o app suspenso ou fechado.
        .backgroundTask(.urlSession(DriveUploadManager.sessionID)) {
            await driveUploads.finishBackgroundEvents()
        }
    }
}
