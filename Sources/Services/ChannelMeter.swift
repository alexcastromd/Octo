import Foundation
import Observation

/// Níveis por canal publicados SEPARADOS do AudioPlayerManager.
///
/// Isolado do player para que só a view do Palco/Mixer observe as atualizações (24x/s),
/// sem redesenhar telas não relacionadas.
@MainActor
@Observable
final class ChannelMeter {
    private(set) var levels: [Float] = []
    /// Última leitura, sem avisar a tela: o fundo vivo tem relógio próprio e só consulta.
    @ObservationIgnored private(set) var latest: [Float] = []

    func update(_ newLevels: [Float]) {
        latest = newLevels
        // Ignora mudanças imperceptíveis para não redesenhar à toa
        if newLevels.count == levels.count {
            var changed = false
            for i in newLevels.indices where abs(newLevels[i] - levels[i]) > 0.015 {
                changed = true
                break
            }
            guard changed else { return }
        }
        levels = newLevels
    }

    func reset() {
        latest = []
        if !levels.isEmpty { levels = [] }
    }
}
