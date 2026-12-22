import SwiftUI

// MARK: - Player

/// Player dos stems: o MESMO desenho e o mesmo comportamento do "Tocando agora" (grabber, quadrado
/// fixo no meio, fundo escolhido em Ajustes, cores do álbum, animação de abrir). A única diferença:
/// no lugar do Palco (o arquivo é estéreo: não há canais) o painel é "Stems", a lista dos grupos.
struct StemsPlayerView: View {
    @Environment(StemsPlayer.self) private var player
    @AppStorage("stems.panel") private var panelRaw = Panel.stems.rawValue

    enum Panel: String, CaseIterable, Identifiable {
        case capa, stems
        var id: String { rawValue }
        var title: String { self == .capa ? "Capa" : "Stems" }
    }

    private var panel: Panel { Panel(rawValue: panelRaw) ?? .stems }

    private var subtitle: String {
        guard let track = player.current else { return "" }
        if track.artist.isEmpty { return track.album }
        return track.album.isEmpty ? track.artist : "\(track.artist) — \(track.album)"
    }

    var body: some View {
        FullPlayerLayout(
            artwork: player.artwork,
            title: player.current?.title ?? "Nenhuma faixa",
            subtitle: subtitle,
            isPlaying: player.isPlaying,
            isLoading: player.isLoading,
            isPlayPauseDisabled: player.isLoading || !player.isReady,
            isProgressDisabled: !player.isReady,
            loadingAccessibilityLabel: "Carregando",
            showAlternatePanel: panel == .stems,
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
                StemsGroupList()
            },
            underStage: {
                EmptyView()
            },
            formatRow: {
                HStack(spacing: 10) {
                    PlayerFormatBadge(
                        icon: "square.stack.3d.up.fill",
                        title: "Stems",
                        detail: stemsDetail
                    )
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                }
            },
            notices: {
                if let error = player.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                } else if let warning = player.warningMessage {
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }
            },
            secondaryControls: {
                EmptyView()
            },
            barTrailing: {
                Button {
                    withAnimation(.snappy) { player.resetMix() }
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.body.weight(.medium))
                        .foregroundStyle(player.isReady && player.hasEdits ? Color.primary : Color.secondary.opacity(0.5))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!player.isReady || !player.hasEdits)
                .accessibilityLabel("Restaurar a mistura original")
            }
        )
    }

    private var stemsDetail: String {
        // Com algo desligado ou com volume alterado, avisa também com a Capa aberta.
        if player.isReady && player.hasEdits { return "Editada" }
        let count = player.manifest?.grupos.count ?? 0
        return count > 0 ? "\(count) grupos" : ""
    }
}

/// Lista dos grupos num cartão translúcido. Tocar tira/coloca o grupo; segurar deixa só ele
/// (os mesmos gestos das caixas do Palco); o ícone de controles abre a janela com os stems do grupo.
/// Uma superfície só, com divisórias como nas listas do iOS (sem um cartão por linha).
private struct StemsGroupList: View {
    @Environment(StemsPlayer.self) private var player

