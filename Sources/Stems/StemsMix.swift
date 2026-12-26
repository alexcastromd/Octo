import Foundation

/// Mistura de uma música: grupos desligados, solo e níveis (por nome de grupo e id de stem,
/// que não mudam se o arquivo for gerado de novo).
struct StemsMix: Codable, Equatable {
    var muted: Set<String> = []
    var solo: String?
    var groupGains: [String: Float] = [:]
    var stemGains: [String: Float] = [:]
    /// Volume que cada stem desligado tinha, para religar igual. Opcional: as misturas salvas
    /// por versões anteriores não têm este campo e precisam continuar abrindo.
    var offGains: [String: Float]?

    var isEmpty: Bool { muted.isEmpty && solo == nil && groupGains.isEmpty && stemGains.isEmpty }

    /// Toque num grupo. Em "só ele", sai do modo e volta a mistura de antes: os grupos que
    /// já estavam desligados continuam desligados. Fora dele, tira ou coloca o grupo.
    mutating func toggle(_ group: String) {
        if solo != nil {
            solo = nil
        } else if muted.contains(group) {
            muted.remove(group)
        } else {
            muted.insert(group)
        }
    }

    func isGroupOn(_ group: StemsManifest.Group) -> Bool {
        if let solo { return solo == group.nome }
        return !muted.contains(group.nome)
    }

    /// Volume final de um stem: grupo ligado × volume do grupo × volume do stem.
    func volume(of stem: StemsManifest.Stem, in group: StemsManifest.Group) -> Float {
        isGroupOn(group) ? (groupGains[group.nome] ?? 1) * (stemGains[stem.id] ?? 1) : 0
    }

    /// Volume mostrado na linha de um stem (0 = desligado). Num grupo de um stem só não há outro
    /// lugar para ver o volume do grupo (de misturas salvas por versões anteriores): entra na conta.
    func level(of stem: StemsManifest.Stem, in group: StemsManifest.Group) -> Float {
        guard isStemOn(stem, in: group) else { return 0 }
        let groupGain = group.stems.count == 1 ? groupGains[group.nome] ?? 1 : 1
        return groupGain * (stemGains[stem.id] ?? 1)
    }

    /// Um stem está ligado quando o grupo não foi desligado e o volume dele não é zero.
    func isStemOn(_ stem: StemsManifest.Stem, in group: StemsManifest.Group) -> Bool {
        !muted.contains(group.nome) && (stemGains[stem.id] ?? 1) > 0
    }

    /// Liga ou desliga um stem (desligado = volume zero, que já era gravado assim). Ao religar,
    /// volta o volume que ele tinha. Desligar o último desliga o grupo; ligar um num grupo
    /// desligado traz só ele.
    mutating func toggleStem(_ stem: StemsManifest.Stem, in group: StemsManifest.Group) {
        if isStemOn(stem, in: group) {
            turnOff(stem)
            guard !group.stems.contains(where: { isStemOn($0, in: group) }) else { return }
            for other in group.stems { turnOn(other) }
            muted.insert(group.nome)
            if solo == group.nome { solo = nil }
        } else {
            if muted.remove(group.nome) != nil {
                for other in group.stems where other.id != stem.id { turnOff(other) }
            }
            turnOn(stem)
        }
    }

    /// Volume de um stem. Dar volume a um stem desligado liga ele; levar até zero desliga
    /// (e aí religar volta em 100%: não há um volume escolhido para lembrar).
    mutating func setStemGain(_ value: Float, for stem: StemsManifest.Stem, in group: StemsManifest.Group) {
        let isOn = isStemOn(stem, in: group)
        if value <= 0 {
            guard isOn else { return }
            stemGains[stem.id] = nil
            toggleStem(stem, in: group)
        } else {
            // Mudo porque outro grupo está em "só ele": sai do modo, senão o volume mudaria sem som.
            if solo != group.nome { solo = nil }
            if group.stems.count == 1 { groupGains[group.nome] = nil }
            if !isOn { toggleStem(stem, in: group) }
            stemGains[stem.id] = value >= 0.995 ? nil : value
        }
    }

    private mutating func turnOff(_ stem: StemsManifest.Stem) {
        let gain = stemGains[stem.id] ?? 1
        guard gain > 0 else { return }
        if gain < 1 { offGains = (offGains ?? [:]).merging([stem.id: gain]) { $1 } }
        stemGains[stem.id] = 0
    }

    private mutating func turnOn(_ stem: StemsManifest.Stem) {
        guard let gain = stemGains[stem.id], gain <= 0 else { return }
        stemGains[stem.id] = offGains?[stem.id]
        forgetOffGain(stem)
    }

    private mutating func forgetOffGain(_ stem: StemsManifest.Stem) {
        offGains?[stem.id] = nil
        if offGains?.isEmpty == true { offGains = nil }
    }

    /// O que mudou dentro de um grupo, para a lista do player (nil = como veio):
    /// "Sem Bumbo", "3 de 5 ligados", "50%", "Bumbo 50%" ou,
    /// com mais de um volume mexido, "Volume alterado".
    func summary(for group: StemsManifest.Group) -> String? {
        var parts: [String] = []
        let groupGain = groupGains[group.nome] ?? 1
        if groupGain < 0.995 { parts.append("\(Int((groupGain * 100).rounded()))%") }
        let gains = group.stems.map { stemGains[$0.id] ?? 1 }
        let off = zip(group.stems, gains).filter { $0.1 <= 0 }.map(\.0)
        if off.count == 1, let stem = off.first {
            parts.append("Sem \(stem.nome)")
        } else if off.count > 1 {
            parts.append("\(group.stems.count - off.count) de \(group.stems.count) ligados")
        }
        let lowered = zip(group.stems, gains).filter { $0.1 > 0 && $0.1 < 0.995 }
        if lowered.count == 1, let (stem, gain) = lowered.first {
            let percent = "\(Int((gain * 100).rounded()))%"
            // Grupo de um stem só: o nome já está no título da linha.
            parts.append(group.stems.count == 1 ? percent : "\(stem.nome) \(percent)")
        } else if lowered.count > 1 {
            parts.append("Volume alterado")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// O que mudou, em até duas palavras, para a lista do Estúdio (nil = como veio).
    var shortSummary: String? {
        if let solo { return "Só \(Self.shortName(solo))" }
        if muted.count == 1, let group = muted.first { return "Sem \(Self.shortName(group))" }
        return isEmpty ? nil : "Mix alterado"
    }

    private static func shortName(_ group: String) -> String {
        switch group {
        case "Voz principal": return "voz"
        case "Teclados e synth": return "teclados"
        case "Cordas e sopros": return "cordas"
        default: return group.lowercased()
        }
    }

    /// Remove referências a grupos ausentes no manifesto atual para que um solo órfão
    /// não silencie a música inteira ao carregar.
    func sanitized(for manifest: StemsManifest) -> StemsMix {
        let validGroups = Set(manifest.grupos.map(\.nome))
        var clean = self
        if let solo = clean.solo, !validGroups.contains(solo) {
            clean.solo = nil
        }
        clean.muted.formIntersection(validGroups)
        return clean
    }
}
