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
    /// encolhe de volta para ele (sem clipShape manual, para o acessório de vidro do iOS 26 coordenar a cápsula).
    func playerZoomSource(_ namespace: Namespace.ID) -> some View {
        matchedTransitionSource(id: playerZoomID, in: namespace)
    }

    /// Transição de zoom nativa do iOS saindo do mini player, com puxar para baixo para fechar.
    func playerZoomCover(_ namespace: Namespace.ID) -> some View {
        navigationTransition(.zoom(sourceID: playerZoomID, in: namespace))
    }
}
