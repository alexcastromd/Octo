import SwiftUI
import UIKit

// Abertura dos players de tela cheia estilo Apple Music: o fundo (lista de músicas / álbum)
// permanece parado em escala normal enquanto um cartão cresce de verdade (largura e altura, sem
// `scaleEffect`) a partir do mini player até preencher a tela. A capa voa sozinha da miniatura do
// mini player até a capa grande, como no app Música, em vez de o player inteiro aparecer reduzido.
// Puxar para baixo desliza o cartão inteiro com o dedo; só ao soltar ele volta ou se recolhe no
// mini player, continuando na velocidade do dedo.

/// Qual player de tela cheia está aberto. Os três saem do mesmo mini player.
enum FullPlayerKind: String, Identifiable, Equatable {
    case nowPlaying, stems, surround714
    var id: String { rawValue }
}

extension EnvironmentValues {
    /// Fecha o player de tela cheia (encolhe de volta para o mini player). O grabber usa isso.
    @Entry var closeFullPlayer: (() -> Void)? = nil
    /// A capa voadora está no lugar da miniatura do mini player: a real fica escondida para não duplicar.
    @Entry var playerHidesMiniArtwork: Bool = false
    /// A capa voadora está no lugar da capa grande: a real fica escondida até o cartão parar.
    @Entry var playerHidesFullArtwork: Bool = false
}

enum PlayerExpandMotion {
    /// Mola de abrir e fechar: fluida e firme, sem sobra excessiva, como no app Música.
    static let model = Spring(response: 0.42, dampingRatio: 0.88)
    static let spring = Animation.spring(model)

    /// Mesma mola, mas partindo da velocidade do dedo (normalizada pela distância que falta),
    /// para soltar com força não dar um "freio" antes de a animação seguir.
    static func spring(initialVelocity: Double) -> Animation {
        .interpolatingSpring(model, initialVelocity: initialVelocity)
    }
}

/// Onde estão a miniatura do mini player e a capa grande, para a capa voadora ligar uma à outra.
/// Os próprios players informam (por `onGeometryChange`); só a capa voadora lê.
@Observable
final class PlayerHeroModel {
    /// Miniatura do mini player, em coordenadas globais.
    var miniArtwork: CGRect = .zero
    var miniImage: UIImage?
    /// Quadrado da capa grande, no espaço do conteúdo do player (`PlayerHeroModel.contentSpace`).
    var fullSquare: CGRect = .zero
    var fullImage: UIImage?
    /// A capa grande encolhe a 90% com a música pausada; a voadora pousa no mesmo tamanho.
    var fullArtworkScale: CGFloat = 1
    /// Falso quando o player abre num painel (ex.: Stems) em vez da capa: a voadora só se dissolve.
    var fullShowsArtwork = true

    /// Espaço de coordenadas do conteúdo do player, que não muda com o deslocamento do cartão.
    static let contentSpace = "octo.fullPlayer.content"
}

/// Raio dos cantos da tela do aparelho: o cartão chega à tela cheia com esse raio, então
/// passar para canto reto ao parar é invisível (antes saltava de 44 pt para 0).
enum DisplayCorner {
    @MainActor static let radius: CGFloat = {
        let key = "_displayCornerRadius"
        let screen = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first
        // Chave interna do UIKit: só é lida se existir, senão usa um valor próximo dos iPhones atuais.
        if let screen, screen.responds(to: NSSelectorFromString(key)),
           let value = screen.value(forKey: key) as? CGFloat, value > 0 {
            return value
        }
        return 50
    }()
}

/// Geometria comum ao cartão e à capa voadora.
private enum PlayerCardGeometry {
    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    static func lerp(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(
            x: lerp(a.minX, b.minX, t),
            y: lerp(a.minY, b.minY, t),
            width: lerp(a.width, b.width, t),
            height: lerp(a.height, b.height, t)
        )
    }

    /// Retângulo do cartão: do mini player (0) à tela cheia (1), deslocado pelo arrasto.
    static func card(progress p: CGFloat, dragOffset: CGFloat, source: CGRect, size: CGSize, reduceMotion: Bool) -> CGRect {
        let full = CGRect(origin: .zero, size: size)
        let base = reduceMotion ? full : lerp(source, full, p)
        return base.offsetBy(dx: 0, dy: dragOffset)
    }

    /// Onde o conteúdo do player fica: centrado no cartão na horizontal e preso ao topo dele.
    static func contentOffset(card: CGRect, size: CGSize) -> CGSize {
        CGSize(width: card.midX - size.width / 2, height: card.minY)
    }
}

