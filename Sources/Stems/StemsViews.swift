import SwiftUI

// MARK: - Player

/// Player dos stems com a mesma cara do "Tocando agora": capa desfocada no fundo, título,
/// progresso, controles grandes e a barra de vidro embaixo, aqui com "Capa | Stems"
/// (o arquivo é estéreo: não há Palco). O painel Stems é a lista dos grupos.
struct StemsPlayerView: View {
    @Environment(StemsPlayer.self) private var player
    @Environment(OfflineManager.self) private var offline
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage("stems.panel") private var panelRaw = Panel.stems.rawValue
    @State private var tint: Color?
    @State private var levelsGroup: StemsManifest.Group?

    enum Panel: String, CaseIterable, Identifiable {
        case capa, stems
        var id: String { rawValue }
        var title: String { self == .capa ? "Capa" : "Stems" }
    }

    private var panel: Panel { Panel(rawValue: panelRaw) ?? .stems }

    private var artwork: UIImage? {
        player.current.flatMap { offline.artworkImage(for: $0.item.artworkFilename) }
    }

    private var accent: Color {
        ArtworkTint.readable(tint, dark: colorScheme == .dark) ?? Color.accentColor
    }

    private var subtitle: String {
        guard let track = player.current else { return "" }
        if track.artist.isEmpty { return track.album }
        return track.album.isEmpty ? track.artist : "\(track.artist) — \(track.album)"
    }

