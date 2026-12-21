import SwiftUI

// MARK: - Player

/// Player dos stems: o MESMO desenho e o mesmo comportamento do "Tocando agora" (grabber, quadrado
/// fixo no meio, fundo escolhido em Ajustes, cores do álbum, animação de abrir). A única diferença:
/// no lugar do Palco (o arquivo é estéreo: não há canais) o painel é "Stems", a lista dos grupos.
struct StemsPlayerView: View {
    @Environment(StemsPlayer.self) private var player
    @Environment(OfflineManager.self) private var offline
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("stems.panel") private var panelRaw = Panel.stems.rawValue
    /// Mesmos ajustes do "Tocando agora" (Ajustes → Tocando agora / Aparência).
    @AppStorage("nowPlaying.albumColors") private var albumColors = true
    @AppStorage(AppAccent.storageKey) private var appAccentRaw = AppAccent.system.rawValue
    @AppStorage(PlayerBackgroundStyle.storageKey) private var backgroundRaw = PlayerBackgroundStyle.blur.rawValue
    /// Só para capas ainda sem cor em memória; as que já têm aparecem no primeiro quadro.
    @State private var loadedTint: UIColor?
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

    /// Cor da capa. Lê primeiro a que já está em memória: antes ela só chegava depois de abrir
    /// (`.task`), então o fundo e os controles piscavam de cor no meio do zoom.
    private var tintUI: UIColor? {
        offline.cachedArtworkTint(for: player.current?.item.artworkFilename) ?? loadedTint
    }

    private var tint: Color? {
        tintUI.map { ArtworkTint.stableSRGB(Color($0)) }
    }

    private var albumTint: Color? {
        albumColors ? tint : nil
    }

    private var accent: Color {
        if let albumTint {
            return ArtworkTint.readable(albumTint, dark: colorScheme == .dark) ?? albumTint
        }
        if let appResolved = AppAccent.resolve(raw: appAccentRaw) {
            return appResolved
        }
        return ArtworkTint.stableSRGB(Color("AccentColor"))
    }

    private var controlTint: Color {
        albumTint ?? accent
    }

    private var subtitle: String {
        guard let track = player.current else { return "" }
        if track.artist.isEmpty { return track.album }
        return track.album.isEmpty ? track.artist : "\(track.artist) — \(track.album)"
    }

    /// Igual ao do "Tocando agora": o que sai some rápido e o que entra aparece depois.
    private static let paneTransition: AnyTransition = .asymmetric(
        insertion: .scale(scale: 0.92).combined(with: .opacity)
            .animation(.spring(response: 0.4, dampingFraction: 0.85).delay(0.1)),
        removal: .opacity.animation(.easeOut(duration: 0.1))
    )

    var body: some View {
        VStack(spacing: 0) {
            PlayerGrabber()

            Spacer(minLength: 8)

            // Capa ou Stems, sempre no MESMO quadrado (medido sozinho, painel por cima),
            // como no "Tocando agora": o título e os controles não pulam na troca.
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 400, maxHeight: 400)
                .overlay {
                    ZStack {
                        if panel == .stems {
                            StemsGroupList(accent: accent) { levelsGroup = $0 }
                                .transition(Self.paneTransition)
                        } else {
                            ArtworkView(image: artwork, cornerRadius: 14)
                                .aspectRatio(1, contentMode: .fit)
                                .scaleEffect(player.isPlaying ? 1.0 : 0.9)
                                .shadow(
                                    color: (albumTint.map { $0.opacity(player.isPlaying ? 0.55 : 0.25) } ?? Color.black.opacity(player.isPlaying ? 0.32 : 0.14)),
                                    radius: player.isPlaying ? 32 : 12,
                                    y: player.isPlaying ? 16 : 6
                                )
                                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: player.isPlaying)
                                .transition(Self.paneTransition)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: panelRaw)

            // Título e artista
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.current?.title ?? "Nenhuma faixa")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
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
            .padding(.top, 24)

            // Selo do formato, no lugar do "Dolby Atmos | Espacial | Estéreo".
            HStack(spacing: 10) {
                PlayerFormatBadge(
                    icon: "square.stack.3d.up.fill",
                    title: "Stems",
                    detail: stemsDetail,
                    accent: accent
                )
                .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .padding(.top, 12)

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
            .padding(.top, 20)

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
            .padding(.top, 14)

            Spacer(minLength: 16)

            // Barra de baixo igual à do player principal: saída, Capa | Stems e restaurar a mistura.
            StudioPanelBar(
                titles: Panel.allCases.map(\.title),
                selected: Panel.allCases.firstIndex(of: panel) ?? 1,
                tint: controlTint,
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
            .padding(.bottom, 10)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Estilo escolhido em Ajustes → Tocando agora → Fundo (o mesmo do player principal).
            switch PlayerBackgroundStyle(rawValue: backgroundRaw) ?? .blur {
            case .blur:
                ArtworkBlurBackground(artwork: artwork, fallbackTint: tint)
            case .color:
                ArtworkSolidBackground(tint: ArtworkTint.panelColor(tintUI))
            case .plain:
                Color(.systemBackground).ignoresSafeArea()
            }
        }
        .tint(accent)
        .task(id: player.current?.id) {
            guard offline.cachedArtworkTint(for: player.current?.item.artworkFilename) == nil else {
                loadedTint = nil
                return
            }
            loadedTint = await offline.loadArtworkTint(for: player.current?.item.artworkFilename)
        }
        .onChange(of: player.current?.id) { _, _ in
            levelsGroup = nil
        }
        .onChange(of: player.isLoading) { _, isLoading in
            if isLoading { levelsGroup = nil }
        }
        // Sem barra do sistema: ver `PlayerGrabber`.
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $levelsGroup) { group in
            StemsLevelsSheet(group: group, accent: accent)
                .environment(player)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var stemsDetail: String {
        let count = player.manifest?.grupos.count ?? 0
        return count > 0 ? "\(count) grupos" : ""
    }
}

/// Lista dos grupos num cartão translúcido. Tocar tira/coloca o grupo; segurar deixa só ele
/// (os mesmos gestos das caixas do Palco); o ícone de controles abre os níveis do grupo.
private struct StemsGroupList: View {
    @Environment(StemsPlayer.self) private var player
    let accent: Color
    let onLevels: (StemsManifest.Group) -> Void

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
    @Environment(StemsPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss
    let group: StemsManifest.Group
    let accent: Color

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
                            set: { player.setGroupGain(Float($0), for: group, persist: false) },
                            onCommit: { player.commitMix() }
                        )
                    } footer: {
                        Text("Muda todos os stems do grupo juntos.")
                    }
                }
                Section {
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
                } header: {
                    if group.stems.count > 1 { Text("Stems") }
                } footer: {
                    if group.stems.contains(where: { $0.db != nil }) {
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
                    Text(detail).font(.caption).foregroundStyle(.tertiary)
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
