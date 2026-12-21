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
            .foregroundStyle(.secondary)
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
    let tint: Color?
    let onSelect: (Int) -> Void
    private let trailing: Trailing

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.self) private var environment
    @Namespace private var selectionNS

    init(
        titles: [String],
        selected: Int,
        tint: Color?,
        onSelect: @escaping (Int) -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.titles = titles
        self.selected = selected
        self.tint = tint
        self.onSelect = onSelect
        self.trailing = trailing()
    }

    var body: some View {
        let activeTint = ArtworkTint.resolvedSRGB(tint ?? Color.accentColor, in: environment)
        HStack(spacing: 6) {
            AirPlayRoutePicker(isDark: colorScheme == .dark)
                .frame(width: 44, height: 44)

            HStack(spacing: 2) {
                ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                    let isSelected = index == selected
                    Button {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { onSelect(index) }
                    } label: {
                        Text(title)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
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
                // Cápsula única deslizante sem `glassEffect` aninhado (evita flash de cor).
                if titles.indices.contains(selected) {
                    Capsule()
                        .fill(activeTint.opacity(0.48))
                        .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.75))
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
        .octoGlass(in: Capsule(), interactive: true)
    }
}

extension StudioPanelBar where Trailing == EmptyView {
    init(
        titles: [String],
        selected: Int,
        tint: Color?,
        onSelect: @escaping (Int) -> Void
    ) {
        self.init(titles: titles, selected: selected, tint: tint, onSelect: onSelect) {
            EmptyView()
        }
    }
}


/// Grabber do topo dos players de tela cheia (como no app Música). Substitui a barra de
/// navegação do sistema: a altura dela só ficava final no fim do zoom e o conteúdo "assentava"
/// depois. Aqui a altura é fixa. Fechar é puxar para baixo ou tocar nele.
struct PlayerGrabber: View {
    @Environment(\.closeFullPlayer) private var closeFullPlayer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // O player é uma camada do app (`PlayerPresentation.swift`), não uma tela apresentada:
        // `dismiss` sozinho não o fecharia. Fica como reserva se um dia ele for apresentado.
        Button {
            if let closeFullPlayer { closeFullPlayer() } else { dismiss() }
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
