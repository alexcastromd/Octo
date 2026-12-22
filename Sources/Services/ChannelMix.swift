import Foundation

/// Estado do mixer por canal do player principal: canais mudos, volume de cada canal, solo,
/// predefinição ativa e o mixer guardado para as próximas faixas.
///
/// Só as regras (o que o toque, o solo, a predefinição e o "Restaurar" fazem com o estado).
/// Levar esse estado ao áudio (`ChannelMuteState`, tap, Espacial) continua no
/// `AudioPlayerManager`. Testado à parte em `ChannelMixTests`.
struct ChannelMix: Equatable {
    /// Canais mudos (índice do canal na faixa atual).
    var muted: Set<Int> = []
    /// Volume de cada canal (0...1). Canal ausente = 100%.
    var gains: [Int: Float] = [:]
    /// Canal em que o usuário usou o gesto de solo (nil = não está em solo).
    var soloChannel: Int?
    /// Predefinição aplicada (nil = mixer à mão ou neutro).
    var activePreset: ChannelPreset?
    /// Mixer guardado por nome de canal, reaplicado nas próximas faixas.
    var remembered = SavedChannelMix()

    /// Nada mexido na faixa atual (o mixer guardado não conta).
    var isNeutral: Bool { muted.isEmpty && gains.isEmpty && activePreset == nil }

    /// Toque no canal: muda/desmuda. Sai do solo e da predefinição.
    mutating func toggleMute(_ channel: Int) {
        activePreset = nil
        soloChannel = nil
        if muted.contains(channel) {
            muted.remove(channel)
        } else {
            muted.insert(channel)
        }
    }

    /// Segurar o canal: deixa só ele tocando; de novo no mesmo, desfaz.
    /// Devolve false quando não há o que isolar (faixa com um canal só).
    @discardableResult
    mutating func solo(_ channel: Int, totalChannels total: Int) -> Bool {
        activePreset = nil
        guard total > 1 else { return false }
        let allExcept = Set((0..<total).filter { $0 != channel })
        if muted == allExcept {
            muted.removeAll()
            soloChannel = nil
        } else {
            muted = allExcept
            soloChannel = channel
        }
        return true
    }

    /// Volume do canal, limitado a 0...1 (perto de 100% conta como sem ajuste).
    /// Devolve o valor aplicado.
    @discardableResult
    mutating func setGain(_ value: Float, channel: Int) -> Float {
        activePreset = nil
        let clamped = min(max(value, 0), 1)
        if clamped >= 0.999 {
            gains.removeValue(forKey: channel)
        } else {
            gains[channel] = clamped
        }
        return clamped
    }

    /// "Restaurar": tudo a 100%, sem mudo, e esquece o mixer guardado.
    mutating func reset() {
        self = ChannelMix()
    }

    /// Aplica os mudos e volumes de uma predefinição aos canais da faixa (pelo nome).
    /// Não marca a predefinição como ativa: quem chama decide (ver `AudioPlayerManager.applyPreset`).
    mutating func apply(_ preset: ChannelPreset, to labels: [String]) {
        let mix = preset.apply(to: labels)
        muted = mix.muted
        gains = mix.gains
    }

    /// Guarda o mixer atual por nome de canal, para as próximas faixas.
    mutating func remember(labels: [String]) {
        guard !labels.isEmpty else { return }
        remembered = SavedChannelMix.capture(labels: labels, muted: muted, gains: gains, soloChannel: soloChannel)
    }

    /// Reaplica o mixer guardado nos canais da faixa atual. Devolve false quando o mixer
    /// guardado não mexe em nenhum canal desta faixa. Não altera o que está guardado:
    /// um solo no LFE segue valendo depois de uma faixa estéreo.
    @discardableResult
    mutating func applyRemembered(to labels: [String]) -> Bool {
        guard !remembered.isEmpty, !labels.isEmpty else { return false }
        let mix = remembered.apply(to: labels)
        guard !mix.muted.isEmpty || !mix.gains.isEmpty else { return false }
        if let solo = remembered.soloLabel, let idx = labels.firstIndex(of: solo) { soloChannel = idx }
        muted = mix.muted
        gains = mix.gains
        return true
    }

    /// Faixa nova: os índices de canal não valem mais. A predefinição só segue se o mixer
    /// for mantido entre faixas; o mixer guardado sempre fica.
    mutating func clearForNewTrack(keepingPreset keepPreset: Bool) {
        if !keepPreset { activePreset = nil }
        muted.removeAll()
        gains.removeAll()
        soloChannel = nil
    }

    /// Religar o Espacial em Atmos/E-AC-3: tira todas as edições por canal (inclusive as guardadas).
    mutating func clearForSpatial() {
        self = ChannelMix()
    }
}
