import SwiftUI
import UIKit

// Abertura dos players de tela cheia estilo Apple Music: o fundo (lista de músicas / álbum)
// permanece parado em escala normal enquanto o mini player se expande direto da sua posição
// e largura reais até preencher 100% da tela, sem zoom out da tela de trás e sem contrair antes.
// Puxar para baixo segue o dedo desde o primeiro quadro (inclusive no meio da animação).

/// Qual player de tela cheia está aberto. Os três saem do mesmo mini player.
enum FullPlayerKind: String, Identifiable, Equatable {
    case nowPlaying, stems, surround714
    var id: String { rawValue }
}

extension EnvironmentValues {
    /// Fecha o player de tela cheia (encolhe de volta para o mini player). O grabber usa isso.
    @Entry var closeFullPlayer: (() -> Void)? = nil
}

enum PlayerExpandMotion {
    /// Mola de abrir e fechar: fluida e firme, sem sobra excessiva, como no app Música.
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.88)
}

/// Camada do player aberto. `progress` vai de 0 (exatamente sobre o mini player) a 1 (tela cheia).
struct ExpandingPlayerOverlay<Content: View>: View {
    let progress: CGFloat
    /// Posição e tamanho do mini player em coordenadas globais (zero se ainda não foi medido).
    let miniFrame: CGRect
    let onDragBegan: () -> Void
    let onDrag: (CGFloat) -> Void
    let onDragEnded: (_ close: Bool) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        // O GeometryReader externo mede as áreas seguras reais (Dynamic Island / barra inicial)
        // antes do `.ignoresSafeArea()` do interno, para o fundo preencher de borda a borda
        // enquanto grabber e barra inferior respeitam as margens do aparelho.
        GeometryReader { safeGeo in
            let safeInsets = safeGeo.safeAreaInsets
            GeometryReader { fullGeo in
                let size = fullGeo.size
                let source = sourceRect(in: fullGeo.frame(in: .global), size: size)
                // Distância que o topo percorre até o mini player: o arrasto segue o dedo 1:1.
                let travel = max(source.minY, 200)

                ZStack(alignment: .topLeading) {
                    // Véu bem sutil apenas durante a expansão — a tela de trás continua normal e parada.
                    Color.black
                        .opacity(Double(min(max(progress, 0), 1)) * 0.22)
                        .allowsHitTesting(false)

                    content()
                        .safeAreaPadding(.top, safeInsets.top)
                        .safeAreaPadding(.bottom, safeInsets.bottom)
                        .frame(width: size.width, height: size.height)
                        .modifier(PlayerExpandEffect(progress: progress, source: source, size: size))
                        .gesture(
                            PlayerDismissPan(
                                onBegan: onDragBegan,
                                onChanged: { onDrag(1 - $0 / travel) },
                                onEnded: { translation, velocity in
                                    // Soltar com força fecha mesmo perto do topo; devagar, só passando de 1/4.
                                    let projected = translation + velocity * 0.2
                                    onDragEnded(projected > max(120, travel * 0.25))
                                }
                            )
                        )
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

/// Expande o player direto do retângulo do mini player até a tela cheia, sem encolher antes.
/// Animável: a mola anima só o `progress`, e forma, escala e transparência derivam dele a cada quadro.
private struct PlayerExpandEffect: ViewModifier, Animatable {
    var progress: CGFloat
    let source: CGRect
    let size: CGSize

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = min(max(progress, 0), 1)
        let width = max(size.width, 1)
        let miniScale = min(max(source.width / width, 0.2), 1)
        let scale = miniScale + (1 - miniScale) * p
        // Altura e raio medidos antes do scaleEffect (por isso divididos por miniScale).
        let clipHeight = (source.height / miniScale) * (1 - p) + size.height * p
        let radius = p >= 0.999 ? 0 : ((source.height / 2) / miniScale) * (1 - p) + 44 * p

        content
            // O conteúdo entra logo no começo e some só no fim do fechar: o cartão nasce
            // translúcido da pílula do mini player, como no app Música, sem piscar vazio.
            .opacity(Double(min(max((p - 0.04) / 0.34, 0), 1)))
            .background {
                Rectangle()
                    .fill(.bar)
                    .opacity(Double(min(p * 8, 1)))
            }
            .clipShape(PlayerCardShape(height: clipHeight, radius: radius))
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: source.minX * (1 - p), y: source.minY * (1 - p))
    }
}

/// Retângulo arredondado preso ao topo, com altura própria (o cartão do mini player é baixo).
private struct PlayerCardShape: Shape {
    let height: CGFloat
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let card = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(height, rect.height))
        return Path(roundedRect: card, cornerRadius: min(radius, card.height / 2), style: .continuous)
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
