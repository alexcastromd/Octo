import Foundation
import SwiftUI
import UIKit

/// Mixer de canais, aberto como gaveta (sheet) por cima do player: o Palco continua visível
/// atrás, então não é repetido aqui. Um controle em pé por canal, com o som subindo dentro dele.
/// Puxar a gaveta para cima só revela o reforço de volume e as opções: os controles não mudam
/// de tamanho nem de cor.
struct MixerView: View {
    /// Altura da gaveta recolhida: deixa o Palco inteiro à vista.
    static let compactHeight: CGFloat = 430
    /// Aberta: a altura justa para as opções, sem sobrar espaço vazio.
    static let expandedHeight: CGFloat = 580
    /// Fixa, para os controles não esticarem enquanto a gaveta é puxada.
    private static let stripHeight: CGFloat = 284

    @Environment(AudioPlayerManager.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var showSavePreset = false
    @State private var newPresetName = ""
    @State private var backdrop: ArtworkBackdrop?

    private var hasEdits: Bool { !player.mutedChannels.isEmpty || !player.channelGains.isEmpty }

    var body: some View {
        GeometryReader { geo in
            // As opções acendem acompanhando o dedo; recolhida, não aparecem pela borda de baixo.
            let reveal = min(max((geo.size.height - 370) / 110, 0), 1)
            VStack(spacing: 10) {
                if player.channelLabels.isEmpty {
                    Text("Os canais aparecem quando a faixa começar a tocar.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.stripHeight)
                } else {
                    MixerPresetChips(
                        labels: player.channelLabels,
                        activeID: player.activePreset?.id,
                        hasEdits: hasEdits,
                        onApply: { player.applyPreset($0) },
                        onClear: { player.resetMixer() },
                        onSave: {
                            newPresetName = ""
                            showSavePreset = true
                        }
                    )
                    strips(width: geo.size.width)
                        .frame(height: Self.stripHeight)
                }
                options
                    .opacity(reveal)
                    .allowsHitTesting(reveal > 0.5)
                    .accessibilityHidden(reveal < 0.5)
            }
            .padding(.top, 4)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        // Seis a oito colunas não têm para onde crescer com letras gigantes.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .task(id: player.currentArtwork.map { ObjectIdentifier($0) }) {
            guard let artwork = player.currentArtwork else {
                backdrop = nil
                return
            }
            let ready = await ArtworkBackdrop.prepare(artwork)
            guard !Task.isCancelled else { return }
            backdrop = ready
        }
        // Conta própria no medidor: o Mixer também abre pelo "Sinal de áudio", sem o Palco.
        .onAppear { player.beginMetering() }
        .onDisappear { player.endMetering() }
        .alert("Nova predefinição", isPresented: $showSavePreset) {
            TextField("Nome", text: $newPresetName)
            Button("Salvar") { player.saveCurrentMixAsPreset(named: newPresetName) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Guarda os canais mudos e os volumes atuais.")
        }
        .navigationTitle("Mixer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Restaurar") {
                    withAnimation { player.resetMixer() }
                }
                .disabled(!hasEdits)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("OK") { dismiss() }
            }
        }
    }

    /// Até 8 canais dividem a largura; com mais (alturas), rola para o lado.
    @ViewBuilder
    private func strips(width: CGFloat) -> some View {
        let labels = player.channelLabels
        let available = max(width - 20, 1)
        let column = max(available / CGFloat(max(labels.count, 1)), 42)
        let row = HStack(spacing: 0) {
            ForEach(Array(labels.enumerated()), id: \.offset) { idx, label in
                MixerChannelStrip(
                    label: label,
                    index: idx,
                    meter: player.meter,
                    accent: backdrop?.accent ?? .white,
                    gain: player.channelGains[idx] ?? 1,
                    isMuted: player.mutedChannels.contains(idx),
                    isSolo: labels.count > 1 && player.mutedChannels.count == labels.count - 1
                        && !player.mutedChannels.contains(idx),
                    onGain: { player.setGain($0, channel: idx) },
                    onLiveGain: { player.setGain($0, channel: idx, remember: false) },
                    onMute: { player.toggleMute(channel: idx); StageTip.done() },
                    onSolo: { player.solo(channel: idx); StageTip.done() }
                )
                .frame(width: min(column, 84))
            }
        }
        if column * CGFloat(labels.count) > available + 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                row.padding(.horizontal, 10)
            }
        } else {
            row.frame(maxWidth: .infinity)
        }
    }

    private var options: some View {
        @Bindable var player = player
        return VStack(alignment: .leading, spacing: 10) {
            Text("Reforço de volume")
                .accessibilityHidden(true)
            // Seletor e chave desenhados em SwiftUI: os do sistema são views do UIKit e, com a
            // gaveta em movimento, andavam separados do resto e passavam por cima do M e do S.
            MixerBoostPicker(selection: $player.volumeBoostDB)
            Toggle("Manter ao trocar de faixa", isOn: $player.keepMixerBetweenTracks)
                .toggleStyle(MixerSwitchStyle())
                .padding(.top, 4)
            Text(player.spatialSuspendedForMixer
                ? "Espacial desligado enquanto houver edição por canal. Restaurar liga de novo."
                : "O reforço passa do volume máximo do iPhone; acima de +3 dB pode distorcer.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Reforço de volume em botões lado a lado, com o visual do seletor do sistema.
private struct MixerBoostPicker: View {
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AudioPlayerManager.boostSteps, id: \.self) { db in
                let isOn = db == selection
                Button { selection = db } label: {
                    Text(db == 0 ? "Desl." : "+\(db) dB")
                        .font(.subheadline.weight(isOn ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(Color.white.opacity(isOn ? 0.28 : 0), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(db == 0 ? "Reforço de volume desligado" : "Reforço de volume: mais \(db) decibéis")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.black.opacity(0.22), in: Capsule())
        .animation(.snappy(duration: 0.2), value: selection)
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// Chave liga/desliga igual à do sistema, mas só em SwiftUI (ver `MixerView.options`).
private struct MixerSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label
                Spacer(minLength: 12)
                Capsule()
                    .fill(configuration.isOn ? Color.green : Color.white.opacity(0.2))
                    .frame(width: 58, height: 28)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Capsule()
                            .fill(.white)
                            .frame(width: 34, height: 24)
                            .padding(2)
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.snappy(duration: 0.2), value: configuration.isOn)
        .sensoryFeedback(.selection, trigger: configuration.isOn)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "ligado" : "desligado")
    }
}

extension View {
    /// Abre o Mixer como gaveta (meia tela, arrastável até aparecerem as opções).
    func mixerSheet(isPresented: Binding<Bool>, player: AudioPlayerManager) -> some View {
        sheet(isPresented: isPresented) {
            NavigationStack {
                MixerView()
            }
            .environment(player)
            .preferredColorScheme(.dark)
            .presentationDetents([.height(MixerView.compactHeight), .height(MixerView.expandedHeight)])
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled)
            .presentationBackground { MixerSheetBackground(artwork: player.currentArtwork) }
        }
    }
}

/// Fundo da gaveta: o mesmo do player, um pouco mais escuro. Com o vidro do sistema a cor pulava
/// ao puxar (vidro, depois preto, depois a cor da capa), porque o iOS troca o material no caminho.
private struct MixerSheetBackground: View {
    let artwork: UIImage?

    var body: some View {
        // Altura fixa: se acompanhasse a gaveta, a imagem mudaria de escala enquanto ela é puxada.
        Color.clear
            .overlay(alignment: .top) {
                ArtworkBlurBackground(artwork: artwork)
                    .overlay(Color.black.opacity(0.22))
                    .frame(height: 900)
            }
            .clipped()
            .ignoresSafeArea()
    }
}

/// Predefinições em botões no topo do Mixer: um toque aplica. O "…" guarda restaurar, salvar e apagar.
private struct MixerPresetChips: View {
    @Environment(ChannelPresetStore.self) private var store
    let labels: [String]
    let activeID: String?
    let hasEdits: Bool
    let onApply: (ChannelPreset) -> Void
    let onClear: () -> Void
    let onSave: () -> Void

    var body: some View {
        let mine = store.custom.filter { $0.changesSomething(on: labels) }
        let builtIns = ChannelPreset.builtIn.filter { $0.changesSomething(on: labels) }
        ScrollView(.horizontal, showsIndicators: false) {
            OctoGlassContainer(spacing: 4) {
                HStack(spacing: 8) {
                    menu
                    if hasEdits && activeID == nil {
                        Button(action: onSave) {
                            chip(Label("Salvar", systemImage: "plus"), isOn: false)
                        }
                        .accessibilityLabel("Salvar como predefinição")
                    }
                    Button { animated(onClear) } label: {
                        chip(Text("Tudo"), isOn: !hasEdits)
                    }
                    .accessibilityLabel("Tudo: todos os canais no volume original")
                    .accessibilityAddTraits(hasEdits ? [] : .isSelected)
                    // As suas primeiro, com a estrela.
                    ForEach(mine) { preset in
                        button(for: preset, title: Label(preset.name, systemImage: "star.fill"))
                    }
                    ForEach(builtIns) { preset in
                        button(for: preset, title: Text(Self.shortName(preset.name)))
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
            }
        }
        // O brilho do vidro passa um pouco da borda.
        .scrollClipDisabled()
        .frame(height: 38)
    }

    private var menu: some View {
        Menu {
            Button { animated(onClear) } label: {
                Label("Restaurar todos os canais", systemImage: "arrow.counterclockwise")
            }
            .disabled(!hasEdits)
            Button(action: onSave) {
                Label("Salvar como predefinição…", systemImage: "plus")
            }
            .disabled(!hasEdits)
            if !store.custom.isEmpty {
                Menu {
                    ForEach(store.custom) { preset in
                        Button(role: .destructive) {
                            if preset.id == activeID { onClear() }
                            store.remove(id: preset.id)
                        } label: {
                            Text(preset.name)
                        }
                    }
                } label: {
                    Label("Apagar predefinição", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .frame(width: 42, height: 36)
                .contentShape(Capsule())
                .octoGlass(in: Capsule(), interactive: true)
        }
        .accessibilityLabel("Salvar e apagar predefinições")
    }

    private func button<Title: View>(for preset: ChannelPreset, title: Title) -> some View {
        let isOn = preset.id == activeID
        return Button { animated { onApply(preset) } } label: {
            chip(title, isOn: isOn)
        }
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func chip<Title: View>(_ title: Title, isOn: Bool) -> some View {
        title
            .font(.subheadline.weight(isOn ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(isOn ? Color.black : Color.white)
            .padding(.horizontal, 15)
            .frame(height: 36)
            .background(Color.white.opacity(isOn ? 1 : 0), in: Capsule())
            .contentShape(Capsule())
            .octoGlass(in: Capsule(), isActive: !isOn, interactive: true)
    }

    private func animated(_ action: () -> Void) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { action() }
    }

    /// Sem a explicação entre parênteses, que não cabe num botão.
    private static func shortName(_ name: String) -> String {
        name.components(separatedBy: " (").first ?? name
    }
}

/// Restaura todos os canais, ao lado das Predefinições. Só ícone, e só quando há o que restaurar:
/// escondido mas guardando lugar, ele deixava os outros botões fora do centro.
struct StageResetButton: View {
    let action: () -> Void

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { action() }
        } label: {
            Image(systemName: "arrow.counterclockwise")
                .font(.caption.weight(.semibold))
                .frame(width: 34, height: 34)
                .octoGlass(in: Circle(), interactive: true)
                .contentShape(Rectangle().inset(by: -5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Restaurar todos os canais")
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }
}

/// Botão "Predefinições" no padrão de menu da Apple: mostra o estado atual (predefinição,
/// "Ajuste manual" ou "Predefinições") e abre uma lista de escolha com o ✓ do sistema,
/// mais "Restaurar todos os canais". Salvar e apagar ficam no Mixer (`MixerPresetChips`).
struct ChannelPresetButton: View {
    @Environment(ChannelPresetStore.self) private var store
    let labels: [String]
    let activeID: String?
    /// Há canal mudo ou com volume mudado (com ou sem predefinição).
    var hasEdits = false
    let onApply: (ChannelPreset) -> Void
    let onClear: () -> Void

    private var all: [ChannelPreset] { ChannelPreset.builtIn + store.custom }

    var body: some View {
        let builtIns = ChannelPreset.builtIn.filter { $0.changesSomething(on: labels) }
        let mine = store.custom.filter { $0.changesSomething(on: labels) }
        let active = all.first { $0.id == activeID }
        let selection = Binding<String?>(
            get: { activeID },
            set: { id in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    if let id, let preset = all.first(where: { $0.id == id }) {
                        onApply(preset)
                    } else {
                        onClear()
                    }
                }
            }
        )

        Menu {
            if builtIns.isEmpty && mine.isEmpty {
                Text("Nenhuma predefinição muda algo nesta faixa")
            } else {
                Picker("Predefinição", selection: selection) {
                    // As suas primeiro: no fim da lista era preciso rolar para chegar nelas.
                    if !mine.isEmpty {
                        Section("Minhas") {
                            ForEach(mine) { preset in
                                Label(preset.name, systemImage: preset.symbol).tag(preset.id as String?)
                            }
                        }
                    }
                    if !builtIns.isEmpty {
                        Section("Prontas") {
                            ForEach(builtIns) { preset in
                                Label(preset.name, systemImage: preset.symbol).tag(preset.id as String?)
                            }
                        }
                    }
                }
                .pickerStyle(.inline)
            }

            Section {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { onClear() }
                } label: {
                    Label("Restaurar todos os canais", systemImage: "arrow.counterclockwise")
                }
                .disabled(!hasEdits)
            }
        } label: {
            Label(active?.name ?? (hasEdits ? "Ajuste manual" : "Predefinições"),
                  systemImage: active?.symbol ?? "slider.horizontal.3")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .octoGlass(in: Capsule(), interactive: true)
        }
        .accessibilityLabel("Predefinições de canais")
        .accessibilityValue(active?.name ?? (hasEdits ? "Ajuste manual" : "Nenhuma"))
    }
}

/// Limita a frequência das atualizações de ganho enquanto o usuário arrasta o slider
/// (no máximo a cada ~33 ms e quando a variação passa de 1% ou encosta nos extremos).
struct ChannelGainThrottle {
    static let minInterval: TimeInterval = 0.033
    static let minDelta: Double = 0.01

    private var lastSentTime: TimeInterval?
    private var lastSentValue: Double?

    mutating func shouldSend(value: Double, now: TimeInterval, baseline: Double) -> Bool {
        let reference = lastSentValue ?? baseline
        let delta = abs(value - reference)
        let isEndpoint = (value <= 0.001 || value >= 0.999) && delta > 0.0005
        guard isEndpoint || delta >= Self.minDelta else { return false }
        if let lastTime = lastSentTime, now - lastTime < Self.minInterval {
            return false
        }
        lastSentTime = now
        lastSentValue = value
        return true
    }

    mutating func reset() {
        lastSentTime = nil
        lastSentValue = nil
    }
}

/// Um canal do Mixer: nome, controle em pé com o medidor dentro, volume em dB, M (mudo) e S (solo).
private struct MixerChannelStrip: View {
    let label: String
    let index: Int
    let meter: ChannelMeter
    let accent: Color
    let gain: Float
    let isMuted: Bool
    let isSolo: Bool
    let onGain: (Float) -> Void
    let onLiveGain: (Float) -> Void
    let onMute: () -> Void
    let onSolo: () -> Void

    /// Altura do botão (0...1) enquanto arrasta, para não depender de cada atualização do player.
    @State private var dragValue: Double?
    @State private var dragStart: Double = 1
    @State private var throttle = ChannelGainThrottle()

    private static let thumbHeight: CGFloat = 28

    private var position: Double { dragValue ?? ChannelFaderScale.position(gain: Double(gain)) }
    private var shownGain: Double { dragValue.map(ChannelFaderScale.gain(position:)) ?? Double(gain) }
    /// Mudo e parado. Durante o arraste o controle aparece normal, para se ver o volume escolhido.
    private var looksMuted: Bool { isMuted && dragValue == nil }
    private var fullName: String { ChannelNames.name(for: label) ?? label }

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 0) {
                Text(label)
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                Text(ChannelNames.shortName(for: label) ?? " ")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityHidden(true)

            fader

            Text(looksMuted ? "mudo" : ChannelFaderScale.text(gain: shownGain))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityHidden(true)

            toggle("M", isOn: isMuted, color: .red, textOn: .white, action: onMute)
                .accessibilityLabel(isMuted ? "Ativar: \(fullName)" : "Mutar: \(fullName)")
            toggle("S", isOn: isSolo, color: .yellow, textOn: .black, action: onSolo)
                .accessibilityLabel("Ouvir só: \(fullName)")
        }
    }

    private var fader: some View {
        GeometryReader { geo in
            let travel = max(geo.size.height - Self.thumbHeight, 1)
            ZStack(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    Rectangle().fill(.black.opacity(0.3))
                    Rectangle()
                        .fill(.white.opacity(looksMuted ? 0 : 0.12))
                        .frame(height: Self.thumbHeight / 2 + travel * position)
                    MixerLevelBar(
                        meter: meter,
                        index: index,
                        accent: accent,
                        base: Self.thumbHeight / 2,
                        travel: travel
                    )
                    marks(travel: travel)
                }
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.7))
                .padding(.horizontal, 7)

                thumb
                    .offset(y: -travel * position)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { onGain(1) }
            }
            .gesture(
                MixerFaderPan(
                    onBegan: {
                        dragStart = ChannelFaderScale.position(gain: Double(gain))
                        dragValue = dragStart
                        throttle.reset()
                    },
                    onChanged: { translation in
                        // A partir de onde estava, sem pular até o dedo.
                        let value = min(max(dragStart - Double(translation / travel), 0), 1)
                        dragValue = value
                        let now = ProcessInfo.processInfo.systemUptime
                        if throttle.shouldSend(value: value, now: now, baseline: dragStart) {
                            onLiveGain(Float(ChannelFaderScale.gain(position: value)))
                        }
                    },
                    onEnded: {
                        if let value = dragValue { onGain(Float(ChannelFaderScale.gain(position: value))) }
                        dragValue = nil
                        throttle.reset()
                    }
                )
            )
        }
        .frame(maxWidth: 58)
        .frame(minHeight: 120)
        .accessibilityElement()
        .accessibilityLabel("Volume: \(fullName)")
        .accessibilityValue(isMuted ? "mudo" : ChannelFaderScale.spokenText(gain: shownGain))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onGain(Float(ChannelFaderScale.gain(position: min(position + 0.05, 1))))
            case .decrement: onGain(Float(ChannelFaderScale.gain(position: max(position - 0.05, 0))))
            @unknown default: break
            }
        }
    }

    /// Riscos de 10 em 10 dB na borda: mostram que a escala é a mesma em todos os canais.
    private func marks(travel: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
            ForEach(ChannelFaderScale.marks, id: \.self) { db in
                Rectangle()
                    .fill(.white.opacity(0.3))
                    .frame(width: 7, height: 1)
                    .offset(y: -(Self.thumbHeight / 2 + travel * ChannelFaderScale.position(db: db)))
            }
        }
    }

    /// Branco parado; vira vidro enquanto o dedo segura, como os controles do iOS. Mudo, fica
    /// vazado e com o alto-falante cortado: ali está só o volume guardado, não o que se ouve.
    private var thumb: some View {
        let isDragging = dragValue != nil
        return Capsule()
            .fill(looksMuted ? Color.black.opacity(0.35) : Color.white.opacity(isDragging ? 0.15 : 1))
            .strokeBorder(.white.opacity(looksMuted ? 0.45 : 0), lineWidth: 1)
            .overlay {
                if looksMuted {
                    Image(systemName: "speaker.slash.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                } else {
                    Capsule()
                        .fill(isDragging ? Color.white : Color.black.opacity(0.35))
                        .frame(width: 18, height: 2)
                }
            }
            .frame(height: Self.thumbHeight)
            .octoGlass(in: Capsule(), isActive: isDragging)
            .shadow(color: .black.opacity(looksMuted ? 0 : 0.25), radius: 4, y: 2)
            .padding(.horizontal, 2)
            .scaleEffect(isDragging ? 1.15 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.75), value: isDragging)
    }

    private func toggle(_ title: String, isOn: Bool, color: Color, textOn: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(isOn ? textOn : .white)
                .frame(maxWidth: 48)
                .frame(height: 32)
                .background(isOn ? color : Color.white.opacity(0.15), in: Capsule())
                .padding(.horizontal, 2)
                .contentShape(Rectangle().inset(by: -3))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// O som que sai de um canal, já com volume e reforço, na mesma escala em dB do controle e de
/// todos os outros canais (e com a mesma leitura do Palco). Como baixar o volume tira os mesmos
/// dB do som, a barra desce junto com o botão; só passa dele quando o reforço está ligado.
/// View à parte: só ela é refeita a cada leitura do medidor (15x/s), e não o Mixer inteiro.
private struct MixerLevelBar: View {
    let meter: ChannelMeter
    let index: Int
    let accent: Color
    /// Meio do botão branco quando ele está embaixo de tudo.
    let base: CGFloat
    let travel: CGFloat
    /// Ponto mais alto recente, que desce devagar.
    @State private var peak: Double = 0

    var body: some View {
        let levels = meter.levels
        let level = ChannelFaderScale.position(meterLevel: index < levels.count ? Double(levels[index]) : 0)
        ZStack(alignment: .bottom) {
            // Degradê do tamanho do controle todo: a cor de cada altura não muda com o nível.
            LinearGradient(colors: [accent, accent.mix(with: .white, by: 0.65)], startPoint: .bottom, endPoint: .top)
                .mask(alignment: .bottom) { Rectangle().frame(height: height(level)) }
            Rectangle()
                .fill(.white.opacity(peak > 0.03 ? 0.9 : 0))
                .frame(height: 2)
                .offset(y: -height(peak))
        }
        .animation(.linear(duration: 0.08), value: level)
        .animation(.linear(duration: 0.08), value: peak)
        .onChange(of: level) { _, new in
            peak = new <= 0 ? 0 : max(new, peak - 0.02)
        }
        .accessibilityHidden(true)
    }

    /// Alinhada ao meio do botão; perto do silêncio encolhe até sumir, em vez de sobrar um toco.
    private func height(_ position: Double) -> CGFloat {
        base * CGFloat(min(position / 0.05, 1)) + travel * CGFloat(position)
    }
}

/// Arrastar para cima e para baixo. Gesto do UIKit porque a gaveta também se move na vertical:
/// com `DragGesture` as duas disputavam o dedo. Aqui a gaveta espera, e um gesto para o lado
/// continua rolando os canais.
private struct MixerFaderPan: UIGestureRecognizerRepresentable {
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            onBegan()
            onChanged(recognizer.translation(in: recognizer.view).y)
        case .changed:
            onChanged(recognizer.translation(in: recognizer.view).y)
        case .ended, .cancelled, .failed:
            onEnded()
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.y) >= abs(velocity.x)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer is UIPanGestureRecognizer
        }
    }
}
