import SwiftUI
import UIKit

/// Fundo das páginas de álbum (Biblioteca e Estúdio): a capa desfocada atrás do cabeçalho, no mesmo
/// estilo do fundo leve do player, sumindo no fundo do sistema antes da lista de músicas.
///
/// A cor sobe junto com o cabeçalho ao rolar. Parada no topo, os títulos das músicas (pretos no modo
/// claro) passariam por cima dela e não daria para ler.
@MainActor
@Observable
final class AlbumPageBackdrop {
    private(set) var image: UIImage?
    /// Fim do cabeçalho na tela. Só o fundo observa: muda a cada quadro da rolagem.
    ///
    /// Medido na tela inteira (`.global`), como o fundo. Num espaço com nome, o cabeçalho (dentro da
    /// lista) e o fundo (fora da área segura) partiam de origens diferentes: a altura da barra era
    /// somada duas vezes e a cor descia até a segunda música.
    private(set) var headerBottom: CGFloat = 576
    /// A barra de navegação está sobre a cor (e não sobre a lista). Muda só ao cruzar o limite.
    private(set) var isUnderBar = true

    @ObservationIgnored private var filename: String?
    @ObservationIgnored private var measured: CGFloat = 576
    @ObservationIgnored private var isHeaderVisible = true

    /// Cor do texto e do vidro do cabeçalho: claros sobre a cor da capa.
    func headerScheme(_ system: ColorScheme) -> ColorScheme { image == nil ? system : .dark }

    func load(_ filename: String?, from offline: OfflineManager) async {
        if self.filename != filename { image = nil }
        self.filename = filename
        if let ready = offline.cachedBackdropImage(for: filename) {
            image = ready
            return
        }
        let loaded = await offline.loadBackdropImage(for: filename)
        guard !Task.isCancelled, self.filename == filename else { return }
        image = loaded
    }

    func headerMoved(to bottom: CGFloat) {
        measured = bottom
        refresh()
    }

    /// A lista descarta o cabeçalho quando ele sai da tela, e a última posição medida ficaria valendo.
    func headerVisible(_ isVisible: Bool) {
        isHeaderVisible = isVisible
        refresh()
    }

    private func refresh() {
        let bottom = isHeaderVisible ? measured : -200
        if headerBottom != bottom { headerBottom = bottom }
        let underBar = bottom > 150
        if isUnderBar != underBar { isUnderBar = underBar }
    }
}

/// Desenha a capa desfocada até o fim do cabeçalho. View à parte para só ela ser refeita ao rolar.
private struct AlbumPageBackground: View {
    let backdrop: AlbumPageBackdrop

    var body: some View {
        ZStack(alignment: .top) {
            Color(.systemBackground)

            if let image = backdrop.image {
                GeometryReader { geo in
                    let top = geo.frame(in: .global).minY
                    // Firme até os botões; some no espaço entre eles e a primeira música.
                    let height = max(backdrop.headerBottom - top + 10, 0)
                    let fade = min(66 / max(height, 1), 1)
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: height)
                        .clipped()
                        .mask {
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black, location: 1 - fade),
                                    .init(color: .black.opacity(0.84), location: 1 - fade * 0.75),
                                    .init(color: .black.opacity(0.5), location: 1 - fade * 0.5),
                                    .init(color: .black.opacity(0.16), location: 1 - fade * 0.25),
                                    .init(color: .clear, location: 1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: backdrop.image == nil)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension View {
    /// Cabeçalho do álbum (capa, nome e botões): informa até onde a cor vai.
    func albumPageHeader(_ backdrop: AlbumPageBackdrop, scheme: ColorScheme) -> some View {
        environment(\.colorScheme, backdrop.headerScheme(scheme))
            .onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .global).maxY
            } action: { backdrop.headerMoved(to: $0) }
            .onAppear { backdrop.headerVisible(true) }
            .onDisappear { backdrop.headerVisible(false) }
    }

    /// Lista da página do álbum.
    func albumPageBackground(
        _ backdrop: AlbumPageBackdrop,
        filename: String?,
        offline: OfflineManager
    ) -> some View {
        background { AlbumPageBackground(backdrop: backdrop) }
            // Hora, bateria e botões de cima claros só enquanto a cor está atrás deles.
            .toolbarColorScheme(backdrop.image != nil && backdrop.isUnderBar ? .dark : nil, for: .navigationBar)
            .task(id: filename) { await backdrop.load(filename, from: offline) }
    }
}
