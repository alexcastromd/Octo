import Foundation

/// Mistura de uma música: grupos desligados, solo e níveis (por nome de grupo e id de stem,
/// que não mudam se o arquivo for gerado de novo).
struct StemsMix: Codable, Equatable {
    var muted: Set<String> = []
    var solo: String?
    var groupGains: [String: Float] = [:]
    var stemGains: [String: Float] = [:]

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

    /// Um stem está ligado quando o grupo não foi desligado e o volume dele não é zero.
    func isStemOn(_ stem: StemsManifest.Stem, in group: StemsManifest.Group) -> Bool {
        !muted.contains(group.nome) && (stemGains[stem.id] ?? 1) > 0
    }

    /// Liga ou desliga um stem (desligado = volume zero, que já era gravado assim).
    /// Desligar o último desliga o grupo; ligar um num grupo desligado traz só ele.
    mutating func toggleStem(_ stem: StemsManifest.Stem, in group: StemsManifest.Group) {
        if isStemOn(stem, in: group) {
            stemGains[stem.id] = 0
            guard !group.stems.contains(where: { isStemOn($0, in: group) }) else { return }
            for other in group.stems { stemGains[other.id] = nil }
            muted.insert(group.nome)
            if solo == group.nome { solo = nil }
        } else {
            if muted.remove(group.nome) != nil {
                for other in group.stems { stemGains[other.id] = 0 }
            }
            stemGains[stem.id] = nil
        }
    }

    /// O que mudou dentro de um grupo, para a lista do player (nil = como veio):
    /// "Sem Bumbo", "3 de 5 ligados", "50%" ou "Volume alterado" (feito em versões antigas).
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
        } else if gains.contains(where: { $0 < 0.995 }) {
            parts.append("Volume alterado")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// O que mudou, em até duas palavras, para a lista do Estúdio (nil = como veio).
    var shortSummary: String? {
        if let solo { return "Só \(Self.shortName(solo))" }
        if muted.count == 1, let group = muted.first { return "Sem \(Self.shortName(group))" }
        return isEmpty ? nil : "Editada"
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
