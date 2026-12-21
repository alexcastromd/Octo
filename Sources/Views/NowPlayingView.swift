import AVKit
import SwiftUI
import TipKit

struct NowPlayingView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismissNowPlaying

    @State private var showSignalInspector = false
    /// Painel do meio, trocado pela barra de baixo. Lembrado entre faixas e ao reabrir.
    /// O antigo painel "Sinal" saiu: a pílula abaixo do título abre os mesmos detalhes
    /// (quem tinha ele salvo volta para a Capa, porque "sinal" não é mais um valor válido).
    enum Panel: String, CaseIterable, Identifiable {
        case capa, palco
        var id: String { rawValue }
        var title: String {
            switch self {
            case .capa: return "Capa"
            case .palco: return "Palco"
            }
        }
    }
    @AppStorage("nowPlaying.panel") private var panelRaw = Panel.capa.rawValue
    private var panel: Panel { Panel(rawValue: panelRaw) ?? .capa }
    private var showStage: Bool { panel == .palco }
    @State private var showQueue = false
    @State private var showMixer = false
    @State private var isMetering = false
    /// Ajustes → Tocando agora / Aparência.
    @AppStorage("nowPlaying.albumColors") private var albumColors = true
    @AppStorage(AppAccent.storageKey) private var appAccentRaw = AppAccent.system.rawValue
    @AppStorage(PlayerBackgroundStyle.storageKey) private var backgroundRaw = PlayerBackgroundStyle.blur.rawValue

    /// Cor da capa centralizada no player (calculada uma vez por capa, em sRGB explícita).
    private var tint: Color? {
        player.currentArtworkTint.map { ArtworkTint.stableSRGB(Color($0)) }
    }

    /// Cor da capa em sRGB explícita (quando "Cores do álbum" está ligado).
    private var albumTint: Color? {
        albumColors ? tint : nil
    }

    /// Cor estável para cápsulas, ícones ativos, barra de progresso e barra de navegação.
    private var accent: Color {
        if let albumTint {
            return ArtworkTint.readable(albumTint, dark: colorScheme == .dark) ?? albumTint
        }
        if let appResolved = AppAccent.resolve(raw: appAccentRaw) {
            return appResolved
        }
        return ArtworkTint.stableSRGB(Color("AccentColor"))
    }

    /// Cor para o fundo das cápsulas selecionadas ("Palco", "Espacial | Estéreo").
    private var controlTint: Color {
        albumTint ?? accent
    }

    /// Canais da última faixa lida: na troca de faixa a lista fica vazia por um instante,
    /// e sem isto o Palco piscava para a capa a cada música.
    @State private var lastStageLabels: [String] = []

    private var stageLabels: [String] {
        if player.channelLabels.isEmpty && !player.streamInfo.isInspected { return lastStageLabels }
        return player.channelLabels
    }

    /// Mudos da faixa anterior enquanto a nova carrega (o mixer guardado é reaplicado logo
    /// em seguida): sem isto as caixas desmutavam e mutavam de novo a cada troca.
    @State private var lastStageMuted: Set<Int> = []

    /// Trocando de faixa com o mixer mantido: mostra o estado anterior até os canais chegarem.
    private var isCarryingMix: Bool {
        player.channelLabels.isEmpty && !player.streamInfo.isInspected && player.keepMixerBetweenTracks
    }

    private var stageMuted: Set<Int> {
        if isCarryingMix { return lastStageMuted }
        return player.mutedChannels
    }

    private var stageHasEdits: Bool {
        if isCarryingMix { return !lastStageMuted.isEmpty || stageHadGains }
        return !player.mutedChannels.isEmpty || !player.channelGains.isEmpty
    }
    @State private var stageHadGains = false

    /// Troca de painel sem sobrepor: o que sai some rápido e o que entra aparece depois
    /// (antes um painel ficava por cima do outro durante a troca).
    private static let paneTransition: AnyTransition = .asymmetric(
        insertion: .scale(scale: 0.92).combined(with: .opacity)
            .animation(.spring(response: 0.4, dampingFraction: 0.85).delay(0.1)),
        removal: .opacity.animation(.easeOut(duration: 0.1))
    )

    private var canShowStage: Bool {
        stageLabels.count >= 2
    }

    var body: some View {
        VStack(spacing: 0) {
            // Grabber: indica que a tela fecha puxando para baixo (o zoom do sistema já faz isso).
            // Tocar nele também fecha, para quem usa VoiceOver ou prefere o toque.
            Button { dismissNowPlaying() } label: {
                Capsule()
                    .fill(Color.secondary.opacity(0.55))
                    .frame(width: 38, height: 5)
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fechar")

            Spacer(minLength: 8)

            // Capa ou Palco, sempre no MESMO quadrado: o quadrado é medido sozinho
            // (Color.clear) e o painel é desenhado por cima. Antes cada painel tinha a própria
            // altura e o título e os controles pulavam na troca.
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 400, maxHeight: 400)
                .overlay {
            ZStack {
                if showStage && canShowStage {
                    LiveChannelStage(
                        meter: player.meter,
                        labels: stageLabels,
                        muted: stageMuted,
                        isPlaying: player.isPlaying,
                        // Durante a troca os índices ainda são da faixa anterior.
                        onTap: { if !player.channelLabels.isEmpty { player.toggleMute(channel: $0); StageTip.done() } },
                        onLongPress: { if !player.channelLabels.isEmpty { player.solo(channel: $0); StageTip.done() } }
                    )
                    .padding(6)
                    .transition(Self.paneTransition)
                } else {
                    ArtworkView(image: player.currentArtwork, cornerRadius: 14)
                        .aspectRatio(1, contentMode: .fit)
                        .scaleEffect(player.isPlaying ? 1.0 : 0.9)
                        // Sombra com a cor da capa (um "brilho" do álbum), não só preta.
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

            if showStage && canShowStage {
                // Linhas sempre do mesmo tamanho: antes elas sumiam e voltavam na troca de faixa
                // (canais ainda não lidos), o Palco mudava de tamanho e parecia "remontar".
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        ChannelPresetButton(
                            labels: stageLabels,
                            activeID: player.activePreset?.id,
                            hasEdits: stageHasEdits,
                            onApply: { player.applyPreset($0) },
                            onClear: { player.resetMixer() }
                        )
                        .disabled(player.channelLabels.isEmpty)

                        Button { showMixer = true } label: {
                            Label("Mixer", systemImage: "slider.vertical.3")
                                .stageCapsule()
                                .fixedSize()
                        }
                        .buttonStyle(.plain)
                        // Popover, não parte do layout: uma dica entrando empurrava o player inteiro.
                        .popoverTip(StageTip(), arrowEdge: .bottom)

                        // Atalho visível (padrão "Reverter" da Apple); também está no menu.
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                player.resetMixer()
                            }
                        } label: {
                            Label("Restaurar", systemImage: "arrow.counterclockwise")
                                .stageCapsule()
                                .fixedSize()
                        }
                        .buttonStyle(.plain)
                        .opacity(stageHasEdits ? 1 : 0)
                        .disabled(!stageHasEdits)
                        .accessibilityHidden(!stageHasEdits)
                    }
                    .foregroundStyle(.primary)

                    Label("Mantido nas próximas faixas", systemImage: "pin.fill")
                        .foregroundStyle(accent)
                        .opacity(stageHasEdits && player.keepMixerBetweenTracks ? 1 : 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
                .animation(.easeInOut(duration: 0.2), value: stageHasEdits)
            }

            // Espaços fixos entre os blocos (antes um espaço elástico aqui abria um buraco
            // entre a capa e o título); a sobra da tela vai para cima e para baixo, por igual.
            // Título e artista
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.currentTrack?.displayTitle ?? "Nenhuma faixa")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Text(subtitleText)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 24)

            // Selo do modo de escuta (toque = "Sinal de áudio") + seletor Espacial | Estéreo.
            // Antes: uma pílula técnica ("7.1 (8 ch) → Áudio Espacial") e um botão cujo nome
            // não deixava claro se era o estado atual ou a ação.
            HStack(spacing: 10) {
                Button {
                    player.refreshRouteInfo()
                    showSignalInspector = true
                } label: {
                    ListeningModeBadge(mode: ListeningMode(info: player.streamInfo), accent: accent)
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
                .accessibilityHint("Mostra o sinal de áudio")

                Spacer(minLength: 0)

                if SpatialModePicker.isAvailable(info: player.streamInfo, player: player) {
                    SpatialModePicker(tint: controlTint)
                        .fixedSize()
                }
            }
            .animation(.snappy, value: player.streamInfo.verdictLevel)
            .animation(.snappy, value: player.streamInfo.appSpatialOff)
            .padding(.top, 12)

            if sleepActive {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label(sleepLabel(now: context.date), systemImage: "moon.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 6)
            }

            if let error = player.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            }

            // Barra de progresso (só ela observa o relógio; o resto da tela não redesenha 2x/s)
            PlayerProgressSection(
                clock: player.clock,
                duration: player.duration,
                accent: accent
            ) { player.seek(to: $0) }
            .padding(.top, 20)

            // Transporte como no app Música: símbolos grandes, sem círculos (v3)
            PlayerTransportControls(
                isPlaying: player.isPlaying,
                isLoading: player.isLoading,
                enableSkipWiggle: true,
                onPrevious: { Task { await player.previousTrack() } },
                onPlayPause: { player.togglePlayPause() },
                onNext: { Task { await player.nextTrack() } }
            )
            .padding(.top, 14)

            // Aleatório, repetir e timer embaixo, no lugar do topo: a linha tem altura fixa e
            // não depende da barra do sistema.
            secondaryControls
                .padding(.top, 10)

            Spacer(minLength: 16)

            // Barra de baixo: troca o painel do meio (Capa | Palco), com saída e fila nas pontas.
            StudioPanelBar(
                titles: Panel.allCases.map(\.title),
                selected: Panel.allCases.firstIndex(of: panel) ?? 0,
                tint: controlTint,
                onSelect: { index in
                    panelRaw = Panel.allCases[index].rawValue
                }
            ) {
                Button {
                    showQueue = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fila de reprodução")
            }
            .padding(.bottom, 10)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            let shown = tint
            // Estilo escolhido em Ajustes → Tocando agora → Fundo.
            switch PlayerBackgroundStyle(rawValue: backgroundRaw) ?? .blur {
            case .blur:
                // Capa desfocada; a cor serve de brilho e de fundo quando a faixa não tem capa.
                ArtworkBlurBackground(artwork: player.currentArtwork, fallbackTint: shown)
            case .color:
                ArtworkSolidBackground(tint: player.currentArtworkTint.flatMap { ArtworkTint.panelColor($0) })
            case .plain:
                Color(.systemBackground).ignoresSafeArea()
            }
        }
        .tint(accent)
        // Sem barra de navegação do sistema (como o app Música): a altura dela só ficava final no fim
        // do zoom e o conteúdo "assentava" depois. O topo agora é o grabber, de altura fixa.
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        // Não fecha o Palco ao trocar de faixa: nesse instante os canais da faixa nova ainda
        // não foram lidos (lista vazia) e o Palco sempre voltava para a capa. Enquanto não há
        // canais (ou numa faixa mono) a capa aparece sozinha, e o Palco volta quando eles chegam.
        .onChange(of: player.channelLabels) { _, labels in
            if !labels.isEmpty { lastStageLabels = labels }
        }
        .onChange(of: player.mutedChannels) { _, muted in
            if !player.channelLabels.isEmpty { lastStageMuted = muted }
        }
        .onChange(of: player.channelGains.isEmpty) { _, isEmpty in
            if !player.channelLabels.isEmpty { stageHadGains = !isEmpty }
        }
        .onChange(of: showStage && canShowStage) { _, shouldMeter in
            syncMetering(shouldMeter)
        }
        .onAppear {
            // Ao voltar de uma tela empurrada (Mixer, Fila...), retoma o medidor se o Palco está aberto.
            if !player.channelLabels.isEmpty {
                lastStageLabels = player.channelLabels
                lastStageMuted = player.mutedChannels
                stageHadGains = !player.channelGains.isEmpty
            }
            syncMetering(showStage && canShowStage)
        }
        .onDisappear {
            syncMetering(false)
        }
        .navigationDestination(isPresented: $showSignalInspector) {
            AudioSignalInspectorSheet()
        }
        .navigationDestination(isPresented: $showQueue) {
            QueueView()
        }
        .mixerSheet(isPresented: $showMixer, player: player)
    }

    /// Algum canal mudo, em solo ou com volume diferente de 100%.


    private var sleepActive: Bool {
        player.sleepTimerEnd != nil || player.sleepAtEndOfTrack
    }

    private func sleepLabel(now: Date) -> String {
        if player.sleepAtEndOfTrack { return "Para no fim desta faixa" }
        guard let end = player.sleepTimerEnd else { return "" }
        let remaining = max(Int(end.timeIntervalSince(now)), 0)
        return String(format: "Para em %d:%02d", remaining / 60, remaining % 60)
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

    private var subtitleText: String {
        guard let track = player.currentTrack else { return "" }
        let base = track.metaArtist != nil ? track.displayArtist : track.displayAlbum
        // Outra faixa com as mesmas tags na biblioteca: mostra o que diferencia esta.
        if let twin = player.currentTwinLabel {
            return "\(base) · \(twin)"
        }
        return base
    }

    /// Aleatório, repetir e timer para dormir, igualmente espaçados.
    private var secondaryControls: some View {
        HStack {
            Button {
                player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .foregroundStyle(player.isShuffled ? accent : .primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Aleatório")

            Spacer()

            Button {
                player.cycleRepeatMode()
            } label: {
                Image(systemName: repeatIcon)
                    .foregroundStyle(player.repeatMode == .off ? .primary : accent)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Repetir")

            Spacer()

            Menu {
                if sleepActive {
                    Button(role: .destructive) {
                        player.cancelSleepTimer()
                    } label: {
                        Label("Desligar timer", systemImage: "moon.zzz")
                    }
                }
                Button {
                    player.setSleepAtEndOfTrack()
                } label: {
                    Label("No fim desta faixa", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
                ForEach([5, 15, 30, 45, 60, 90], id: \.self) { minutes in
                    Button("\(minutes) minutos") {
                        player.setSleepTimer(minutes: minutes)
                    }
                }
            } label: {
                Image(systemName: sleepActive ? "moon.fill" : "moon")
                    .foregroundStyle(sleepActive ? accent : .primary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Timer para dormir")
        }
        .font(.body.weight(.medium))
        .padding(.horizontal, 28)
    }

    private var repeatIcon: String {
        switch player.repeatMode {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

}

/// Selo do modo de escuta abaixo do título: preenchido na cor do álbum quando o som é
/// imersivo (Áudio Espacial, Atmos, multicanal), só contornado quando é estéreo.
/// Selo do modo de escuta ("Áudio Espacial 7.1"): vidro discreto, como os rótulos do iOS.
/// O ícone leva a cor do modo (a da capa no espacial); o resto fica no texto do sistema.
private struct ListeningModeBadge: View {
    let mode: ListeningMode
    let accent: Color

    var body: some View {
        let iconColor: Color = mode.color == .accentColor ? accent : (mode.isImmersive ? mode.color : .secondary)
        GlassBadgeLabel(icon: mode.icon, title: mode.title, detail: mode.detail, iconColor: iconColor, showsChevron: true, interactive: true)
            .contentShape(Capsule())
            .accessibilityElement(children: .combine)
    }
}

struct SleekScrubBar: View {
    let value: Double
    let duration: Double
    let accent: Color
    @Binding var isScrubbing: Bool
    let onDrag: (Double) -> Void
    let onCommit: (Double) -> Void
    /// Volta sozinho a false quando o arraste acaba OU é cancelado (ex.: o sistema tomou o
    /// toque). No cancelamento o onEnded não roda e `isScrubbing` ficava preso em true:
    /// o tempo parava de andar na tela.
    @GestureState private var dragging = false

    nonisolated static func clampedDuration(_ duration: Double) -> Double {
        duration.isFinite && duration > 0 ? duration : 0
    }

    nonisolated static func clampedValue(_ value: Double, duration: Double) -> Double {
        let upper = clampedDuration(duration)
        guard value.isFinite else { return 0 }
        return min(max(value, 0), upper)
    }

    nonisolated static func adjustedValue(current: Double, duration: Double, direction: AccessibilityAdjustmentDirection) -> Double {
        let upper = clampedDuration(duration)
        guard upper > 0 else { return 0 }
        let base = clampedValue(current, duration: upper)
        let step = min(max(upper * 0.05, 1), 10)
        switch direction {
        case .increment:
            return min(max(base + step, 0), upper)
        case .decrement:
            return min(max(base - step, 0), upper)
        @unknown default:
            return base
        }
    }

    nonisolated static func formatAccessibilityTime(_ seconds: Double) -> String {
        DurationFormatter.clock(seconds)
    }

    var body: some View {
        let safeDuration = Self.clampedDuration(duration)
        let safeValue = Self.clampedValue(value, duration: duration)

        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let progress = safeDuration > 0 ? min(max(safeValue / safeDuration, 0), 1) : 0
            let barHeight: CGFloat = isScrubbing ? 8 : 5

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.16))
                    .frame(height: barHeight)

                // Parte já tocada na cor da capa.
                Capsule()
                    .fill(accent.opacity(isScrubbing ? 1 : 0.85))
                    .frame(width: width * progress, height: barHeight)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { gesture in
                        isScrubbing = true
                        let frac = min(max(gesture.location.x / width, 0), 1)
                        onDrag(frac * safeDuration)
                    }
                    .onEnded { gesture in
                        let frac = min(max(gesture.location.x / width, 0), 1)
                        onCommit(frac * safeDuration)
                        isScrubbing = false
                    }
            )
            .animation(.spring(response: 0.25, dampingFraction: 0.9), value: isScrubbing)
            .onChange(of: dragging) { _, isDragging in
                if !isDragging && isScrubbing { isScrubbing = false }
            }
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel("Posição da reprodução")
        .accessibilityValue("\(Self.formatAccessibilityTime(safeValue)) de \(Self.formatAccessibilityTime(safeDuration))")
        .accessibilityAdjustableAction { direction in
            onCommit(Self.adjustedValue(current: value, duration: duration, direction: direction))
        }
    }
}

/// "Sinal de áudio": o que você está ouvindo, em linguagem simples primeiro, e o técnico
/// recolhido embaixo. Lista nativa do iOS (como Ajustes), no lugar dos cartões soltos.
struct AudioSignalInspectorSheet: View {
    @Environment(AudioPlayerManager.self) private var player
    @State private var showMixer = false

    private var info: AudioStreamInfo { player.streamInfo }

    var body: some View {
        List {
            Section {
                SignalHero(info: info, suspendedForMixer: player.spatialSuspendedForMixer)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
            }

            if SpatialModePicker.isAvailable(info: info, player: player) {
                Section {
                    SpatialModePicker()
                } footer: {
                    Text("Compare o Áudio Espacial com o estéreo nesta música. Vale só para ela.")
                }
            }

            Section("Caminho do som") {
                SettingsRow(title: "Arquivo", icon: "doc.fill", color: .gray, value: fileText)
                SettingsRow(title: "Canais", icon: "waveform", color: .indigo, value: info.isInspected ? info.shortChannelBadge : "Analisando…")
                if !player.channelLabels.isEmpty, player.channelLabels.count > 2 {
                    Text(player.channelLabels.joined(separator: "  "))
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                }
                SettingsRow(title: "Processamento", icon: processingIcon, color: processingColor, value: processingText)
                SettingsRow(
                    title: "Saída",
                    icon: "speaker.wave.2.fill",
                    color: .blue,
                    value: "\(info.outputPortName.isEmpty ? "—" : info.outputPortName) · \(info.outputChannels) ch"
                )
            }

            Section {
                if player.channelLabels.count >= 2 {
                    Button {
                        showMixer = true
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Mixer de canais").foregroundStyle(.primary)
                                Text(mixerSummary).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            SettingsIcon(systemName: "slider.vertical.3", color: .orange)
                        }
                    }
                }
                if let track = player.currentTrack {
                    NavigationLink {
                        TrackDetailsView(track: track)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Arquivo e todas as tags")
                                Text(track.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        } icon: {
                            SettingsIcon(systemName: "doc.text.magnifyingglass", color: .teal)
                        }
                    }
                }
            }

            if let note = layoutNote {
                Section {
                    Label(note, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                DisclosureGroup("Detalhes técnicos") {
                    LabeledContent("Layout", value: info.sourceChannelLayout.isEmpty ? "—" : info.sourceChannelLayout)
                    if !info.layoutSource.isEmpty {
                        LabeledContent("Ordem dos canais", value: info.layoutSource)
                    }
                    if info.isEAC3 {
                        LabeledContent(
                            "Dolby Atmos (JOC)",
                            value: info.jocUnknown
                                ? "Não foi possível ler"
                                : (info.isAtmosJOC ? "Sim (complexidade \(info.jocComplexity))" : "Não (E-AC-3 comum)")
                        )
                    }
                    if info.isAtmosJOC && !info.jocSource.isEmpty {
                        LabeledContent("Atmos detectado por", value: info.jocSource)
                    }
                    if !info.formatFourCC.isEmpty {
                        LabeledContent("Formato (sistema)", value: "\(info.formatFourCC) · cookie \(info.cookieBytes) B")
                    }
                    if !info.bitDepthLabel.isEmpty {
                        LabeledContent("Profundidade", value: info.bitDepthLabel)
                    }
                    LabeledContent("Multicanal na sessão", value: info.supportsMultichannel ? "Habilitado" : "Desabilitado")
                    LabeledContent("Espacial no iOS", value: info.isSpatialAudioEnabled ? "Ligado" : "Desligado")
                    LabeledContent("Espacial nesta faixa", value: spatialHereText)
                    LabeledContent("Máximo da saída", value: "\(info.maxOutputChannels) ch")
                }

                DisclosureGroup("Como funciona o Áudio Espacial") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("São duas chaves. A do iOS fica na Central de Controle (segure o volume com os AirPods): **Desligado** toca tudo em estéreo; **Fixo** espacializa sem seguir a cabeça; **Cabeça** espacializa e acompanha os movimentos.")
                        Text("A do Octo é o seletor **Espacial | Estéreo**: com o iOS em Fixo ou Cabeça, \"Estéreo\" desliga o espacial só desta música, para comparar.")
                        Text("Em Atmos/E-AC-3, mutar ou mudar o volume de um canal desliga o espacial enquanto durar a edição: o iOS renderiza o Atmos por fora do mixer. Escolher **Espacial** no seletor limpa as edições por canal e religa o Atmos.")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                }
            } footer: {
                Text("Lido em tempo real do decodificador e da sessão de áudio do iOS. Nada é deduzido pelo nome do arquivo.")
            }
        }
        .listStyle(.insetGrouped)
        .mixerSheet(isPresented: $showMixer, player: player)
        .navigationTitle("Sinal de áudio")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var fileText: String {
        var parts: [String] = []
        if !info.sourceCodec.isEmpty { parts.append(info.sourceCodec) }
        if !info.sampleRateLabel.isEmpty { parts.append(info.sampleRateLabel) }
        parts.append(info.isOffline ? "no iPhone" : "Drive")
        return parts.joined(separator: " · ")
    }

    private var processingText: String {
        switch info.verdictLevel {
        case .loading: return "…"
        case .spatialVirtualized: return "Áudio Espacial"
        case .trueMultichannel: return "Nenhum (nativo)"
        case .downmixed:
            if info.spatialAllowedWithoutSystemReport { return "Espacial (não confirmado pelo iOS)" }
            return "Mistura para \(info.outputChannels).0"
        case .stereo: return "Nenhum"
        }
    }

    private var processingIcon: String {
        switch info.verdictLevel {
        case .spatialVirtualized: return "person.wave.2.fill"
        case .trueMultichannel: return "hifispeaker.2.fill"
        case .downmixed:
            return info.spatialAllowedWithoutSystemReport ? "person.wave.2.fill" : "arrow.triangle.merge"
        case .stereo, .loading: return "slash.circle"
        }
    }

    private var processingColor: Color {
        switch info.verdictLevel {
        case .spatialVirtualized: return .accentColor
        case .trueMultichannel: return .green
        case .downmixed:
            return info.spatialAllowedWithoutSystemReport ? .accentColor : .orange
        case .stereo, .loading: return .gray
        }
    }

    private var spatialHereText: String {
        guard info.isMultichannelOrAtmos else { return "Não se aplica" }
        if player.spatialSuspendedForMixer { return "Não (desligado pelo mixer)" }
        if info.appSpatialOff { return "Não (Estéreo escolhido)" }
        if !info.isSpatialAudioEnabled { return "Permitido (saída sem reporte do iOS)" }
        return "Sim"
    }

    /// Avisos sobre a ordem dos canais que mudam onde o som aparece.
    private var layoutNote: String? {
        let labels = Set(info.layoutLabels)
        if labels.isSuperset(of: ["Lc", "Rc", "Ls", "Rs"]) {
            return "Este 7.1 está marcado com Lc/Rc (caixas entre o centro e as frontais). Se no seu mix esses dois canais são traseiros, o iOS está tocando eles na frente: exporte como 7.1 surround (traseiras Rls/Rrs) ou em ALAC/FLAC."
        }
        if info.layoutIsGuessed {
            return "O arquivo não declara a ordem dos canais; o app usa a ordem padrão do FLAC/WAVE. Se algum canal estiver no lugar errado, grave o layout no arquivo ao exportar."
        }
        return nil
    }

    private var mixerSummary: String {
        let muted = player.mutedChannels.count
        let changed = player.channelGains.count
        if muted == 0 && changed == 0 {
            return "Volume, mudo e solo dos \(player.channelLabels.count) canais"
        }
        var parts: [String] = []
        if muted > 0 { parts.append("\(muted) mudo(s)") }
        if changed > 0 { parts.append("\(changed) com volume ajustado") }
        return parts.joined(separator: " · ")
    }
}

/// O que está tocando agora, em uma palavra grande e uma frase (topo do "Sinal de áudio").
private struct SignalHero: View {
    let info: AudioStreamInfo
    let suspendedForMixer: Bool

    var body: some View {
        let mode = ListeningMode(info: info)
        VStack(spacing: 10) {
            Image(systemName: mode.icon)
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .background(mode.color.gradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .symbolEffect(.bounce, value: mode.title)
            Text(mode.title)
                .font(.title2.weight(.bold))
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: mode.title)
    }

    private var subtitle: String {
        let n = info.sourceChannels
        let name = info.isAtmosJOC
            ? "Dolby Atmos"
            : AudioStreamInfo.layoutName(channels: n)
        switch info.verdictLevel {
        case .loading:
            return "Lendo o arquivo…"
        case .spatialVirtualized:
            return "O iOS transforma os \(n) canais deste \(name) em som em volta de você."
        case .trueMultichannel:
            return "Cada um dos \(n) canais vai direto para uma caixa da saída."
        case .downmixed:
            if suspendedForMixer {
                return "O mixer desligou o Áudio Espacial enquanto há canais editados. Os \(n) canais são misturados em estéreo."
            }
            if info.appSpatialOff {
                return "Você escolheu Estéreo nesta música: os \(n) canais do \(name) são misturados em 2."
            }
            if info.spatialAllowedWithoutSystemReport {
                let outputName = info.outputPortName.isEmpty ? "esta saída" : info.outputPortName
                return "O app permite Áudio Espacial neste \(name), mas o iOS não confirma o efeito em \(outputName)."
            }
            return "O Áudio Espacial está desligado no iOS (Central de Controle): os \(n) canais são misturados em 2."
        case .stereo:
            return n == 1 ? "Arquivo mono, tocado como foi gravado." : "Arquivo de 2 canais, tocado como foi gravado."
        }
    }
}

/// Modo de escuta resumido, usado no selo do player e no topo do "Sinal de áudio".
struct ListeningMode {
    let title: String
    let detail: String
    let icon: String
    let color: Color
    /// Espacial ou multicanal: o selo fica preenchido; estéreo fica só contornado.
    let isImmersive: Bool

    init(info: AudioStreamInfo) {
        let layout = info.sourceChannels > 0 ? AudioStreamInfo.layoutName(channels: info.sourceChannels) : ""
        switch info.verdictLevel {
        case .loading:
            self.init(title: "Analisando…", detail: "", icon: "waveform", color: .gray, isImmersive: false)
        case .spatialVirtualized:
            self.init(
                title: info.isAtmosJOC ? "Dolby Atmos" : "Áudio Espacial",
                detail: layout,
                icon: "person.wave.2.fill",
                color: .accentColor,
                isImmersive: true
            )
        case .trueMultichannel:
            self.init(title: "Multicanal", detail: layout, icon: "hifispeaker.2.fill", color: .green, isImmersive: true)
        case .downmixed:
            // Se o app está com Espacial permitido mas o iOS não confirma na saída (alto-falante
            // ou fone sem reporte), o selo acompanha o seletor em vez de contradizê-lo.
            if info.spatialAllowedWithoutSystemReport {
                self.init(
                    title: info.isAtmosJOC ? "Dolby Atmos" : "Áudio Espacial",
                    detail: layout,
                    icon: "person.wave.2.fill",
                    color: .accentColor,
                    isImmersive: true
                )
            } else {
                self.init(title: "Estéreo", detail: "\(info.isAtmosJOC ? "Atmos" : layout) → 2.0", icon: "speaker.wave.2.fill", color: .orange, isImmersive: false)
            }
        case .stereo:
            self.init(
                title: info.sourceChannels == 1 ? "Mono" : "Estéreo",
                detail: info.sourceCodec,
                icon: "speaker.wave.2.fill",
                color: .gray,
                isImmersive: false
            )
        }
    }

    private init(title: String, detail: String, icon: String, color: Color, isImmersive: Bool) {
        self.title = title
        self.detail = detail
        self.icon = icon
        self.color = color
        self.isImmersive = isImmersive
    }
}

/// Seletor Espacial | Estéreo: mostra qual está valendo (o botão antigo mostrava só um nome
/// e não dava para saber se era o estado ou a ação).
struct SpatialModePicker: View {
    @Environment(AudioPlayerManager.self) private var player
    var tint: Color? = nil

    /// Disponível em qualquer faixa multicanal ou Dolby Atmos — inclusive quando o mixer
    /// suspendeu o espacial em Atmos/E-AC-3 (tocar em "Espacial" limpa as edições por canal
    /// e religa o Atmos/Espacial). Não exige `isSpatialAudioEnabled`: nos alto-falantes do
    /// iPhone e em vários fones o iOS reporta falso mesmo aplicando a espacialização do `AVPlayerItem`.
    static func isAvailable(info: AudioStreamInfo, player: AudioPlayerManager) -> Bool {
        info.isMultichannelOrAtmos
    }

    private var selection: Binding<Bool> {
        Binding(
            get: { player.spatialAllowed },
            set: { wantSpatial in
                if wantSpatial != player.spatialAllowed { player.toggleSpatialAB() }
            }
        )
    }

    var body: some View {
        GlassSegmented(options: [(true, "Espacial"), (false, "Estéreo")], selection: selection, tint: tint)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Comparar Áudio Espacial e estéreo")
    }
}

struct AirPlayRoutePicker: UIViewRepresentable {
    let isDark: Bool

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = isDark ? .white : .label
        view.activeTintColor = UIColor.systemBlue
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = isDark ? .white : .label
    }
}

extension View {
    /// Cápsula de vidro dos botões embaixo do Palco (também nos players do Estúdio).
    func stageCapsule() -> some View {
        self
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .octoGlass(in: Capsule(), interactive: true)
    }
}
