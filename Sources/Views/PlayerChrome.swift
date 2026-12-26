import SwiftUI

/// Barra de progresso compartilhada pelos players em tela cheia.
/// Só esta view observa `clock.time` para evitar redesenhar o player inteiro 2x/s.
struct PlayerProgressSection: View {
    let clock: PlaybackClock
    let duration: Double
    var accent: Color = .primary
    var isDisabled: Bool = false
    let onSeek: (Double) -> Void

    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0

    private var displayedTime: Double {
        isScrubbing ? scrubTime : clock.time
    }

    var body: some View {
        VStack(spacing: 6) {
            SleekScrubBar(
                value: displayedTime,
                duration: max(duration, 1),
                accent: accent,
                isScrubbing: $isScrubbing
            ) { newTime in
                scrubTime = newTime
            } onCommit: { finalTime in
                onSeek(finalTime)
            }
            .disabled(isDisabled)

            HStack {
                Text(DurationFormatter.clock(displayedTime))
                Spacer()
                Text("-\(DurationFormatter.clock(max(duration - displayedTime, 0)))")
            }
            .font(.caption2.monospacedDigit().weight(.medium))
            .foregroundStyle(Color.white.opacity(0.75))
        }
    }
}

/// Linha de transporte compartilhada pelos players em tela cheia (anterior, play/pausa, próxima).
struct PlayerTransportControls: View {
    let isPlaying: Bool
    var isLoading: Bool = false
    var isPlayPauseDisabled: Bool = false
    var loadingAccessibilityLabel: String? = nil
    var enableSkipWiggle: Bool = false
    let onPrevious: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void

    /// Contadores dos toques em anterior/próxima: cada toque balança a seta para o lado dela.
    @State private var previousWiggleCount = 0
    @State private var nextWiggleCount = 0

    private var playPauseAccessibilityLabel: String {
        if isLoading, let loadingAccessibilityLabel {
            return loadingAccessibilityLabel
        }
        return isPlaying ? "Pausar" : "Reproduzir"
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                if enableSkipWiggle { previousWiggleCount += 1 }
                onPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 30, weight: .regular))
                    .symbolEffect(.wiggle.left.byLayer, value: previousWiggleCount)
                    .frame(width: 64, height: 64)
                    .contentShape(Circle())
            }
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Faixa anterior")

            Button {
                onPlayPause()
            } label: {
                ZStack {
                    if isLoading {
                        ProgressView()
                            .scaleEffect(1.1)
                    } else {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 46, weight: .regular))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 80, height: 80)
                .contentShape(Circle())
            }
            .frame(maxWidth: .infinity)
            .disabled(isPlayPauseDisabled)
            .accessibilityLabel(playPauseAccessibilityLabel)

            Button {
                if enableSkipWiggle { nextWiggleCount += 1 }
                onNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 30, weight: .regular))
                    .symbolEffect(.wiggle.right.byLayer, value: nextWiggleCount)
                    .frame(width: 64, height: 64)
                    .contentShape(Circle())
            }
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Próxima faixa")
        }
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
        .padding(.horizontal, 40)
    }
}

/// Barra de vidro de baixo dos players em tela cheia: saída (AirPlay) à esquerda e o seletor
/// do painel do meio. Um botão opcional à direita ocupa o lugar da fila; sem ele fica um espaço
/// igual, para o seletor ficar centrado.
struct StudioPanelBar<Trailing: View>: View {
    let titles: [String]
    let selected: Int
    let onSelect: (Int) -> Void
    private let trailing: Trailing

    @Namespace private var selectionNS
    @Environment(\.playerIsMorphing) private var isMorphing

