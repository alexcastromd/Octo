import Foundation
import os

/// Última sessão do player principal (fila, faixa e posição), para reabrir o app onde parou.
/// Os nomes dos campos são os do formato antigo (`PlaybackSessionStore.legacyKey`), que ainda é
/// lido: mudar um deles apaga a sessão de quem atualizar.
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

/// Onde a sessão fica gravada, em duas partes:
/// - a **posição** (faixa, índice e tempo) muda em toda pausa e troca de música: poucos bytes, no
///   `UserDefaults`;
/// - a **fila** pode ter centenas de faixas com todos os metadados: vai para um arquivo, fora da
///   thread da tela, e só quando muda.
///
/// Antes tudo ia junto para o `UserDefaults`, na thread da tela, a cada pausa e a cada troca.
@MainActor
final class PlaybackSessionStore {
    nonisolated static let key = "playerSession.v2"
    /// Formato antigo: tudo num pacote só. Lido uma vez e apagado quando a fila nova é gravada.
    nonisolated static let legacyKey = "playerSession.v1"

    private struct Position: Codable {
        let queueID: String
        /// A faixa inteira: se o app fechar antes de a fila ser gravada, ao menos ela volta.
        let track: DriveItem
        let index: Int
        let time: Double
        let shuffled: Bool
    }

    /// Cada faixa aparece uma vez; as duas ordens (tocando e original) apontam para ela.
    private struct QueueFile: Codable {
        let id: String
        let tracks: [DriveItem]
        let queue: [Int]
        let original: [Int]

        init(id: String, queue: [DriveItem], original: [DriveItem]?) {
            var tracks: [DriveItem] = []
            var byID: [String: Int] = [:]
            var overflow: [DriveItem: Int]?
            tracks.reserveCapacity(queue.count)
            byID.reserveCapacity(queue.count)
            func position(_ item: DriveItem) -> Int {
                if let known = byID[item.id] {
                    if tracks[known] == item { return known }
                    if let existing = overflow?[item] { return existing }
                    let idx = tracks.count
                    tracks.append(item)
                    if overflow == nil { overflow = [:] }
                    overflow?[item] = idx
                    return idx
                }
                let idx = tracks.count
                byID[item.id] = idx
                tracks.append(item)
                return idx
            }
            self.id = id
            let mappedQueue = queue.map(position)
            self.queue = mappedQueue
            self.original = original.map { $0.map(position) } ?? mappedQueue
            self.tracks = tracks
        }

        /// nil = arquivo corrompido (aponta para uma faixa que não existe).
        func items(_ positions: [Int]) -> [DriveItem]? {
            guard positions.allSatisfy(tracks.indices.contains) else { return nil }
            return positions.map { tracks[$0] }
        }
    }

    /// Fila que já está no arquivo (ou a caminho dele).
    private struct SavedQueue {
        let id: String
        let items: [DriveItem]
        let original: [DriveItem]
        let window: Range<Int>
    }

    /// Uma só para o app: as gravações saem na ordem, e quem lê espera a última terminar.
    private nonisolated static let writer = DispatchQueue(label: "octo.playback-session", qos: .utility)

    private let defaults: UserDefaults
    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var saved: SavedQueue?

    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        let folder = directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        fileURL = folder.appendingPathComponent("PlaybackQueue.json")
    }

    func save(_ playback: PlaybackQueue, current: DriveItem, time: Double) {
        let queue = queueToKeep(for: playback)
        let position = Position(
            queueID: queue.id,
            track: current,
            index: playback.currentIndex - queue.window.lowerBound,
            time: time,
            shuffled: playback.isShuffled
        )
        do {
            defaults.set(try encoder.encode(position), forKey: Self.key)
        } catch {
            Logger.storage.error("Falha ao gravar a posição do player: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Espera a fila chegar ao disco. Para a ida ao segundo plano, quando o iOS pode suspender o app.
    func flush() {
        Self.writer.sync {}
    }

    /// Sessão salva válida, ou nil (nenhuma, ilegível ou com índice fora da fila).
    func load() -> PlaybackSession? {
        flush()
        guard let data = defaults.data(forKey: Self.key),
              let position = try? decoder.decode(Position.self, from: data) else { return loadLegacy() }

        let track = position.track
        guard let fileData = try? Data(contentsOf: fileURL),
              let file = try? decoder.decode(QueueFile.self, from: fileData),
              file.id == position.queueID,
              let items = file.items(file.queue),
              let original = file.queue == file.original ? items : file.items(file.original),
              let index = Self.index(of: track, in: items, expected: position.index) else {
            return PlaybackSession(
                queue: [track], originalQueue: [track], index: 0, time: position.time, shuffled: position.shuffled
            )
        }
        // O que acabou de ser lido não precisa ser gravado de novo na primeira pausa.
        saved = SavedQueue(id: file.id, items: items, original: original, window: items.indices)
        return PlaybackSession(
            queue: items, originalQueue: original, index: index, time: position.time, shuffled: position.shuffled
        )
    }

    // MARK: - Fila

    /// A fila já gravada, se ainda serve; senão manda gravar a atual em segundo plano.
    private func queueToKeep(for playback: PlaybackQueue) -> SavedQueue {
        // Sem mudança, as listas são a mesma na memória e a comparação é imediata.
        if let saved, playback.sessionWindowStillFits(saved.window),
           saved.items == playback.items, saved.original == playback.original {
            return saved
        }
        let window = playback.sessionWindow
        let queue = SavedQueue(
            id: UUID().uuidString, items: playback.items, original: playback.original, window: window
        )
        saved = queue
        write(queue)
        return queue
    }

    private func write(_ queue: SavedQueue) {
        let slice = Array(queue.items[queue.window])
        let originalIsSame = queue.original.count > PlaybackQueue.sessionLimit
            || PlaybackQueue.hasSameStorage(queue.items, queue.original)
        let original: [DriveItem]? = originalIsSame ? nil : queue.original
        let id = queue.id, url = fileURL, defaults = defaults
        Self.writer.async { [weak self] in
            do {
                let data = try JSONEncoder().encode(QueueFile(id: id, queue: slice, original: original))
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try data.write(to: url, options: .atomic)
                defaults.removeObject(forKey: Self.legacyKey)
            } catch {
                Logger.storage.error("Falha ao gravar a fila do player: \(error.localizedDescription, privacy: .public)")
                // Disco cheio, por exemplo: a próxima pausa tenta de novo.
                Task { @MainActor [weak self] in self?.forget(id) }
            }
        }
    }

    private func forget(_ id: String) {
        if saved?.id == id { saved = nil }
    }

    /// Durante um carregamento, índice e faixa podem divergir por um instante: vale a faixa.
    private static func index(of track: DriveItem, in items: [DriveItem], expected: Int) -> Int? {
        if items.indices.contains(expected), items[expected].id == track.id { return expected }
        return items.firstIndex { $0.id == track.id }
    }

    private func loadLegacy() -> PlaybackSession? {
        guard let data = defaults.data(forKey: Self.legacyKey),
              let session = try? decoder.decode(PlaybackSession.self, from: data),
              session.currentTrack != nil else { return nil }
        return session
    }
}