    var body: some View {
        if player.isLoading {
            ProgressView()
        } else if let groups = player.manifest?.grupos, !groups.isEmpty {
            // Cabe na tela: sem rolagem. Muitos grupos (arquivo sem manifesto): rola.
            ViewThatFits(in: .vertical) {
                rows(groups)
                ScrollView { rows(groups) }
                    .scrollIndicators(.hidden)
            }
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .disabled(!player.isReady)
        } else {
            Text("Nenhum stem carregado")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func rows(_ groups: [StemsManifest.Group]) -> some View {
        VStack(spacing: 0) {
            ForEach(groups) { group in
                StemsGroupRow(group: group)
                    .overlay(alignment: .top) {
                        if group.id != groups.first?.id {
                            Divider().padding(.leading, 50) // alinhada ao nome, depois do ícone
                        }
                    }
            }
        }
    }
}

private struct StemsGroupRow: View {
    @Environment(StemsPlayer.self) private var player
    let group: StemsManifest.Group

    var body: some View {
        let isOn = player.isGroupOn(group)
        let isSolo = player.mix.solo == group.nome
        let summary = player.mix.summary(for: group)
        HStack(spacing: 4) {
            HStack(spacing: 12) {
                Image(systemName: StemsGroupRow.symbol(for: group.nome))
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 24)
                    .opacity(isOn ? 1 : 0.35)
                VStack(alignment: .leading, spacing: 1) {
                    Text(group.nome)
                        .font(.body.weight(isSolo ? .bold : .semibold))
                        .foregroundStyle(isOn ? Color.primary : Color.secondary.opacity(0.7))
                        .lineLimit(1)
                    // Só quando algo dentro do grupo foi mexido.
                    if let summary {
                        Text(summary)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
            }
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                LongPressGesture(minimumDuration: 0.4)
                    .exclusively(before: TapGesture())
                    .onEnded { value in
                        guard player.isReady else { return }
                        switch value {
                        case .first:
                            withAnimation(.snappy) { player.solo(group) }
                        case .second:
                            withAnimation(.snappy) { player.toggleGroup(group) }
                        }
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(group.nome)
            .accessibilityValue([isSolo ? "Só ele" : (isOn ? "Ligado" : "Desligado"), summary]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Toque para tirar ou colocar. Segure para ouvir só ele.")
            .accessibilityAction(named: "Ouvir só ele") {
                guard player.isReady else { return }
                player.solo(group)
            }

            StemsGroupButton(group: group)
        }
        .disabled(!player.isReady)
        .background(isSolo ? Color.white.opacity(0.22) : Color.clear)
    }

    /// Ícone de cada grupo (monocromático, como o Palco: a cor fica com a capa).
    static func symbol(for name: String) -> String {
        switch name {
        case "Voz principal": return "music.mic"
        case "Backing vocals": return "person.2"
        case "Bateria": return "metronome"
        case "Percussão": return "sparkles"
        case "Baixo": return "waveform"
        case "Guitarras": return "guitars"
        case "Teclados e synth": return "pianokeys"
        case "Cordas e sopros": return "music.quarternote.3"
        default: return "music.note"
        }
    }
}

// MARK: - Stems dentro do grupo

/// Botão que abre a janela do grupo. Popover do sistema: sai do próprio botão, já com o vidro e a
/// animação do iOS, e fecha tocando fora.
private struct StemsGroupButton: View {
    @Environment(StemsPlayer.self) private var player
    let group: StemsManifest.Group
    @State private var isShown = false

    var body: some View {
        Button {
            isShown = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 50)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!player.isReady)
        .accessibilityLabel("Stems de \(group.nome)")
        .popover(isPresented: $isShown) {
            StemsGroupPopover(group: group)
                .environment(player)
                .preferredColorScheme(.dark)
                .presentationCompactAdaptation(.popover)
        }
        // Trocou a música: a janela era do arquivo anterior.
        .onChange(of: player.current?.id) { _, _ in isShown = false }
    }
}

private struct StemsGroupPopover: View {
    @Environment(StemsPlayer.self) private var player
    let group: StemsManifest.Group

    var body: some View {
        // Sem rolagem quando cabe, para ela não disputar o dedo com o volume.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(width: StemVolumeRow.width + 24)
    }

    private var content: some View {
        let hasChanges = player.mix.summary(for: group) != nil
        return VStack(spacing: 6) {
            ForEach(group.stems) { stem in
                StemVolumeRow(stem: stem, group: group)
            }
            // Invisível (e não ausente) sem mudanças: a janela não muda de tamanho sob o dedo.
            Button("Restaurar", systemImage: "arrow.counterclockwise") {
                player.resetLevels(of: group)
            }
            .font(.subheadline)
            .buttonStyle(.plain)
            .frame(minHeight: 36)
            .opacity(hasChanges ? 1 : 0)
            .disabled(!hasChanges)
            .accessibilityHidden(!hasChanges)
        }
        .padding(12)
    }
}

/// Um stem: tocar liga ou desliga; deslizar para os lados muda o volume, e a própria linha enche
/// (como o brilho na Central de Controle, que o iOS não oferece pronto para os apps).
private struct StemVolumeRow: View {
    static let width: CGFloat = 250

    @Environment(StemsPlayer.self) private var player
    let stem: StemsManifest.Stem
    let group: StemsManifest.Group

    /// Volta a falso também quando o sistema cancela o gesto (onEnded não avisaria).
    @GestureState private var isDragging = false
    @State private var dragStart: Double?
    /// Volume mostrado durante o arraste: a linha segue o dedo sem esperar o áudio.
    @State private var draft: Double?
    @State private var lastApplied = Date.distantPast

    private var saved: Double {
        player.mix.isStemOn(stem, in: group) ? Double(player.stemGain(stem)) : 0
    }

    var body: some View {
        let value = draft ?? saved
        let isOn = value > 0
        let percent = Int((value * 100).rounded())
        HStack {
            Text(stem.nome)
                .font(.body.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(isOn ? (percent < 100 ? "\(percent)%" : "") : "Desligado")
                .font(.footnote.monospacedDigit())
        }
        .foregroundStyle(isOn ? .primary : .secondary)
        .padding(.horizontal, 14)
        .frame(width: Self.width)
        .frame(minHeight: 46)
        .background(alignment: .leading) {
            Rectangle()
                .fill(.primary.opacity(0.25))
                .frame(width: Self.width * value)
        }
        .background(.primary.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { player.toggleStem(stem, in: group) }
        .gesture(drag)
        .onChange(of: isDragging) { _, dragging in
            guard !dragging else { return }
            if let draft { apply(draft) }
            draft = nil
            dragStart = nil
        }
        // Mudar o volume refaz a mistura de todas as faixas: no máximo 10 vezes por segundo.
        .task(id: draft) {
            guard let draft else { return }
            let wait = 0.1 - Date.now.timeIntervalSince(lastApplied)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            apply(draft)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stem.nome)
        .accessibilityValue(isOn ? "\(percent)%" : "Desligado")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Toque para ligar ou desligar.")
        .accessibilityAction { player.toggleStem(stem, in: group) }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: apply(min(1, saved + 0.1))
            case .decrement: apply(max(0, saved - 0.1))
            @unknown default: break
            }
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { gesture in
                let start = dragStart ?? saved
                dragStart = start
                let raw = start + gesture.translation.width / Self.width
                // De 5 em 5%: suave para o dedo e sem recalcular a cada ponto da tela.
                draft = min(1, max(0, (raw * 20).rounded() / 20))
            }
    }

    private func apply(_ value: Double) {
        lastApplied = .now
        guard abs(value - saved) > 0.001 else { return }
        player.setStemGain(Float(value), for: stem, in: group)
    }
}