    init(
        titles: [String],
        selected: Int,
        onSelect: @escaping (Int) -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.titles = titles
        self.selected = selected
        self.onSelect = onSelect
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 6) {
            AirPlayRoutePicker(isDark: true)
                .frame(width: 44, height: 44)

            HStack(spacing: 2) {
                ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                    let isSelected = index == selected
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { onSelect(index) }
                    } label: {
                        Text(title)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(Color.white.opacity(isSelected ? 1 : 0.75))
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .matchedGeometryEffect(id: index, in: selectionNS, properties: .frame, isSource: true)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .background {
                if titles.indices.contains(selected) {
                    Capsule()
                        .fill(Color.white.opacity(0.20))
                        .matchedGeometryEffect(id: selected, in: selectionNS, properties: .frame, isSource: false)
                        .allowsHitTesting(false)
                }
            }
            .padding(3)

            if Trailing.self == EmptyView.self {
                Color.clear.frame(width: 44, height: 44)
            } else {
                trailing.frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        // Enquanto o cartão é de vidro, a barra usa um preenchimento simples: vidro dentro de vidro
        // não renderiza direito.
        .background(Color.white.opacity(isMorphing ? 0.12 : 0), in: Capsule())
        .octoGlass(in: Capsule(), isActive: !isMorphing, interactive: true)
    }
}

extension StudioPanelBar where Trailing == EmptyView {
    init(
        titles: [String],
        selected: Int,
        onSelect: @escaping (Int) -> Void
    ) {
        self.init(titles: titles, selected: selected, onSelect: onSelect) {
            EmptyView()
        }
    }
}


/// Grabber do topo dos players de tela cheia (como no app Música). Fechar é puxar para baixo ou tocar nele.
struct PlayerGrabber: View {
    @Environment(\.closeFullPlayer) private var closeFullPlayer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button {
            if let closeFullPlayer {
                closeFullPlayer()
            } else {
                dismiss()
            }
        } label: {
            Capsule()
                .fill(Color.secondary.opacity(0.55))
                .frame(width: 38, height: 5)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Fechar")
    }
}

/// Molde único dos 3 players em tela cheia (Biblioteca, Stems e 7.1.4).
/// Mantém espaçamentos, fundo desfocado, animação da capa, progresso, transporte e barra inferior
/// idênticos entre eles; cada player injeta só suas particularidades.
struct FullPlayerLayout<
    AlternatePanel: View,
    UnderStage: View,
    FormatRow: View,
    Notices: View,
    SecondaryControls: View,
    BarTrailing: View
>: View {
    let artwork: UIImage?
    let title: String
    let subtitle: String
    let isPlaying: Bool
    var isLoading: Bool = false
    var isPlayPauseDisabled: Bool = false
    var isProgressDisabled: Bool = false
    var loadingAccessibilityLabel: String? = nil
    let showAlternatePanel: Bool
    let clock: PlaybackClock
    let duration: Double
    let onSeek: (Double) -> Void
    let onPrevious: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void
    let panelTitles: [String]
    let selectedPanelIndex: Int
    let onSelectPanel: (Int) -> Void
    /// Luzes que se movem com a música (só o player principal tem; opcional nos Ajustes).
    var livingBackground: LivingBackground? = nil
    @ViewBuilder let alternatePanel: () -> AlternatePanel
    @ViewBuilder let underStage: () -> UnderStage
    @ViewBuilder let formatRow: () -> FormatRow
    @ViewBuilder let notices: () -> Notices
    @ViewBuilder let secondaryControls: () -> SecondaryControls
    @ViewBuilder let barTrailing: () -> BarTrailing

    @Environment(\.playerArtworkInFlight) private var artworkInFlight

    private let artworkRadius: CGFloat = 14
    private var artworkScale: CGFloat { isPlaying ? 1.0 : 0.9 }

    private static var paneTransition: AnyTransition {
        .asymmetric(
            insertion: .scale(scale: 0.92).combined(with: .opacity)
                .animation(.spring(response: 0.4, dampingFraction: 0.85).delay(0.1)),
            removal: .opacity.animation(.easeOut(duration: 0.1))
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            PlayerGrabber()

            Spacer(minLength: 8)

            // Capa ou painel alternativo sempre no mesmo quadrado, para título e controles não pularem.
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 400, maxHeight: 400)
                .overlay {
                    ZStack {
                        if showAlternatePanel {
                            alternatePanel()
                                .transition(Self.paneTransition)
                        } else {
                            ArtworkView(image: artwork, cornerRadius: artworkRadius)
                                .aspectRatio(1, contentMode: .fit)
                                .scaleEffect(artworkScale)
                                .shadow(
                                    color: Color.black.opacity(isPlaying ? 0.45 : 0.22),
                                    radius: isPlaying ? 32 : 12,
                                    y: isPlaying ? 16 : 6
                                )
                                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: isPlaying)
                                .opacity(artworkInFlight ? 0 : 1)
                                .transition(Self.paneTransition)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: showAlternatePanel)
                // Destino da capa que voa do mini player (ver `PlayerMorph.swift`).
                .anchorPreference(key: PlayerArtworkSlotKey.self, value: .bounds) { bounds in
                    PlayerArtworkSlot(
                        bounds: bounds,
                        image: artwork,
                        scale: artworkScale,
                        radius: artworkRadius,
                        showsArtwork: !showAlternatePanel
                    )
                }

            underStage()

            // Título e subtítulo
            VStack(alignment: .leading, spacing: 3) {
                MarqueeText(text: title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)

                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(Color.white.opacity(0.78))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 24)

            formatRow()
                .padding(.top, 12)

            notices()

            PlayerProgressSection(
                clock: clock,
                duration: duration,
                isDisabled: isProgressDisabled,
                onSeek: onSeek
            )
            .padding(.top, 20)

            PlayerTransportControls(
                isPlaying: isPlaying,
                isLoading: isLoading,
                isPlayPauseDisabled: isPlayPauseDisabled,
                loadingAccessibilityLabel: loadingAccessibilityLabel,
                enableSkipWiggle: true,
                onPrevious: onPrevious,
                onPlayPause: onPlayPause,
                onNext: onNext
            )
            .padding(.top, 14)

            if SecondaryControls.self != EmptyView.self {
                secondaryControls()
                    .padding(.top, 10)
            }

            Spacer(minLength: 16)

            StudioPanelBar(
                titles: panelTitles,
                selected: selectedPanelIndex,
                onSelect: onSelectPanel,
                trailing: barTrailing
            )
            .padding(.bottom, 10)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(PlayerLayerFade(layer: \.controls))
        .background {
            ZStack {
                ArtworkBlurBackground(artwork: artwork)
                livingBackground
            }
            .modifier(PlayerLayerFade(layer: \.background))
        }
        .tint(.white)
    }
}
