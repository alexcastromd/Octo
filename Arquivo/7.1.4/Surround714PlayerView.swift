import SwiftUI
import TipKit

/// Player of the 7.1.4 area: artwork, Palco with the 12 speakers, progress and controls.
struct Surround714PlayerView: View {
    @Environment(Surround714Player.self) private var player
    @State private var isMetering = false
    /// Capa ou Palco no quadrado do meio, como no player principal. Lembrado entre aberturas.
    @AppStorage("s714.panel") private var panelRaw = Panel.palco.rawValue

    enum Panel: String, CaseIterable, Identifiable {
        case capa, palco
        var id: String { rawValue }
        var title: String { self == .capa ? "Capa" : "Palco" }
    }

    private var panel: Panel { Panel(rawValue: panelRaw) ?? .palco }

    var body: some View {
        FullPlayerLayout(
            artwork: player.artwork,
            title: player.current?.title ?? "Nenhuma faixa",
            subtitle: player.current?.artist ?? "",
            isPlaying: player.isPlaying,
            showAlternatePanel: panel == .palco,
            clock: player.clock,
            duration: player.duration,
            onSeek: { player.seek(to: $0) },
            onPrevious: { player.previous() },
            onPlayPause: { player.togglePlayPause() },
            onNext: { player.next() },
            panelTitles: Panel.allCases.map(\.title),
            selectedPanelIndex: Panel.allCases.firstIndex(of: panel) ?? 1,
            onSelectPanel: { index in
                panelRaw = Panel.allCases[index].rawValue
            },
            alternatePanel: {
                LiveChannelStage(
                    meter: player.meter,
                    labels: player.labels,
                    muted: player.mutedChannels,
                    isPlaying: player.isPlaying,
                    onTap: { player.toggleMute(channel: $0); StageTip.done() },
                    onLongPress: { player.solo(channel: $0); StageTip.done() }
                )
                .padding(6)
            },
            underStage: {
                if panel == .palco {
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            ChannelPresetButton(
                                labels: player.labels,
                                activeID: player.activePresetID,
                                hasEdits: player.isMixerTouched,
                                onApply: { player.applyPreset($0) },
                                onClear: { player.resetMixer() }
                            )
                            .popoverTip(StageTip(), arrowEdge: .bottom)

                            if player.isMixerTouched {
                                StageResetButton { player.resetMixer() }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    .font(.caption)
                    .padding(.top, 8)
                    .animation(.easeInOut(duration: 0.2), value: player.isMixerTouched)
                }
            },
            formatRow: {
                HStack(spacing: 10) {
                    PlayerFormatBadge(icon: "hifispeaker.2.fill", title: "7.1.4", detail: "12 canais")
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    Picker("Saída", selection: Binding(get: { player.mode }, set: { player.mode = $0 })) {
                        Text("3D").tag(Surround714Player.Mode.headphones3D)
                        Text("Sistema").tag(Surround714Player.Mode.system)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Saída")
                    .accessibilityHint(player.mode == .headphones3D
                        ? "O app posiciona as 12 caixas em volta de você, com as 4 alturas por cima."
                        : "Os 12 canais vão para o iOS como 7.1.4 e o sistema decide como tocar.")
                }
            },
            notices: {
                if player.fellBackFrom3D {
                    Label("O modo 3D falhou na última vez e foi trocado por Sistema.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }

                if let error = player.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }
            },
            secondaryControls: {
                EmptyView()
            },
            barTrailing: {
                EmptyView()
            }
        )
        .onAppear {
            syncMetering(panel == .palco)
        }
        .onDisappear {
            syncMetering(false)
        }
        .onChange(of: panelRaw) { _, _ in
            syncMetering(panel == .palco)
        }
    }

    private func syncMetering(_ shouldMeter: Bool) {
        if shouldMeter && !isMetering {
            player.beginMetering()
            isMetering = true
        } else if !shouldMeter && isMetering {
            player.endMetering()
            isMetering = false
        }
    }
}

// Ficava no `ContentView.swift`, junto do `PlayerAccessoryBar`.
/// Mini player da área 7.1.4 (mesmo visual do principal).
private struct Surround714MiniBar: View {
    @Environment(Surround714Player.self) private var player
    let pair: Surround714Pair
    let onTap: () -> Void

    var body: some View {
        PlayerAccessoryBar(
            artwork: player.artwork,
            title: pair.title,
            isPlaying: player.isPlaying,
            onTap: onTap,
            onPlayPause: { player.togglePlayPause() },
            onNext: { player.next() }
        ) {
            HStack(spacing: 5) {
                if !pair.artist.isEmpty { Text(pair.artist).lineLimit(1) }
                Text(pair.artist.isEmpty ? "7.1.4" : "• 7.1.4")
                    .fontWeight(.semibold)
            }
        }
    }
}