/// Camada do player aberto. `progress` vai de 0 (exatamente sobre o mini player) a 1 (tela cheia);
/// `dragOffset` é quanto o dedo puxou o cartão para baixo.
struct ExpandingPlayerOverlay<Content: View>: View {
    let progress: CGFloat
    let dragOffset: CGFloat
    /// Posição e tamanho do mini player em coordenadas globais (zero se ainda não foi medido).
    let miniFrame: CGRect
    /// Capa voadora visível (durante a animação e o arrasto); parado, a capa real assume.
    let showsFlyingArtwork: Bool
    let reduceMotion: Bool
    let onDragBegan: () -> Void
    let onDrag: (_ translation: CGFloat) -> Void
    let onDragEnded: (_ close: Bool, _ velocity: CGFloat) -> Void
    @ViewBuilder let content: () -> Content

    @Environment(PlayerHeroModel.self) private var hero

    var body: some View {
        // O GeometryReader externo mede as áreas seguras reais (Dynamic Island / barra inicial)
        // antes do `.ignoresSafeArea()` do interno, para o fundo preencher de borda a borda
        // enquanto grabber e barra inferior respeitam as margens do aparelho.
        GeometryReader { safeGeo in
            let safeInsets = safeGeo.safeAreaInsets
            GeometryReader { fullGeo in
                let size = fullGeo.size
                let container = fullGeo.frame(in: .global)
                let source = sourceRect(in: container, size: size)
                // Distância que o topo percorre até o mini player: base do limite para fechar.
                let travel = max(source.minY, 200)

                ZStack(alignment: .topLeading) {
                    // Véu bem sutil — a tela de trás continua normal e parada.
                    Color.black
                        .opacity(Double(min(max(progress, 0), 1)) * 0.22)
                        .allowsHitTesting(false)

                    content()
                        .safeAreaPadding(.top, safeInsets.top)
                        .safeAreaPadding(.bottom, safeInsets.bottom)
                        .frame(width: size.width, height: size.height)
                        .coordinateSpace(.named(PlayerHeroModel.contentSpace))
                        .modifier(PlayerCardEffect(
                            progress: progress,
                            dragOffset: dragOffset,
                            source: source,
                            size: size,
                            reduceMotion: reduceMotion
                        ))
                        .gesture(
                            PlayerDismissPan(
                                onBegan: onDragBegan,
                                onChanged: onDrag,
                                onEnded: { translation, velocity in
                                    // Soltar com força fecha mesmo perto do topo; devagar, só passando de 1/4.
                                    let projected = translation + velocity * 0.2
                                    onDragEnded(projected > max(120, travel * 0.25), velocity)
                                }
                            )
                        )

                    if showsFlyingArtwork {
                        FlyingArtwork(
                            progress: progress,
                            dragOffset: dragOffset,
                            hero: hero,
                            source: source,
                            containerOrigin: container.origin,
                            size: size,
                            safeTop: safeInsets.top
                        )
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
            }
            .ignoresSafeArea()
        }
    }

    private func sourceRect(in container: CGRect, size: CGSize) -> CGRect {
        guard miniFrame.width > 1, miniFrame.height > 1 else {
            // Mini player ainda não medido (ex.: aberto direto pelo Estúdio sem nada tocando antes).
            return CGRect(x: 16, y: size.height - 140, width: size.width - 32, height: 52)
        }
        return miniFrame.offsetBy(dx: -container.minX, dy: -container.minY)
    }
}

/// Cartão que cresce do retângulo do mini player até a tela cheia, mudando largura e altura de
/// verdade: textos e botões ficam sempre no tamanho real (antes o player inteiro aparecia reduzido).
/// Animável: a mola anima `progress` e `dragOffset`, e o resto deriva deles a cada quadro.
private struct PlayerCardEffect: ViewModifier, Animatable {
    var progress: CGFloat
    var dragOffset: CGFloat
    let source: CGRect
    let size: CGSize
    let reduceMotion: Bool

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, dragOffset) }
        set { progress = newValue.first; dragOffset = newValue.second }
    }

    func body(content: Content) -> some View {
        let p = min(max(progress, 0), 1)
        let card = PlayerCardGeometry.card(
            progress: p, dragOffset: dragOffset, source: source, size: size, reduceMotion: reduceMotion
        )
        let offset = PlayerCardGeometry.contentOffset(card: card, size: size)
        // Parado em tela cheia: canto reto. Em movimento: da pílula do mini player ao raio da tela.
        let settled = p >= 0.999 && dragOffset < 0.5
        let radius: CGFloat = settled ? 0 : (reduceMotion
            ? DisplayCorner.radius
            : PlayerCardGeometry.lerp(source.height / 2, DisplayCorner.radius, p))
        let shape = PlayerCardShape(rect: card, radius: radius)

        ZStack(alignment: .topLeading) {
            // O cartão nasce translúcido da pílula do mini player, como no app Música, sem piscar vazio.
            Rectangle()
                .fill(.bar)
                .opacity(Double(reduceMotion ? p : min(p * 8, 1)))

            content
                // O conteúdo entra logo no começo e some só no fim do fechar.
                .opacity(Double(reduceMotion ? p : min(max((p - 0.04) / 0.34, 0), 1)))
                .offset(offset)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(shape)
        .contentShape(shape)
    }
}