    var body: some View {
        VStack(spacing: 0) {
            // O painel do meio ocupa o que sobra: a lista dos grupos usa a altura toda.
            ZStack {
                if panel == .capa {
                    ArtworkView(image: artwork, cornerRadius: 14)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 400, maxHeight: 400)
                        .scaleEffect(player.isPlaying ? 1.0 : 0.9)
                        .shadow(
                            color: tint.map { $0.opacity(player.isPlaying ? 0.55 : 0.25) } ?? Color.black.opacity(0.3),
                            radius: player.isPlaying ? 32 : 12,
                            y: player.isPlaying ? 16 : 6
                        )
                        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: player.isPlaying)
                        .transition(.opacity)
                } else {
                    StemsGroupList(accent: accent) { levelsGroup = $0 }
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.2), value: panelRaw)

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.current?.title ?? "Nenhuma faixa")
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(subtitle)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 16)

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

            PlayerProgressSection(
                clock: player.clock,
                duration: player.duration,
                accent: accent,
                isDisabled: !player.isReady
            ) { player.seek(to: $0) }
            .padding(.top, 16)

            // Transporte igual ao do player principal: símbolos grandes, sem círculos.
            PlayerTransportControls(
                isPlaying: player.isPlaying,
                isLoading: player.isLoading,
                isPlayPauseDisabled: player.isLoading || !player.isReady,
                loadingAccessibilityLabel: "Carregando",
                onPrevious: { player.previous() },
                onPlayPause: { player.togglePlayPause() },
                onNext: { player.next() }
            )
            .padding(.top, 6)

            // Barra de baixo igual à do player principal: saída, Capa | Stems e restaurar a mistura.
            StudioPanelBar(
                titles: Panel.allCases.map(\.title),
                selected: Panel.allCases.firstIndex(of: panel) ?? 1,
                tint: tint,
                onSelect: { index in
                    panelRaw = Panel.allCases[index].rawValue
                }
            ) {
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
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ArtworkBlurBackground(artwork: artwork, fallbackTint: tint, darker: true)
        }
        .task(id: player.current?.id) {
            tint = offline.artworkTint(for: player.current?.item.artworkFilename).map { ArtworkTint.stableSRGB(Color($0)) }
        }
        .onChange(of: player.current?.id) { _, _ in
            levelsGroup = nil
        }
        .onChange(of: player.isLoading) { _, isLoading in
            if isLoading { levelsGroup = nil }
        }
        .navigationBarBackButtonHidden(true)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                // Seta para baixo, como no app Música: a tela fecha descendo (ou puxando).
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                }
                .accessibilityLabel("Fechar")
            }
        }
        .sheet(item: $levelsGroup) { group in
            StemsLevelsSheet(group: group, accent: accent)
                .environment(player)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

/// Lista dos grupos num cartão translúcido. Tocar tira/coloca o grupo; segurar deixa só ele
/// (os mesmos gestos das caixas do Palco); o ícone de controles abre os níveis do grupo.
private struct StemsGroupList: View {
    @Environment(StemsPlayer.self) private var player
    let accent: Color
    let onLevels: (StemsManifest.Group) -> Void
    @State private var contentHeight: CGFloat?

    var body: some View {
        if player.isLoading {
            ProgressView()
        } else if let groups = player.manifest?.grupos, !groups.isEmpty {
            // Uma única instância das linhas: quando cabem na tela, o cartão abraça o conteúdo
            // sem quicar; com muitos grupos (arquivo sem manifesto), rola dentro da área livre.
            ScrollView {
                rows(groups)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { newHeight in
                        contentHeight = newHeight > 0 ? newHeight : nil
                    }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: contentHeight)
            .padding(6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .disabled(!player.isReady)
        } else {
            Text("Nenhum stem carregado")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func rows(_ groups: [StemsManifest.Group]) -> some View {
        VStack(spacing: 2) {
            ForEach(groups) { group in
                StemsGroupRow(group: group, accent: accent) { onLevels(group) }
            }
        }
    }
}

private struct StemsGroupRow: View {
    @Environment(StemsPlayer.self) private var player
    let group: StemsManifest.Group
    let accent: Color
    let onLevels: () -> Void

    var body: some View {
        let isOn = player.isGroupOn(group)
        let isSolo = player.mix.solo == group.nome
        let gain = player.groupGain(group)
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
                    // Só quando o nível do grupo não está em 100%: mostra quanto está.
                    if gain < 0.995 {
                        Text("\(Int((gain * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "waveform")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .symbolEffect(.variableColor.iterative, isActive: isOn && player.isPlaying)
                    .opacity(isOn && player.isPlaying ? 1 : 0)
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
            .accessibilityValue(isSolo ? "Só ele" : (isOn ? "Tocando" : "Desligado"))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Toque para tirar ou colocar. Segure para ouvir só ele.")
            .accessibilityAction(named: "Ouvir só ele") {
                guard player.isReady else { return }
                player.solo(group)
            }

            Button(action: onLevels) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 50)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!player.isReady)
            .accessibilityLabel("Níveis de \(group.nome)")
        }
        .disabled(!player.isReady)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(isSolo ? accent.opacity(0.35) : (isOn ? Color.primary.opacity(0.06) : Color.clear))
        )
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
/// Uma linha por stem com controles nativos (List + Slider), como nos Ajustes do iOS:
/// pílulas e blocos personalizados destoavam do resto do sistema.
private struct StemsLevelsSheet: View {
    private struct StemRowMeta: Identifiable {
        let stem: StemsManifest.Stem
        let symbol: String
        let detail: String?
        var id: String { stem.id }
    }

    @Environment(StemsPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss
    let group: StemsManifest.Group
    let accent: Color
    private let stemRows: [StemRowMeta]
    private let hasDBMetadata: Bool

    init(group: StemsManifest.Group, accent: Color) {
        self.group = group
        self.accent = accent
        self.stemRows = group.stems.map { stem in
            StemRowMeta(
                stem: stem,
                symbol: StemLevelRow.symbol(forStem: stem.nome, group: group.nome),
                detail: stem.db.map { String(format: "%.0f dB", $0).replacingOccurrences(of: "-", with: "−") }
            )
        }
        self.hasDBMetadata = group.stems.contains(where: { $0.db != nil })
    }

    var body: some View {
        NavigationStack {
            List {
                if group.stems.count > 1 {
                    Section {
                        StemLevelRow(
                            title: "Grupo inteiro",
                            symbol: "slider.horizontal.3",
                            detail: nil,
                            value: Double(player.groupGain(group)),
                            onLiveChange: { player.previewGroupGain(Float($0), for: group) },
                            onCommit: { player.setGroupGain(Float($0), for: group) }
                        )
                    } footer: {
                        Text("Muda todos os stems do grupo juntos.")
                    }
                }
                Section {
                    ForEach(stemRows) { row in
                        StemLevelRow(
                            title: row.stem.nome,
                            symbol: row.symbol,
                            detail: row.detail,
                            value: Double(player.stemGain(row.stem)),
                            onLiveChange: { player.previewStemGain(Float($0), for: row.stem) },
                            onCommit: { player.setStemGain(Float($0), for: row.stem) }
                        )
                    }
                } header: {
                    if group.stems.count > 1 { Text("Stems") }
                } footer: {
                    if hasDBMetadata {
                        Text("O dB é o volume médio do stem na música, para saber o que pesa mais.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(group.nome)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Fora de .cancellationAction para que Esc no teclado feche a folha sem zerar os níveis.
                ToolbarItem(placement: .topBarLeading) {
                    Button("Restaurar níveis", systemImage: "arrow.counterclockwise") {
                        withAnimation(.snappy) { player.resetLevels(of: group) }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
            .tint(accent)
            .onDisappear { player.commitMix() }
        }
    }
}

/// Linha de volume de um stem: ícone, nome e porcentagem em cima; slider nativo com
/// alto-falantes nas pontas embaixo, como o volume nos Ajustes > Sons.
private struct StemLevelRow: View {
    let title: String
    let symbol: String
    let detail: String?
    let value: Double
    let onLiveChange: (Double) -> Void
    let onCommit: (Double) -> Void
    @State private var isEditing = false
    /// Valor local durante o arrasto para evitar redesenhar a folha inteira a cada frame.
    @State private var dragValue: Double?
    @State private var throttle = ChannelGainThrottle()

    private var shownValue: Double { dragValue ?? value }
    private var percent: Int { Int((shownValue * 100).rounded()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: symbol)
                Spacer()
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.tertiary)
                }
                Text("\(percent)%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .frame(minWidth: 44, alignment: .trailing)
            }
            Slider(
                value: Binding(get: { shownValue }, set: { newValue in
                    if isEditing {
                        dragValue = newValue
                        let now = ProcessInfo.processInfo.systemUptime
                        if throttle.shouldSend(value: newValue, now: now, baseline: value) {
                            onLiveChange(newValue)
                        }
                    } else {
                        // Ajustes discretos (ex.: VoiceOver) não passam por onEditingChanged: salva na hora.
                        dragValue = nil
                        throttle.reset()
                        onCommit(newValue)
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
                    if editing {
                        throttle.reset()
                    } else {
                        if let finalValue = dragValue {
                            dragValue = nil
                            onCommit(finalValue)
                        }
                        throttle.reset()
                    }
                }
            )
            .accessibilityValue(detail.map { "\(percent)%, média \($0)" } ?? "\(percent)%")
        }
        .padding(.vertical, 4)
        .onChange(of: value) { _, _ in
            if !isEditing {
                dragValue = nil
                throttle.reset()
            }
        }
        .onDisappear {
            if let finalValue = dragValue {
                dragValue = nil
                isEditing = false
                throttle.reset()
                onCommit(finalValue)
            }
        }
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
