import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(Surround714Player.self) private var surround714
    @Environment(StemsPlayer.self) private var stems
    @Environment(OfflineManager.self) private var offline
    /// Player de tela cheia aberto (nil = só o mini player). Ver `PlayerPresentation.swift`.
    @State private var openPlayer: FullPlayerKind?
    /// 0 = do tamanho do mini player, 1 = tela cheia. Animado pela mola e seguido pelo dedo.
    @State private var playerProgress: CGFloat = 0
    /// Quanto o dedo puxou o cartão para baixo: o cartão desliza inteiro, sem encolher, até soltar.
    @State private var playerDragOffset: CGFloat = 0
    /// Posições da miniatura e da capa grande, para a capa voar de uma à outra.
    @State private var hero = PlayerHeroModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Aberto e parado: só aí as abas por baixo saem do VoiceOver e a barra de status fica clara.
    @State private var playerSettled = false
    /// Onde o mini player está: o player cresce direto dele e encolhe de volta para ele.
    @State private var miniFrame: CGRect = .zero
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

    private func presentPlayer(_ kind: FullPlayerKind) {
        guard openPlayer == nil else {
            openPlayer = kind
            return
        }
        playerSettled = false
        playerProgress = 0
        playerDragOffset = 0
        openPlayer = kind
        // Um ciclo depois: a camada entra no tamanho exato do mini player e só então a mola expande.
        Task { @MainActor in
            animatePlayer(to: 1)
        }
    }

    private func closePlayer() {
        animatePlayer(to: 0)
    }

    /// Soltou o cartão: volta para cima ou se recolhe no mini player, continuando na velocidade do dedo.
    private func endPlayerDrag(close: Bool, velocity: CGFloat) {
        // A mola anima tudo junto numa curva só; a velocidade é a do topo do cartão,
        // dividida pela distância que o topo ainda vai percorrer.
        let miniTop = miniFrame.height > 1 ? miniFrame.minY : 0
        let currentTop = (1 - playerProgress) * miniTop + playerDragOffset
        let targetTop = close ? miniTop : 0
        let remaining = targetTop - currentTop
        let normalized = abs(remaining) > 1 ? Double(velocity / remaining) : 0
        animatePlayer(to: close ? 0 : 1, initialVelocity: min(max(normalized, -12), 12))
    }

    /// `initialVelocity` já vem normalizada pela distância que falta (0 = parte parado).
    private func animatePlayer(to target: CGFloat, initialVelocity: Double = 0) {
        playerSettled = false
        let animation = initialVelocity == 0
            ? PlayerExpandMotion.spring
            : PlayerExpandMotion.spring(initialVelocity: initialVelocity)
        withAnimation(animation) {
            playerProgress = target
            playerDragOffset = 0
        } completion: {
            // Outro toque ou arrasto pode ter mudado o destino no meio do caminho.
            guard playerProgress == target, playerDragOffset == 0 else { return }
            if target == 0 {
                openPlayer = nil
            } else {
                playerSettled = true
            }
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

    @ViewBuilder
    private var accessory: some View {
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
        // Com o player aberto, título e botões do mini player somem logo no começo e voltam só
        // no fim do fechar; a miniatura fica escondida porque a capa voadora está no lugar dela.
        .opacity(openPlayer == nil ? 1 : Double(max(0, 1 - playerProgress * 5)))
        .environment(\.playerHidesMiniArtwork, openPlayer != nil && !reduceMotion)
        .environment(hero)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { miniFrame = $0 }
    }

    private func openPendingTab() {
        guard pendingTab >= 0 else { return }
        selectedTab = pendingTab
        pendingTab = -1
    }

    var body: some View {
        tabs
            .onAppear(perform: openPendingTab)
            .onChange(of: pendingTab) { _, _ in openPendingTab() }
            // Player de tela cheia por cima das abas: expande direto do mini player sem dar zoom out no fundo.
            .overlay {
                if let kind = openPlayer {
                    // Em movimento (abrindo, fechando ou arrastando) a capa voadora substitui a real.
                    let flying = !playerSettled && !reduceMotion
                    ExpandingPlayerOverlay(
                        progress: playerProgress,
                        dragOffset: playerDragOffset,
                        miniFrame: miniFrame,
                        showsFlyingArtwork: flying,
                        reduceMotion: reduceMotion,
                        onDragBegan: { playerSettled = false },
                        onDrag: { translation in
                            // Segue o dedo 1:1 sem mola; pega o cartão até no meio da animação.
                            var instant = Transaction()
                            instant.disablesAnimations = true
                            withTransaction(instant) { playerDragOffset = max(translation, 0) }
                        },
                        onDragEnded: { close, velocity in endPlayerDrag(close: close, velocity: velocity) }
                    ) {
                        fullPlayer(kind)
                            .environment(\.colorScheme, .dark)
                            .environment(\.closeFullPlayer, closePlayer)
                            .environment(\.playerHidesFullArtwork, flying)
                    }
                    .environment(hero)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { closePlayer() }
                }
            }
            // Aviso de importação (Compartilhar → Octo, AirDrop, "+"): antes não havia retorno nenhum.
            .overlay(alignment: .top) { ImportNoticeBanner() }
    }
}

/// Layout compartilhado dos três mini players no acessório da barra de abas do iOS 26.
/// Recolhido (`.inline`, ao rolar), esconde subtítulo e avançar para o título não truncar.
private struct PlayerAccessoryBar<Subtitle: View>: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.playerHidesMiniArtwork) private var hidesArtwork
    @Environment(PlayerHeroModel.self) private var hero: PlayerHeroModel?
    let artwork: UIImage?
    let title: String
    let isPlaying: Bool
    var isLoading: Bool = false
    var isPlayPauseDisabled: Bool = false
    let onTap: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void
    @ViewBuilder let subtitle: () -> Subtitle

    private var isCompact: Bool { placement == .inline }

    var body: some View {
        HStack(spacing: isCompact ? 8 : 12) {
            Button(action: onTap) {
                HStack(spacing: isCompact ? 8 : 12) {
                    ArtworkView(image: artwork, cornerRadius: 7)
                        .frame(width: 32, height: 32)
                        // Ponto de partida (e de chegada, ao fechar) da capa voadora.
                        .opacity(hidesArtwork ? 0 : 1)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { hero?.miniArtwork = $0 }
                        .onChange(of: artwork, initial: true) { _, image in hero?.miniImage = image }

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
        .padding(.horizontal, 10)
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
