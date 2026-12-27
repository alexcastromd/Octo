import SwiftUI
import UIKit

/// Fundo das páginas de álbum (Biblioteca e Estúdio). Dois visuais, escolhidos em Ajustes:
/// - padrão: a cor da capa cheia no topo, sumindo aos poucos atrás da capa até o fundo do sistema,
///   onde ficam o nome do álbum e a lista;
/// - "Capa do álbum até a borda": a capa na largura toda, dissolvida na cor dela, que cobre a página.
///
/// A cor é lisa, e não a capa desfocada: letreiros brancos da capa viravam uma mancha cinza no topo.
@MainActor
@Observable
final class AlbumPageBackdrop {
    /// Ajustes → "Capa do álbum até a borda".
    static let edgeCoverKey = "album.edgeCover"
    /// Barra de status + barra de navegação.
    static let barHeight: CGFloat = 116

    private(set) var tint: UIColor?
    /// Cabeçalho na tela inteira (`.global`, como o fundo). Só o fundo observa: muda a cada quadro da
    /// rolagem. nil = fora da tela.
    private(set) var header: CGRect?
    /// O topo da tela está sobre a cor (e não sobre a lista). Muda só ao cruzar o limite.
    private(set) var isColorUnderBar = true
    /// Os botões do cabeçalho já subiram para trás da barra: voltar e editar aparecem nela.
    private(set) var isHeaderAway = false

    /// Largura da página, medida pelo fundo. Começa com a de um iPhone comum; muda uma vez só.
    private(set) var pageWidth: CGFloat = 402

    @ObservationIgnored private var filename: String?
    @ObservationIgnored private var measured: CGRect?
    @ObservationIgnored private var isHeaderVisible = true

    /// Capa do visual padrão, logo abaixo da hora (a barra de cima fica sem botões).
    static func coverSide(pageWidth: CGFloat) -> CGFloat { min(pageWidth - 72, 420) }

    /// Distância do topo da tela até a capa do visual padrão.
    static var coverTop: CGFloat {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        return (windows.first?.safeAreaInsets.top ?? 59) + 10
    }

    /// Do começo da capa até pouco depois do começo do nome.
    static func fadeLength(pageWidth: CGFloat) -> CGFloat { coverSide(pageWidth: pageWidth) + 70 }

    /// Lado da capa até a borda (no iPad ela não toma a tela inteira).
    static func edgeCoverHeight(pageWidth: CGFloat) -> CGFloat { min(pageWidth, 520) }

    /// Parte da capa que passa por trás do título, já quase toda dissolvida.
    static func edgeCoverOverlap(pageWidth: CGFloat) -> CGFloat { edgeCoverHeight(pageWidth: pageWidth) * 0.1 }

    func load(_ filename: String?, from offline: OfflineManager) async {
        if self.filename != filename { tint = nil }
        self.filename = filename
        if let ready = offline.cachedAlbumTint(for: filename) {
            tint = ready
            return
        }
        let loaded = await offline.loadAlbumTint(for: filename)
        guard !Task.isCancelled, self.filename == filename else { return }
        tint = loaded
    }

    func pageResized(to width: CGFloat) {
        if width > 0, pageWidth != width { pageWidth = width }
    }

    func headerMoved(to frame: CGRect) {
        measured = frame
        refresh()
    }

    /// A lista descarta o cabeçalho quando ele sai da tela, e a última posição medida ficaria valendo.
    func headerVisible(_ isVisible: Bool) {
        isHeaderVisible = isVisible
        refresh()
    }

    private func refresh() {
        let current = isHeaderVisible ? measured : nil
        if header != current { header = current }
        let frame = measured ?? .zero
        // Até o meio do degradê passar pela hora e pela bateria.
        let underBar = isHeaderVisible && frame.minY + Self.coverSide(pageWidth: pageWidth) * 0.5 > 0
        if isColorUnderBar != underBar { isColorUnderBar = underBar }
        // 80 pt = botões do cabeçalho mais o espaço embaixo deles.
        let away = !isHeaderVisible || (measured != nil && frame.maxY - 80 < Self.barHeight)
        if isHeaderAway != away { isHeaderAway = away }
    }
}

/// View à parte para só ela ser refeita ao rolar.
private struct AlbumPageBackground: View {
    let backdrop: AlbumPageBackdrop
    let filename: String?
    let isEdge: Bool

