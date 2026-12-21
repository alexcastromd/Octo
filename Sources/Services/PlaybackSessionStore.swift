import Foundation
import os

/// Última sessão do player principal (fila, faixa e posição), para reabrir o app onde parou.
/// Os nomes dos campos são o formato gravado: mudar um deles apaga a sessão de quem atualizar.
struct PlaybackSession: Codable, Equatable {
    var queue: [DriveItem]
    var originalQueue: [DriveItem]
    var index: Int
    var time: Double
    var shuffled: Bool

    /// A faixa salva como atual (nil = sessão corrompida, índice fora da fila).
    var currentTrack: DriveItem? {
        queue.indices.contains(index) ? queue[index] : nil
    }
}

/// Onde a sessão fica gravada. Saiu do `AudioPlayerManager` para a troca de lugar
/// (hoje `UserDefaults`, que não é feito para filas grandes — ver docs/AUDITORIA.md, item 6)
/// mexer só aqui.
struct PlaybackSessionStore {
    static let key = "playerSession.v1"

    var defaults: UserDefaults = .standard

    func save(_ session: PlaybackSession) {
        do {
            defaults.set(try JSONEncoder().encode(session), forKey: Self.key)
        } catch {
            Logger.storage.error("Falha ao gravar a sessão do player: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Sessão salva válida, ou nil (nenhuma, ilegível ou com índice fora da fila).
    func load() -> PlaybackSession? {
        guard let data = defaults.data(forKey: Self.key),
              let session = try? JSONDecoder().decode(PlaybackSession.self, from: data),
              session.currentTrack != nil else { return nil }
        return session
    }
}
