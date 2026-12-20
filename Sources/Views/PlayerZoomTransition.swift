import SwiftUI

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

    /// Vai no `NavigationStack` da `fullScreenCover` do player: transição de zoom do sistema,
    /// a mesma do app Música, que já traz o puxar para baixo para fechar (com a física e o
    /// cancelamento do próprio iOS).
    func playerZoomCover(_ namespace: Namespace.ID) -> some View {
        navigationTransition(.zoom(sourceID: playerZoomID, in: namespace))
    }
}
