import Foundation
import Observation

/// Posição da faixa publicada SEPARADA do AudioPlayerManager (mesma ideia do ChannelMeter).
///
/// O tempo muda 2x por segundo. Isolado do player para que só a barra de progresso
/// observe esta propriedade enquanto a música toca.
@MainActor
@Observable
final class PlaybackClock {
    private(set) var time: Double = 0

    func update(_ newTime: Double) {
        guard abs(newTime - time) >= 0.05 || newTime == 0 else { return }
        time = newTime
    }
}
