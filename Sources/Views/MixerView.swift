import Foundation
import SwiftUI

/// Mixer de canais, aberto como gaveta (sheet) por cima do player: o Palco continua visível
/// atrás, então não é repetido aqui. Volumes primeiro; opções no fim.
struct MixerView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var showSavePreset = false
    @State private var newPresetName = ""

    private var hasEdits: Bool { !player.mutedChannels.isEmpty || !player.channelGains.isEmpty }

    var body: some View {
        @Bindable var player = player
        List {
            if player.channelLabels.isEmpty {
                Section {
                    Text("Os canais aparecem quando a faixa começar a tocar.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(Array(player.channelLabels.enumerated()), id: \.offset) { idx, label in
                        ChannelStripRow(
                            label: label,
                            gain: player.channelGains[idx] ?? 1,
                            isMuted: player.mutedChannels.contains(idx),
                            onGain: { player.setGain($0, channel: idx) },
                            onLiveGain: { player.setGain($0, channel: idx, remember: false) },
                            onMute: { player.toggleMute(channel: idx); StageTip.done() },
                            onSolo: { player.solo(channel: idx); StageTip.done() }
                        )
                    }
                } header: {
                    Text("Volume por canal")
                } footer: {
                    if player.spatialSuspendedForMixer {
                        Text("Espacial desligado enquanto houver edição: em Atmos o iOS renderiza por fora do mixer. Escolher Espacial no player limpa as edições por canal e religa o Atmos.")
                    }
                }
            }

            Section {
                HStack {
                    Text("Predefinição")
                    Spacer()
                    ChannelPresetButton(
                        labels: player.channelLabels,
                        activeID: player.activePreset?.id,
                        hasEdits: hasEdits,
                        onApply: { player.applyPreset($0) },
                        onClear: { player.resetMixer() },
                        onSave: {
                            newPresetName = ""
                            showSavePreset = true
                        },
                        canSave: hasEdits
                    )
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Reforço de volume")
                    Picker("Reforço de volume", selection: $player.volumeBoostDB) {
                        ForEach(AudioPlayerManager.boostSteps, id: \.self) { db in
                            Text(db == 0 ? "Desl." : "+\(db) dB").tag(db)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .padding(.vertical, 2)
                Toggle("Manter ao trocar de faixa", isOn: $player.keepMixerBetweenTracks)
            } footer: {
                Text("O reforço passa do volume máximo do iPhone; acima de +3 dB pode distorcer.")
            }
        }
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
}

extension View {
    /// Abre o Mixer como gaveta (meia tela, arrastável até a tela toda).
    func mixerSheet(isPresented: Binding<Bool>, player: AudioPlayerManager) -> some View {
        sheet(isPresented: isPresented) {
            NavigationStack {
                MixerView()
            }
            .environment(player)
            .preferredColorScheme(.dark)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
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
/// mais "Restaurar todos os canais".
struct ChannelPresetButton: View {
    @Environment(ChannelPresetStore.self) private var store
    let labels: [String]
    let activeID: String?
    /// Há canal mudo ou com volume mudado (com ou sem predefinição).
    var hasEdits = false
    let onApply: (ChannelPreset) -> Void
    let onClear: () -> Void
    /// Mostra "Salvar o mixer atual…" e "Apagar uma minha" (só no Mixer).
    var onSave: (() -> Void)? = nil
    var canSave = false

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

                if let onSave {
                    Button(action: onSave) {
                        Label("Salvar como predefinição…", systemImage: "plus")
                    }
                    .disabled(!canSave)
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
                }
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

private struct ChannelStripRow: View {
    let label: String
    let gain: Float
    let isMuted: Bool
    let onGain: (Float) -> Void
    var onLiveGain: ((Float) -> Void)? = nil
    let onMute: () -> Void
    let onSolo: () -> Void

    /// Valor local enquanto arrasta, para o slider não depender de cada atualização do player.
    @State private var dragValue: Double?
    @State private var throttle = ChannelGainThrottle()

    private var shownValue: Double { dragValue ?? Double(gain) }

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .frame(width: 36, alignment: .leading)
                .foregroundStyle(isMuted ? .secondary : .primary)

            VStack(alignment: .leading, spacing: 0) {
                if let name = ChannelNames.name(for: label) {
                    Text(name)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Slider(
                    value: Binding(
                        // Mudo aparece vazio; o volume guardado volta ao religar.
                        get: { isMuted ? 0 : shownValue },
                        set: { newValue in
                            dragValue = newValue
                            let now = ProcessInfo.processInfo.systemUptime
                            if throttle.shouldSend(value: newValue, now: now, baseline: Double(gain)) {
                                (onLiveGain ?? onGain)(Float(newValue))
                            }
                        }
                    ),
                    in: 0...1,
                    onEditingChanged: { editing in
                        if editing {
                            throttle.reset()
                        } else {
                            if let value = dragValue {
                                onGain(Float(value))
                                dragValue = nil
                            }
                            throttle.reset()
                        }
                    }
                )
                .disabled(isMuted)
                .accessibilityLabel("Volume do canal \(ChannelNames.name(for: label) ?? label)")
            }

            Text(isMuted ? "mudo" : "\(Int((shownValue * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)

            Button(action: onMute) {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(isMuted ? Color.red : Color.accentColor)
            .accessibilityLabel(isMuted ? "Ativar canal \(label)" : "Mutar canal \(label)")

            Button("S", action: onSolo)
                .font(.caption.weight(.bold))
                .frame(width: 28, height: 28)
                .background(Color(.tertiarySystemFill), in: Circle())
                .buttonStyle(.borderless)
                .accessibilityLabel("Solo no canal \(label)")
        }
    }
}
