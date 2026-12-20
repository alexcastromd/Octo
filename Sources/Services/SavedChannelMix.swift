import Foundation

/// Mute/solo/volume do mixer guardados pelo NOME do canal (L, C, LFE...), para valer
/// também nas próximas faixas. Pelo índice não daria: a ordem muda entre arquivos
/// (E-AC-3/AC-3 vêm L C R Ls Rs LFE; FLAC/WAV 5.1 vêm L R C LFE Ls Rs).
struct SavedChannelMix: Equatable {
    /// Solo é guardado como solo: numa faixa com mais canais, os extras também ficam mudos.
    var soloLabel: String?
    var mutedLabels: Set<String> = []
    var gains: [String: Float] = [:]

    var isEmpty: Bool { soloLabel == nil && mutedLabels.isEmpty && gains.isEmpty }

    /// Lê o estado atual do mixer (índices) e guarda por nome. `soloChannel` é o canal em
    /// que o usuário usou o gesto de SOLO: só ele vira solo (mutar à mão todos menos um,
    /// ex.: R num estéreo, continua sendo "R mudo", e não "solo L" na próxima faixa 5.1).
    static func capture(labels: [String], muted: Set<Int>, gains: [Int: Float], soloChannel: Int? = nil) -> SavedChannelMix {
        var mix = SavedChannelMix()
        let valid = muted.filter { labels.indices.contains($0) }
        let unmuted = labels.indices.filter { !valid.contains($0) }
        if let solo = soloChannel, labels.count > 1, unmuted == [solo] {
            mix.soloLabel = labels[solo]
        } else {
            mix.mutedLabels = Set(valid.map { labels[$0] })
        }
        for (ch, g) in gains where labels.indices.contains(ch) && g < 0.999 {
            mix.gains[labels[ch]] = g
        }
        return mix
    }

    /// Converte para os índices de uma faixa com estes canais.
    func apply(to labels: [String]) -> (muted: Set<Int>, gains: [Int: Float]) {
        var muted = Set<Int>()
        if let solo = soloLabel {
            // Canal do solo ausente nesta faixa: toca tudo (o solo segue guardado).
            if labels.count > 1, labels.contains(solo) {
                muted = Set(labels.indices.filter { labels[$0] != solo })
            }
        } else {
            muted = Set(labels.indices.filter { mutedLabels.contains(labels[$0]) })
        }
        var g: [Int: Float] = [:]
        for (i, label) in labels.enumerated() {
            if let value = gains[label] { g[i] = value }
        }
        return (muted, g)
    }
}
