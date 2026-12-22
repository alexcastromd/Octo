import SwiftUI

// MARK: - Player

/// Player dos stems: o MESMO desenho e o mesmo comportamento do "Tocando agora" (grabber, quadrado
/// fixo no meio, fundo escolhido em Ajustes, cores do álbum, animação de abrir). A única diferença:
/// no lugar do Palco (o arquivo é estéreo: não há canais) o painel é "Stems", a lista dos grupos.
struct StemsPlayerView: View {
    @Environment(StemsPlayer.self) private var player
    @AppStorage("stems.panel") private var panelRaw = Panel.stems.rawValue
    @State private var levelsGroup: StemsManifest.Group?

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
                StemsGroupList(levelsGroup: $levelsGroup)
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
        .onChange(of: player.current?.id) { _, _ in
            levelsGroup = nil
        }
        .onChange(of: player.isLoading) { _, isLoading in
            if isLoading { levelsGroup = nil }
        }
    }

    private var stemsDetail: String {
        // Com algo desligado ou com volume alterado, avisa também com a Capa aberta.
        if player.isReady && player.hasEdits { return "Editada" }
        let count = player.manifest?.grupos.count ?? 0
        return count > 0 ? "\(count) grupos" : ""
    }
}

/// Lista dos grupos num cartão translúcido. Tocar tira/coloca o grupo; segurar deixa só ele
/// (os mesmos gestos das caixas do Palco); o ícone de controles abre os níveis do grupo.
/// Uma superfície só, com divisórias como nas listas do iOS (sem um cartão por linha).
private struct StemsGroupList: View {
    @Environment(StemsPlayer.self) private var player
    @Binding var levelsGroup: StemsManifest.Group?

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
                StemsGroupRow(group: group, levelsGroup: $levelsGroup)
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
    @Binding var levelsGroup: StemsManifest.Group?

    private var showsLevels: Binding<Bool> {
        Binding(
            get: { levelsGroup?.id == group.id },
            set: { isShown in
                if isShown {
                    levelsGroup = group
                } else if levelsGroup?.id == group.id {
                    levelsGroup = nil
                }
            }
        )
    }

    var body: some View {
        let isOn = player.isGroupOn(group)
        let isSolo = player.mix.solo == group.nome
        let levels = player.mix.levelSummary(for: group)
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
                    // Só quando algum volume (do grupo ou de um stem) não está em 100%.
                    if let levels {
                        Text(levels)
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
            .accessibilityValue([isSolo ? "Só ele" : (isOn ? "Ligado" : "Desligado"), levels]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Toque para tirar ou colocar. Segure para ouvir só ele.")
            .accessibilityAction(named: "Ouvir só ele") {
                guard player.isReady else { return }
                player.solo(group)
            }

            Button {
                levelsGroup = group
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 50)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!player.isReady)
            .accessibilityLabel("Níveis de \(group.nome)")
            // Popover do sistema: sai do próprio botão, já com o vidro e a animação do iOS, e fecha
            // tocando fora. A lista, a música e o pause continuam à vista.
            .popover(isPresented: showsLevels) {
                StemsLevelsPopover(group: group)
                    .environment(player)
                    .preferredColorScheme(.dark)
                    .presentationCompactAdaptation(.popover)
            }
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

// MARK: - Níveis dentro do grupo

/// Volume do grupo inteiro e de cada stem dele (ex.: Teclados → teclado, órgão, synth…).
/// Só controles nativos (popover + Slider): o arraste é para os lados e não disputa com o
/// gesto de puxar o player para baixo.
private struct StemsLevelsPopover: View {
    @Environment(StemsPlayer.self) private var player
    let group: StemsManifest.Group

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(group.nome)
                        .font(.headline)
                    Spacer()
                    // Só com algo alterado; invisível (e não ausente) para o painel não mudar de tamanho.
                    let hasChanges = player.mix.levelSummary(for: group) != nil
                    Button("Restaurar") {
                        withAnimation(.snappy) { player.resetLevels(of: group) }
                    }
                    .font(.subheadline)
                    .opacity(hasChanges ? 1 : 0)
                    .disabled(!hasChanges)
                    .accessibilityHidden(!hasChanges)
                }
                if group.stems.count > 1 {
                    StemLevelRow(
                        title: "Grupo inteiro",
                        symbol: "slider.horizontal.3",
                        detail: nil,
                        value: Double(player.groupGain(group)),
                        set: { player.setGroupGain(Float($0), for: group, persist: false) },
                        onCommit: { player.commitMix() }
                    )
                    Divider()
                }
                ForEach(group.stems) { stem in
                    StemLevelRow(
                        title: stem.nome,
                        symbol: StemLevelRow.symbol(forStem: stem.nome, group: group.nome),
                        detail: stem.db.map { String(format: "%.0f dB", $0).replacingOccurrences(of: "-", with: "−") },
                        value: Double(player.stemGain(stem)),
                        set: { player.setStemGain(Float($0), for: stem, persist: false) },
                        onCommit: { player.commitMix() }
                    )
                }
            }
            .padding(20)
        }
        // Tem a altura do conteúdo; só rola quando o grupo tem stems demais.
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 310)
        .frame(maxHeight: 460)
        .onDisappear { player.commitMix() }
    }
}

/// Linha de volume de um stem: ícone, nome e porcentagem em cima; slider nativo com
/// alto-falantes nas pontas embaixo, como o volume nos Ajustes > Sons.
private struct StemLevelRow: View {
    let title: String
    let symbol: String
    let detail: String?
    let value: Double
    let set: (Double) -> Void
    let onCommit: () -> Void
    @State private var isEditing = false

    private var percent: Int { Int((value * 100).rounded()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: symbol)
                Spacer()
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Text("\(percent)%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .frame(minWidth: 44, alignment: .trailing)
            }
            Slider(
                value: Binding(get: { value }, set: { newValue in
                    set(newValue)
                    // Ajustes discretos (ex.: VoiceOver) não passam por onEditingChanged: salva na hora.
                    if !isEditing {
                        onCommit()
                    }
                }),
                in: 0...1,
                label: {
                    Text(title)
                },
                minimumValueLabel: {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                },
                maximumValueLabel: {
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                },
                onEditingChanged: { editing in
                    isEditing = editing
                    if !editing {
                        onCommit()
                    }
                }
            )
            .accessibilityValue(detail.map { "\(percent)%, média \($0)" } ?? "\(percent)%")
        }
        .padding(.vertical, 4)
    }

    /// Ícone do instrumento pelo nome do stem (nomes do `tools/octo-stems.py`).
    /// O SF Symbols não tem desenho para todo instrumento: sem um próprio, usa o do grupo.
    static func symbol(forStem name: String, group: String) -> String {
        let n = name.lowercased()
        func has(_ words: String...) -> Bool { words.contains { n.contains($0) } }
        if has("voz", "vozes") { return "music.mic" }
        if has("backing", "coro") { return "person.2" }
        if has("piano", "teclado", "órgão", "cravo", "acordeão") { return "pianokeys" }
        if has("synth", "pad") { return "waveform.path" }
        if has("guitarra", "violão") { return "guitars" }
        if has("baixo") { return "waveform" }
        if has("sinos", "glockenspiel") { return "bell" }
        if has("trompete", "trombone", "trompa", "metais", "sax", "flauta", "madeiras", "clarinete", "oboé") { return "wind" }
        if has("violino", "viola", "violoncelo", "cordas", "harpa") { return "music.quarternote.3" }
        return StemsGroupRow.symbol(for: group)
    }
}
