import Foundation
import Observation

/// Predefinição do mixer: mudos e volumes pelo NOME do canal (L, C, LFE, Ls…), então vale
/// para qualquer faixa, seja qual for a ordem ou a quantidade de canais.
struct ChannelPreset: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var symbol: String = "slider.horizontal.3"
    /// Se preenchido, só estes canais tocam (os outros ficam mudos). Se a faixa não tem
    /// nenhum deles, nada é mutado.
    var keepOnly: Set<String>? = nil
    var muted: Set<String> = []
    /// Volume (0...1) de canais específicos.
    var gains: [String: Float] = [:]
    /// Volume dos canais que não estão em `gains`.
    var otherGain: Float = 1
    var isBuiltIn: Bool = false

    /// Índices mudos e volumes para uma faixa com estes canais.
    func apply(to labels: [String]) -> (muted: Set<Int>, gains: [Int: Float]) {
        var mutedIdx = Set<Int>()
        if let keep = keepOnly, labels.contains(where: keep.contains) {
            mutedIdx = Set(labels.indices.filter { !keep.contains(labels[$0]) })
        }
        for (i, label) in labels.enumerated() where muted.contains(label) {
            mutedIdx.insert(i)
        }
        // Mutar todos os canais não faz sentido: toca tudo.
        if mutedIdx.count >= labels.count { mutedIdx.removeAll() }

        var g: [Int: Float] = [:]
        for (i, label) in labels.enumerated() {
            let value = min(max(gains[label] ?? otherGain, 0), 1)
            if value < 0.999 { g[i] = value }
        }
        return (mutedIdx, g)
    }

    /// Muda alguma coisa numa faixa com estes canais? (As que não mudam nada ficam escondidas:
    /// "Só o teto" numa faixa 5.1, quase todas numa faixa estéreo.)
    func changesSomething(on labels: [String]) -> Bool {
        let result = apply(to: labels)
        return !result.muted.isEmpty || !result.gains.isEmpty
    }

    /// Guarda o mixer atual (índices) como predefinição.
    static func capture(name: String, labels: [String], muted: Set<Int>, gains: [Int: Float]) -> ChannelPreset {
        var preset = ChannelPreset(id: UUID().uuidString, name: name, symbol: "star")
        preset.muted = Set(muted.filter { labels.indices.contains($0) }.map { labels[$0] })
        for (ch, value) in gains where labels.indices.contains(ch) && value < 0.999 {
            preset.gains[labels[ch]] = value
        }
        return preset
    }

    // MARK: - Prontas

    static let frontLabels: Set<String> = ["L", "R", "C", "Lc", "Rc"]
    static let surroundLabels: Set<String> = ["Ls", "Rs", "Rls", "Rrs", "Lsd", "Rsd", "Cs", "Lw", "Rw"]
    static let heightLabels: Set<String> = ["Ltf", "Rtf", "Ctf", "Ltb", "Rtb", "Ctb", "Ts"]
    static let lfeLabels: Set<String> = ["LFE", "LFE2"]
    static let leftLabels: Set<String> = ["L", "Lc", "Ls", "Rls", "Lsd", "Lw", "Ltf", "Ltb"]
    static let rightLabels: Set<String> = ["R", "Rc", "Rs", "Rrs", "Rsd", "Rw", "Rtf", "Rtb"]

    private static func half(_ labels: Set<String>) -> [String: Float] {
        Dictionary(uniqueKeysWithValues: labels.map { ($0, Float(0.5)) })
    }

    /// Só combinações de vários canais (mutar um canal só já é um toque no Palco).
    static let builtIn: [ChannelPreset] = [
        ChannelPreset(id: "builtin.front", name: "Só a frente", symbol: "rectangle.portrait.tophalf.filled",
                      keepOnly: frontLabels.union(lfeLabels), isBuiltIn: true),
        ChannelPreset(id: "builtin.surround", name: "Só o ambiente (lados e trás)", symbol: "rectangle.portrait.bottomhalf.filled",
                      keepOnly: surroundLabels, isBuiltIn: true),
        ChannelPreset(id: "builtin.heights", name: "Só o teto", symbol: "arrow.up.to.line",
                      keepOnly: heightLabels, isBuiltIn: true),
        ChannelPreset(id: "builtin.noheights", name: "Sem o teto (só a base)", symbol: "arrow.down.to.line",
                      muted: heightLabels, isBuiltIn: true),
        ChannelPreset(id: "builtin.nofront", name: "Sem a frente", symbol: "circle.dashed",
                      muted: frontLabels, isBuiltIn: true),
        ChannelPreset(id: "builtin.dialog", name: "Voz em destaque", symbol: "text.bubble",
                      gains: ["C": 1], otherGain: 0.5, isBuiltIn: true),
        ChannelPreset(id: "builtin.softambience", name: "Ambiente mais baixo", symbol: "dial.low",
                      gains: half(surroundLabels.union(heightLabels)), isBuiltIn: true),
        ChannelPreset(id: "builtin.softfront", name: "Ambiente em destaque", symbol: "dial.high",
                      gains: half(frontLabels), isBuiltIn: true),
        ChannelPreset(id: "builtin.left", name: "Só o lado esquerdo", symbol: "l.circle",
                      keepOnly: leftLabels, isBuiltIn: true),
        ChannelPreset(id: "builtin.right", name: "Só o lado direito", symbol: "r.circle",
                      keepOnly: rightLabels, isBuiltIn: true),
    ]
}

/// Predefinições do usuário, guardadas no aparelho.
@MainActor
@Observable
final class ChannelPresetStore {
    static let shared = ChannelPresetStore()
    private static let key = "channelPresets.custom"

    private(set) var custom: [ChannelPreset] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([ChannelPreset].self, from: data) {
            custom = saved
        }
    }

    func add(_ preset: ChannelPreset) {
        custom.append(preset)
        save()
    }

    func remove(id: String) {
        custom.removeAll { $0.id == id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(custom) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