    var body: some View {
        ZStack(alignment: .top) {
            if isEdge {
                ArtworkTint.panelColor(backdrop.tint) ?? Color(white: 0.12)
                edgeCover
            } else {
                Color(.systemBackground)
                if let tint = backdrop.tint {
                    wash(tint).transition(.opacity)
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: backdrop.tint == nil)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { backdrop.pageResized(to: $0) }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// Máscara do fundo: opaca até o trecho final, que some numa curva suave nas duas pontas.
    ///
    /// Um degradê só, e não uma cor lisa em cima de um degradê: a emenda dos dois caía entre dois pixels
    /// na animação de zoom e aparecia como uma linha fina na borda de cima da capa.
    private static func fadeOut(height: CGFloat, fadeLength: CGFloat) -> LinearGradient {
        let start = solidPart(height: height, fadeLength: fadeLength)
        let stops = (0...10).map { step -> Gradient.Stop in
            let t = Double(step) / 10
            return Gradient.Stop(color: .black.opacity(1 - t * t * (3 - 2 * t)), location: start + (1 - start) * t)
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }

    /// Fração da altura antes de o degradê começar.
    private static func solidPart(height: CGFloat, fadeLength: CGFloat) -> CGFloat {
        height > 0 ? max(0, 1 - fadeLength / height) : 0
    }

    /// Cor cheia no topo, sumindo atrás da capa: o nome do álbum já fica sobre o fundo do sistema.
    /// (Transparente pelo cabeçalho todo, qualquer cor virava tom pastel no modo claro.)
    private func wash(_ tint: UIColor) -> some View {
        GeometryReader { geo in
            if let header = backdrop.header {
                let fadeLength = AlbumPageBackdrop.fadeLength(pageWidth: geo.size.width)
                let coverTop = AlbumPageBackdrop.coverTop
                let bottom = header.minY - geo.frame(in: .global).minY + coverTop + fadeLength
                // Sobe junto com o cabeçalho; puxando a lista para baixo, a cor cheia acompanha até o topo.
                let height = max(bottom, coverTop + fadeLength)
                LinearGradient(
                    stops: [
                        .init(color: Color(uiColor: tint), location: Self.solidPart(height: height, fadeLength: fadeLength)),
                        .init(color: ArtworkTint.washColor(tint), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .mask { Self.fadeOut(height: height, fadeLength: fadeLength) }
                .frame(height: height)
                .offset(y: min(bottom - height, 0))
            }
        }
    }

    private var edgeCover: some View {
        GeometryReader { geo in
            if let header = backdrop.header {
                let side = AlbumPageBackdrop.edgeCoverHeight(pageWidth: geo.size.width)
                let top = header.minY - geo.frame(in: .global).minY
                let bottom = top + AlbumEdgeCoverSpace.height(pageWidth: geo.size.width)
                    + AlbumPageBackdrop.edgeCoverOverlap(pageWidth: geo.size.width)
                // Puxando a lista para baixo a capa cresce, em vez de descolar do topo.
                let height = max(bottom, side)
                ArtworkView(filename: filename, size: .full, cornerRadius: 0, symbolName: "square.stack.fill")
                    .frame(width: geo.size.width, height: height)
                    // Hora e bateria legíveis também sobre capas claras.
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: AlbumPageBackdrop.barHeight)
                    }
                    .mask { Self.fadeOut(height: height, fadeLength: side * 0.5) }
                    .offset(y: min(bottom - side, 0))
            }
        }
    }
}

/// Capa no cabeçalho do álbum. Com a capa até a borda, ela é desenhada no fundo e aqui fica só o lugar.
struct AlbumHeaderCover: View {
    let backdrop: AlbumPageBackdrop
    let filename: String?
    /// Playlist: quatro capas diferentes viram um mosaico no visual padrão.
    var mosaic: [String] = []
    /// "Editar" aberto: a barra de cima volta a ter botões, e a capa desce para eles.
    var isSelecting = false
    @AppStorage(AlbumPageBackdrop.edgeCoverKey) private var edgeCover = false

    var body: some View {
        if edgeCover, filename?.isEmpty == false {
            AlbumEdgeCoverSpace(pageWidth: backdrop.pageWidth)
        } else {
            let side = AlbumPageBackdrop.coverSide(pageWidth: backdrop.pageWidth)
            Group {
                if mosaic.count >= 4 {
                    PlaylistCover(filenames: mosaic, size: .medium, cornerRadius: 12)
                } else {
                    ArtworkView(filename: filename, size: .full, cornerRadius: 12, symbolName: "square.stack.fill")
                }
            }
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.22), radius: 20, y: 10)
                .padding(.top, AlbumPageBackdrop.coverTop + (isSelecting ? 48 : 0))
        }
    }
}

private struct AlbumEdgeCoverSpace: View {
    let pageWidth: CGFloat

    var body: some View {
        Color.clear
            .frame(height: Self.height(pageWidth: pageWidth))
            .frame(maxWidth: .infinity)
    }

    static func height(pageWidth: CGFloat) -> CGFloat {
        AlbumPageBackdrop.edgeCoverHeight(pageWidth: pageWidth)
            - AlbumPageBackdrop.edgeCoverOverlap(pageWidth: pageWidth)
    }
}

private struct AlbumPageBackgroundModifier: ViewModifier {
    let backdrop: AlbumPageBackdrop
    let filename: String?
    let offline: OfflineManager
    @AppStorage(AlbumPageBackdrop.edgeCoverKey) private var edgeCover = false
    @Environment(\.colorScheme) private var system

    /// Hora, bateria e botões de cima legíveis enquanto a cor da capa está atrás deles.
    private var barScheme: ColorScheme? {
        guard let tint = backdrop.tint, backdrop.isColorUnderBar else { return nil }
        return ArtworkTint.textScheme(over: tint)
    }

    func body(content: Content) -> some View {
        // Sem capa não há o que levar até a borda.
        let isEdge = edgeCover && filename?.isEmpty == false
        content
            // Começa no topo da tela: a barra de cima fica sem botões enquanto o cabeçalho está à vista.
            .ignoresSafeArea(.container, edges: .top)
            // A cor cobre a página toda: textos claros também na lista e na barra de cima.
            .environment(\.colorScheme, isEdge ? .dark : system)
            .background { AlbumPageBackground(backdrop: backdrop, filename: filename, isEdge: isEdge) }
            .toolbarColorScheme(isEdge ? .dark : barScheme, for: .navigationBar)
            .task(id: filename) { await backdrop.load(filename, from: offline) }
    }
}

extension View {
    /// Cabeçalho do álbum (capa, nome e botões): informa onde está, para o fundo acompanhar.
    func albumPageHeader(_ backdrop: AlbumPageBackdrop) -> some View {
        onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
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
        modifier(AlbumPageBackgroundModifier(backdrop: backdrop, filename: filename, offline: offline))
    }
}
