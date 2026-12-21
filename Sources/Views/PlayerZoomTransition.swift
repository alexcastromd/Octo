import SwiftUI

/// Qual player de tela cheia está aberto. Os três saem do mesmo mini player.
enum FullPlayerKind: String, Identifiable {
    case nowPlaying, stems, surround714
    var id: String { rawValue }
}

/// Os três players dividem o mesmo id: só existe um mini player na tela por vez.
private let playerZoomID = "player"

extension View {
    /// Marca o mini player como origem do zoom: ocupa toda a cápsula de vidro do acessório
    /// com fundo transparente e raio de cápsula, para o player expandir direto dela sem contrair antes.
    func playerZoomSource(_ namespace: Namespace.ID) -> some View {
        matchedTransitionSource(id: playerZoomID, in: namespace) { source in
            source
                .background(.clear)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
    }

    /// Transição de zoom nativa do iOS saindo do mini player, com puxar para baixo para fechar.
    func playerZoomCover(_ namespace: Namespace.ID) -> some View {
        navigationTransition(.zoom(sourceID: playerZoomID, in: namespace))
    }
}
