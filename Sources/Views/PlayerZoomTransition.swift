import SwiftUI

/// Qual player de tela cheia está aberto. Os três saem do mesmo mini player.
enum FullPlayerKind: String, Identifiable {
    case nowPlaying, stems, surround714
    var id: String { rawValue }
}

/// Os três players dividem o mesmo id: só existe um mini player na tela por vez.
private let playerZoomID = "player"

extension View {
    /// Marca o mini player como origem do zoom: o player abre crescendo dele e, ao fechar,
    /// encolhe de volta para ele.
    func playerZoomSource(_ namespace: Namespace.ID) -> some View {
        matchedTransitionSource(id: playerZoomID, in: namespace) { source in
            source.clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    /// Transição de zoom nativa do iOS saindo do mini player, com puxar para baixo para fechar.
    func playerZoomCover(_ namespace: Namespace.ID) -> some View {
        navigationTransition(.zoom(sourceID: playerZoomID, in: namespace))
    }
}