/// Retângulo arredondado num lugar qualquer da camada (o cartão muda de posição e tamanho).
private struct PlayerCardShape: Shape {
    let rect: CGRect
    let radius: CGFloat

    func path(in _: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: min(radius, rect.height / 2, rect.width / 2), style: .continuous)
    }
}

/// A capa que voa da miniatura do mini player até a capa grande (e volta ao fechar).
/// Fica por cima do cartão enquanto ele se move; as duas capas reais ficam escondidas nesse tempo.
private struct FlyingArtwork: View, Animatable {
    var progress: CGFloat
    var dragOffset: CGFloat
    let hero: PlayerHeroModel
    let source: CGRect
    let containerOrigin: CGPoint
    let size: CGSize
    let safeTop: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, dragOffset) }
        set { progress = newValue.first; dragOffset = newValue.second }
    }

    var body: some View {
        let p = min(max(progress, 0), 1)

        // Ponto de partida: a miniatura real; sem medida, o lugar dela na pílula.
        let mini = hero.miniArtwork.width > 1
            ? hero.miniArtwork.offsetBy(dx: -containerOrigin.x, dy: -containerOrigin.y)
            : CGRect(x: source.minX + 10, y: source.midY - 16, width: 32, height: 32)

        // Chegada: o quadrado da capa grande (com a escala de pausado), acompanhando o conteúdo.
        let square = hero.fullSquare.width > 1
            ? hero.fullSquare
            : CGRect(x: 22, y: safeTop + 40, width: size.width - 44, height: size.width - 44)
        let scale = hero.fullArtworkScale
        let full = square.insetBy(dx: square.width * (1 - scale) / 2, dy: square.height * (1 - scale) / 2)
        let card = PlayerCardGeometry.card(
            progress: p, dragOffset: dragOffset, source: source, size: size, reduceMotion: false
        )
        let offset = PlayerCardGeometry.contentOffset(card: card, size: size)
        let target = full.offsetBy(dx: offset.width, dy: offset.height)

        let rect = PlayerCardGeometry.lerp(mini, target, p)
        let radius = PlayerCardGeometry.lerp(7, 14 * scale, p)
        let playing = scale >= 0.999
        // Painel aberto no lugar da capa (Stems): a voadora se dissolve no caminho.
        let opacity = hero.fullShowsArtwork ? 1 : 1 - min(max((p - 0.1) / 0.3, 0), 1)

        ArtworkView(image: hero.fullImage ?? hero.miniImage, cornerRadius: radius)
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .shadow(
                color: .black.opacity(Double(p) * (playing ? 0.45 : 0.22)),
                radius: PlayerCardGeometry.lerp(0, playing ? 32 : 12, p),
                y: PlayerCardGeometry.lerp(0, playing ? 16 : 6, p)
            )
            .opacity(Double(opacity))
            .position(x: rect.midX, y: rect.midY)
    }
}

/// Puxar para baixo para fechar. Usa gesto do UIKit (e não `DragGesture`) para conviver bem
/// com listas roladas dentro do player (como os grupos de Stems): puxar para baixo numa lista
/// já rolada rola de volta em vez de fechar o player.
private struct PlayerDismissPan: UIGestureRecognizerRepresentable {
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = max(recognizer.translation(in: recognizer.view).y, 0)
        switch recognizer.state {
        case .began:
            onBegan()
            onChanged(translation)
        case .changed:
            onChanged(translation)
        case .ended, .cancelled, .failed:
            onEnded(translation, recognizer.velocity(in: recognizer.view).y)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            // Só para baixo e mais vertical que horizontal (para não brigar com o scrub da barra de progresso).
            let velocity = pan.velocity(in: view)
            guard velocity.y > 0, velocity.y > abs(velocity.x) else { return false }

            var hit = view.hitTest(pan.location(in: view), with: nil)
            while let current = hit, current !== view {
                if let scroll = current as? UIScrollView,
                   scroll.isScrollEnabled,
                   scroll.contentSize.height > scroll.bounds.height + 1,
                   scroll.contentOffset.y > -scroll.adjustedContentInset.top + 1 {
                    return false
                }
                hit = current.superview
            }
            return true
        }
    }
}
