import os
import UIKit
import WidgetKit

/// Deixa pronto o que o widget mostra e pede para ele se redesenhar, só quando algo mudou.
@MainActor
final class WidgetBridge {
    static let shared = WidgetBridge()

    private var snapshot: WidgetSnapshot
    private var artwork: UIImage?
    private var coverTask: Task<Void, Never>?
    /// Uma gravação por vez, na ordem.
    private let writer = DispatchQueue(label: "octo.widget", qos: .utility)

    private init() {
        // A música da última vez continua aparecendo até outra tocar.
        snapshot = WidgetSnapshot.load() ?? WidgetSnapshot()
    }

    func update(playlists: [Playlist]) {
        let buttons = playlists.map { WidgetSnapshot.Button(id: $0.id, name: $0.name) }
        guard buttons != snapshot.playlists else { return }
        snapshot.playlists = buttons
        publish()
    }

    /// Chamado a cada atualização da tela bloqueada (pausa, avanço…): quase sempre é a mesma música.
    func update(title: String, artist: String, artwork: UIImage?) {
        // Sem a pasta compartilhada não há a quem avisar.
        guard SharedFolder.url != nil else { return }
        let isSameTrack = title == snapshot.title && artist == snapshot.artist
        guard !isSameTrack || artwork !== self.artwork else { return }
        self.artwork = artwork
        coverTask?.cancel()
        if !isSameTrack {
            snapshot.title = title
            snapshot.artist = artist
        }
        guard let artwork else {
            snapshot.cover = nil
            publish()
            return
        }
        coverTask = Task {
            let data = await Self.cover(from: artwork)
            guard !Task.isCancelled else { return }
            snapshot.cover = data
            publish()
        }
    }

    /// Pequena: o widget tem pouca memória, e a capa ocupa menos de 50 pontos nele.
    private nonisolated static func cover(from image: UIImage) async -> Data? {
        let side: CGFloat = 180
        let scale = side / max(image.size.width, image.size.height, 1)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return await image.byPreparingThumbnail(ofSize: size)?.jpegData(compressionQuality: 0.8)
    }

    private func publish() {
        let current = snapshot
        writer.async {
            do {
                try current.save()
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.widgetKind)
            } catch {
                Logger.storage.error("Falha ao gravar os dados do widget: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
