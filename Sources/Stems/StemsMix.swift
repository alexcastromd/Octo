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

    /// Volumes alterados de um grupo, para a lista do player (nil = tudo em 100%).
    /// Grupo de um stem só: "80%". Com vários: "45% · Teclado 2%" ou "45% · 2 stems alterados".
    func levelSummary(for group: StemsManifest.Group) -> String? {
        func percent(_ gain: Float) -> String { "\(Int((gain * 100).rounded()))%" }
        let groupGain = groupGains[group.nome] ?? 1
        if group.stems.count == 1, let stem = group.stems.first {
            let gain = groupGain * (stemGains[stem.id] ?? 1)
            return gain < 0.995 ? percent(gain) : nil
        }
        var parts: [String] = []
        if groupGain < 0.995 { parts.append(percent(groupGain)) }
        let changed = group.stems.filter { (stemGains[$0.id] ?? 1) < 0.995 }
        if changed.count == 1, let stem = changed.first {
            parts.append("\(stem.nome) \(percent(stemGains[stem.id] ?? 1))")
        } else if changed.count > 1 {
            parts.append("\(changed.count) stems alterados")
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
