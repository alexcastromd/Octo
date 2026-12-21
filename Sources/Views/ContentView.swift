import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(Surround714Player.self) private var surround714
    @Environment(StemsPlayer.self) private var stems
    @Environment(OfflineManager.self) private var offline
    /// Player de tela cheia aberto (nil = só o mini player). Ver `PlayerPresentation.swift`.
    @State private var openPlayer: FullPlayerKind?
    /// 0 = do tamanho do mini player, 1 = tela cheia. Só a mola mexe nele.
    @State private var playerProgress: CGFloat = 0
    /// Quanto o dedo puxou o player para baixo, em pontos.
    @State private var playerDrag: CGFloat = 0
    @State private var playerClosing = false
    /// Do começo do abrir (ou do fechar) até parar; o arrasto com o dedo não conta.
    @State private var playerMorphing = false
    /// Identifica a última animação: o fim de uma que foi interrompida é ignorado.
    @State private var playerMotionID = 0
    /// Aberto e parado: só aí as abas por baixo saem do VoiceOver e a barra de status fica clara.
    @State private var playerSettled = false
    /// Onde o mini player está: o player cresce direto dele e encolhe de volta para ele.
    @State private var miniFrame: CGRect = .zero
    /// Mini player recolhido ao lado da barra de abas (ao rolar a lista).
    @State private var miniIsCompact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    /// Telas abertas com fundo escuro (álbum pintado com a cor da capa), mesmo com o app no modo claro.
    @State private var backdrop = ScreenBackdrop()
    @State private var selectedTab = 0
    /// Aba pedida por um atalho ("Abrir o Estúdio"), lida ao abrir e quando muda.
    @AppStorage(PendingTab.key) private var pendingTab = -1

    /// A busca é uma aba com papel de busca: no iOS 26 vira a lupa de vidro separada, ao lado
    /// da barra de abas, como no app Música.
    private var tabs: some View {
        TabView(selection: $selectedTab) {
            Tab("Biblioteca", systemImage: "square.stack.fill", value: 0) {
                OfflineLibraryView()
            }
            Tab("Estúdio", systemImage: "slider.horizontal.3", value: 3) {
                Surround714View(
                    onOpenStemsPlayer: { presentPlayer(.stems) }
                )
            }
            Tab("Ajustes", systemImage: "gearshape", value: 2) {
                SettingsView()
            }
            // Fontes ao lado da Busca: as duas servem para achar música.
            Tab("Fontes", systemImage: "icloud", value: 1) {
                DriveBrowserView()
            }
            Tab("Buscar", systemImage: "magnifyingglass", value: 4, role: .search) {
                LibrarySearchView()
            }
        }
        // Mini player no lugar do sistema (acima da barra de abas), como no app Música:
        // recolhe junto com a barra ao rolar e some quando não há nada tocando.
        .modifier(PlayerTabAccessoryModifier(isEnabled: hasActiveTrack) { accessory })
        .tabBarMinimizeBehavior(.onScrollDown)
        // A aba Estúdio é sempre escura (como entrar numa sala de mixagem); as outras seguem o sistema.
        // Quando o player está aberto e parado (cobrindo 100% da tela), força modo escuro para a barra
        // de status ficar branca sem alterar a aparência das abas durante a animação.
        .preferredColorScheme(selectedTab == 3 || playerSettled ? .dark : nil)
        .accessibilityHidden(playerSettled)
    }

    /// Aparência do que está atrás do mini player. O vidro do sistema a descobre sozinho; o cartão da
    /// transição precisa ser avisado, senão nasce claro (e com texto preto) sobre um álbum escuro.
    private var backdropScheme: ColorScheme {
        backdrop.isDark ? .dark : colorScheme
    }

    private func presentPlayer(_ kind: FullPlayerKind) {
        guard openPlayer == nil else {
            openPlayer = kind
            // Tocou de novo enquanto ainda fechava: volta a abrir de onde está.
            if playerClosing { expandPlayer() }
            return
        }
        playerSettled = false
        playerProgress = 0
        playerDrag = 0
        playerClosing = false
        playerMorphing = true
        openPlayer = kind
        // Um ciclo depois: a camada entra no tamanho exato do mini player e só então a mola expande.
        Task { @MainActor in
            expandPlayer()
        }
    }

    private func expandPlayer() {
        playerSettled = false
        playerMotionID += 1
        let id = playerMotionID
        // `.removed`: só quando o cartão para de verdade. O fim "lógico" da mola chega com ele ainda
        // andando, e `playerSettled` muda a aparência da janela inteira: a abertura engasgava ali.
        withAnimation(
            reduceMotion ? PlayerExpandMotion.reduced : PlayerExpandMotion.settle,
            completionCriteria: .removed
        ) {
            playerProgress = 1
            playerDrag = 0
            playerClosing = false
        } completion: {
            guard id == playerMotionID else { return }
            playerSettled = true
            playerMorphing = false
        }
    }

    private func closePlayer(velocity: CGFloat = 0) {
        playerSettled = false
        playerMorphing = true
        playerMotionID += 1
        let id = playerMotionID
        // `playerDrag` fica parado: é o ponto de onde o cartão começa a encolher.
        // `.removed` espera também o leve ressalto do fim, para o cartão não sumir antes.
        withAnimation(
            reduceMotion ? PlayerExpandMotion.reduced : PlayerExpandMotion.close(velocity: velocity),
            completionCriteria: .removed
        ) {
            playerProgress = 0
            playerClosing = true
        } completion: {
            guard id == playerMotionID else { return }
            openPlayer = nil
            playerDrag = 0
            playerClosing = false
            playerMorphing = false
        }
    }

    @ViewBuilder
    private func fullPlayer(_ kind: FullPlayerKind) -> some View {
        switch kind {
        case .surround714:
            Surround714PlayerView()
        case .stems:
            StemsPlayerView()
        case .nowPlaying:
            NowPlayingView()
        }
    }

    private var hasActiveTrack: Bool {
        (surround714.isFrontmost && surround714.current != nil)
            || (stems.isFrontmost && stems.current != nil)
            || player.currentTrack != nil
    }

    private var accessory: some View {
        miniBar
            // Com o player aberto quem aparece é a cópia que viaja no cartão.
            .opacity(openPlayer == nil ? 1 : 0)
            .modifier(MiniPlayerPlacementReader { miniIsCompact = $0 })
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { miniFrame = $0 }
    }

    /// Conteúdo do mini player, usado na barra de abas e no topo do cartão durante a transição.
    private var miniBar: some View {
        ZStack {
            if surround714.isFrontmost, let pair = surround714.current {
                Surround714MiniBar(pair: pair) { presentPlayer(.surround714) }
            } else if stems.isFrontmost, let track = stems.current {
                StemsMiniBar(track: track) { presentPlayer(.stems) }
            } else if let track = player.currentTrack {
                MiniPlayerBar(track: track) { presentPlayer(.nowPlaying) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openPendingTab() {
        guard pendingTab >= 0 else { return }
        selectedTab = pendingTab
        pendingTab = -1
    }

    var body: some View {
        tabs
            .environment(backdrop)
            .onAppear(perform: openPendingTab)
            .onChange(of: pendingTab) { _, _ in openPendingTab() }
            // Player de tela cheia por cima das abas: expande direto do mini player sem dar zoom out no fundo.
            .overlay {
                if let kind = openPlayer {
                    ExpandingPlayerOverlay(
                        progress: playerProgress,
                        drag: playerDrag,
                        isClosing: playerClosing,
                        isResting: playerSettled,
                        isOpening: playerMorphing && !playerClosing,
                        backdropScheme: backdropScheme,
                        miniFrame: miniFrame,
                        onDragBegan: {
                            guard !playerClosing else { return }
                            // O dedo assume: o fim da abertura interrompida não conta mais.
                            playerMotionID += 1
                            playerMorphing = false
                            playerSettled = false
                        },
                        onDrag: { value in
                            guard !playerClosing else { return }
                            // Segue o dedo sem mola.
                            var instant = Transaction()
                            instant.disablesAnimations = true
                            withTransaction(instant) { playerDrag = value }
                        },
                        onDragEnded: { close, velocity in
                            guard !playerClosing else { return }
                            if close { closePlayer(velocity: velocity) } else { expandPlayer() }
                        }
                    ) {
                        miniBar.environment(\.flyingMiniIsCompact, miniIsCompact)
                    } content: {
                        fullPlayer(kind)
                            .environment(\.colorScheme, .dark)
                            .environment(\.closeFullPlayer, { closePlayer() })
                            .environment(\.playerArtworkInFlight, !playerSettled)
                            .environment(\.playerIsMorphing, playerMorphing)
                    }
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { closePlayer() }
                }
            }
            // Aviso de importação (Compartilhar → Octo, AirDrop, "+"): antes não havia retorno nenhum.
            .overlay(alignment: .top) { ImportNoticeBanner() }
    }
}

/// Avisa se o mini player está recolhido. Só views dentro do acessório recebem essa informação.
private struct MiniPlayerPlacementReader: ViewModifier {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let onChange: (Bool) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: placement == .inline, initial: true) { _, isCompact in onChange(isCompact) }
    }
}

/// Layout compartilhado dos três mini players no acessório da barra de abas do iOS 26.
/// Recolhido (`.inline`, ao rolar), esconde subtítulo e avançar para o título não truncar.
private struct PlayerAccessoryBar<Subtitle: View>: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.flyingMiniIsCompact) private var flyingIsCompact
    let artwork: UIImage?
    let title: String
    let isPlaying: Bool
    var isLoading: Bool = false
    var isPlayPauseDisabled: Bool = false
    let onTap: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void
    @ViewBuilder let subtitle: () -> Subtitle

    private var isCompact: Bool { flyingIsCompact ?? (placement == .inline) }

    var body: some View {
        HStack(spacing: isCompact ? 8 : 12) {
            Button(action: onTap) {
                HStack(spacing: isCompact ? 8 : 12) {
                    ArtworkView(image: artwork, cornerRadius: MiniPlayerMetrics.artworkRadius)
                        .frame(width: MiniPlayerMetrics.artworkSize, height: MiniPlayerMetrics.artworkSize)
                        // Na cópia em movimento a capa é desenhada pela transição.
                        .opacity(flyingIsCompact == nil ? 1 : 0)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if !isCompact {
                            subtitle()
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Carregando, o botão continua tocável (mostra o indicador no lugar do ícone):
            // antes ele sumia e, com a rede travada, não dava para pausar daqui.
            Button(action: onPlayPause) {
                ZStack {
                    if isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .foregroundStyle(.primary)
                    }
                }
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isPlayPauseDisabled)
            .accessibilityLabel(isLoading && isPlayPauseDisabled ? "Carregando" : (isPlaying ? "Pausar" : "Reproduzir"))

            if !isCompact {
                Button(action: onNext) {
                    Image(systemName: "forward.fill")
                        .font(.body)
                        .foregroundStyle(.primary)
                        .frame(width: 32, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Próxima faixa")
            }
        }
        .padding(.horizontal, MiniPlayerMetrics.horizontalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Capsule())
    }
}

/// Mini player da área 7.1.4 (mesmo visual do principal).
private struct Surround714MiniBar: View {
    @Environment(Surround714Player.self) private var player
    @Environment(OfflineManager.self) private var offline
    let pair: Surround714Pair
    let onTap: () -> Void

    var body: some View {
        PlayerAccessoryBar(
            artwork: offline.artworkImage(for: pair.base.artworkFilename, size: .thumb),
            title: pair.title,
            isPlaying: player.isPlaying,
            onTap: onTap,
            onPlayPause: { player.togglePlayPause() },
            onNext: { player.next() }
        ) {
            HStack(spacing: 5) {
                if !pair.artist.isEmpty { Text(pair.artist).lineLimit(1) }
                Text(pair.artist.isEmpty ? "7.1.4" : "• 7.1.4")
                    .foregroundStyle(StudioTheme.surroundAccent)
                    .fontWeight(.semibold)
            }
        }
    }
}

/// Mini player das músicas em stems (mesmo visual do principal).
private struct StemsMiniBar: View {
    @Environment(StemsPlayer.self) private var player
    @Environment(OfflineManager.self) private var offline
    let track: StemsTrack
    let onTap: () -> Void

    var body: some View {
        PlayerAccessoryBar(
            artwork: offline.artworkImage(for: track.item.artworkFilename, size: .thumb),
            title: track.title,
            isPlaying: player.isPlaying,
            isLoading: player.isLoading,
            isPlayPauseDisabled: player.isLoading || !player.isReady,
            onTap: onTap,
            onPlayPause: { player.togglePlayPause() },
            onNext: { player.next() }
        ) {
            HStack(spacing: 5) {
                if !track.artist.isEmpty { Text(track.artist).lineLimit(1) }
                Text(track.artist.isEmpty ? "Stems" : "• Stems")
                    .foregroundStyle(StudioTheme.stemsAccent)
                    .fontWeight(.semibold)
            }
        }
    }
}

private struct MiniPlayerBar: View {
    @Environment(AudioPlayerManager.self) private var player
    let track: DriveItem
    let onTap: () -> Void

    var body: some View {
        PlayerAccessoryBar(
            artwork: player.currentArtwork,
            title: track.displayTitle,
            isPlaying: player.isPlaying,
            isLoading: player.isLoading,
            onTap: onTap,
            onPlayPause: { player.togglePlayPause() },
            onNext: { Task { await player.nextTrack() } }
        ) {
            HStack(spacing: 5) {
                let showsBadge = player.streamInfo.isInspected && player.streamInfo.sourceChannels >= 6
                if track.metaArtist != nil {
                    Text(track.displayArtist)
                        .lineLimit(1)
                } else if !showsBadge {
                    // Sem artista: o formato entra no lugar, mas só uma vez
                    // (antes aparecia "7.1 (8 ch) • 7.1 (8 ch)").
                    Text(player.streamInfo.shortChannelBadge)
                }
                if showsBadge {
                    Text(track.metaArtist != nil ? "• \(player.streamInfo.shortChannelBadge)" : player.streamInfo.shortChannelBadge)
                        .foregroundStyle(Color.accentColor)
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

/// Compatibilidade iOS 26.0 / 26.1 para ocultar o acessório inferior quando não há faixa ativa.
private struct PlayerTabAccessoryModifier<Accessory: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder let accessory: () -> Accessory

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled, content: accessory)
        } else {
            content.tabViewBottomAccessory {
                if isEnabled {
                    accessory()
                }
            }
        }
    }
}
