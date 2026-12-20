import AVFoundation
import Foundation

/// O que o `tools/octo-stems.py` grava na tag "desc" do .m4a: "OCTO-STEMS " + JSON com os
/// grupos (Voz, Bateria…) e, em cada um, os stems e o índice da faixa de áudio no arquivo.
struct StemsManifest: Codable, Equatable {
    struct Stem: Codable, Equatable, Identifiable {
        let id: String
        let nome: String
        /// Índice entre as faixas de ÁUDIO do arquivo (0 = primeira).
        let faixa: Int
        let db: Double?
    }

    struct Group: Codable, Equatable, Identifiable {
        let nome: String
        let stems: [Stem]
        var id: String { nome }
    }

    struct Dropped: Codable, Equatable {
        let id: String
        let nome: String
        let db: Double?
    }

    let versao: Int
    let grupos: [Group]
    let descartados: [Dropped]?

    static let prefix = "OCTO-STEMS "

    /// Lê o manifesto do arquivo. Sem manifesto (arquivo feito por outra ferramenta),
    /// cada faixa de áudio vira um grupo próprio, para a música ainda poder ser mixada.
    static func load(from asset: AVAsset, audioTrackCount: Int) async -> StemsManifest {
        if let items = try? await asset.load(.metadata) {
            for item in items {
                guard let text = try? await item.load(.stringValue) else { continue }
                if let manifest = decode(from: text, audioTrackCount: audioTrackCount) {
                    return manifest
                }
            }
        }
        return fallback(audioTrackCount: audioTrackCount)
    }

    static func load(fromMetadataTexts texts: [String], audioTrackCount: Int) -> StemsManifest {
        for text in texts {
            if let manifest = decode(from: text, audioTrackCount: audioTrackCount) {
                return manifest
            }
        }
        return fallback(audioTrackCount: audioTrackCount)
    }

    static func decode(from metadataText: String, audioTrackCount: Int) -> StemsManifest? {
        guard metadataText.hasPrefix(prefix) else { return nil }
        let json = Data(metadataText.dropFirst(prefix.count).utf8)
        guard let manifest = try? JSONDecoder().decode(StemsManifest.self, from: json),
              manifest.isValid(audioTrackCount: audioTrackCount) else {
            return nil
        }
        return manifest
    }

    /// Todo índice de faixa existe no arquivo e é único (um manifesto de outro arquivo
    /// ou com faixas repetidas cai no fallback sem duplicar parâmetros no AVAudioMix).
    func isValid(audioTrackCount: Int) -> Bool {
        guard audioTrackCount > 0 else { return false }
        let all = grupos.flatMap(\.stems)
        guard !all.isEmpty else { return false }
        var seen = Set<Int>()
        seen.reserveCapacity(all.count)
        for stem in all {
            guard (0..<audioTrackCount).contains(stem.faixa), seen.insert(stem.faixa).inserted else {
                return false
            }
        }
        return true
    }

    /// Índices únicos e válidos das faixas de áudio referenciadas pelo manifesto, em ordem crescente.
    func referencedTrackIndices(audioTrackCount: Int) -> [Int] {
        guard audioTrackCount > 0 else { return [] }
        return Set(grupos.flatMap(\.stems).map(\.faixa))
            .filter { (0..<audioTrackCount).contains($0) }
            .sorted()
    }

    /// Remove do manifesto os stems cujas faixas não puderam ser inseridas na composição,
    /// descartando grupos que ficarem vazios. Retorna o manifesto filtrado e os stems removidos.
    func pruning(toAvailableTrackIndices availableIndices: Set<Int>) -> (manifest: StemsManifest, failedStems: [Stem]) {
        var failedStems: [Stem] = []
        let filteredGroups: [Group] = grupos.compactMap { group in
            var kept: [Stem] = []
            for stem in group.stems {
                if availableIndices.contains(stem.faixa) {
                    kept.append(stem)
                } else {
                    failedStems.append(stem)
                }
            }
            return kept.isEmpty ? nil : Group(nome: group.nome, stems: kept)
        }
        let pruned = StemsManifest(versao: versao, grupos: filteredGroups, descartados: descartados)
        return (pruned, failedStems)
    }

    static func fallback(audioTrackCount: Int) -> StemsManifest {
        StemsManifest(
            versao: 0,
            grupos: (0..<audioTrackCount).map { i in
                Group(nome: "Faixa \(i + 1)", stems: [Stem(id: "faixa-\(i)", nome: "Faixa \(i + 1)", faixa: i, db: nil)])
            },
            descartados: nil
        )
    }
}
