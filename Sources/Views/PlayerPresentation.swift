import SwiftUI
import UIKit

// Abertura dos players de tela cheia estilo Apple Music: o fundo (lista de músicas / álbum)
// permanece parado em escala normal enquanto o mini player se expande direto da sua posição
// e largura reais até preencher 100% da tela. Puxar para baixo desliza o cartão inteiro com o dedo;
// só ao soltar ele encolhe para o mini player. O desenho fica em `PlayerMorph.swift`.

/// Qual player de tela cheia está aberto. Os três saem do mesmo mini player.
enum FullPlayerKind: String, Identifiable, Equatable {
    case nowPlaying, stems, surround714
    var id: String { rawValue }
}

extension EnvironmentValues {
    /// Fecha o player de tela cheia (encolhe de volta para o mini player). O grabber usa isso.
    @Entry var closeFullPlayer: (() -> Void)? = nil
    /// A transição está desenhando a capa: a do player fica escondida para não aparecer duas vezes.
    @Entry var playerArtworkInFlight = false
    /// O cartão está abrindo ou fechando (não conta o arrasto com o dedo, em que ele segue opaco).
    @Entry var playerIsMorphing = false
    @Entry var playerLayerOpacity = PlayerLayerOpacity()
    /// Cópia do mini player que viaja no topo do cartão: diz se ele estava recolhido (nil = o original).
    @Entry var flyingMiniIsCompact: Bool? = nil
}

/// Telas com fundo escuro próprio que estão visíveis agora. Um conjunto (e não um Bool) porque, ao ir
/// de um álbum para outro, o novo aparece antes de o antigo sair.
@MainActor
@Observable
final class ScreenBackdrop {
    private var darkScreens: Set<UUID> = []
    var isDark: Bool { !darkScreens.isEmpty }

    func set(_ id: UUID, isDark: Bool) {
        if isDark { darkScreens.insert(id) } else { darkScreens.remove(id) }
    }
}

private struct DarkBackdropReporter: ViewModifier {
    @Environment(ScreenBackdrop.self) private var backdrop: ScreenBackdrop?
    @State private var id = UUID()
    @State private var isVisible = false
    let isDark: Bool

    func body(content: Content) -> some View {
        content
            .onAppear {
                isVisible = true
                backdrop?.set(id, isDark: isDark)
            }
            .onDisappear {
                isVisible = false
                backdrop?.set(id, isDark: false)
            }
            // A cor da capa pode chegar depois de a tela abrir.
            .onChange(of: isDark) { _, isDark in
                if isVisible { backdrop?.set(id, isDark: isDark) }
            }
    }
}

extension View {
    /// Avisa que esta tela tem fundo escuro, para a transição do player combinar com ela.
    func reportsDarkBackdrop(_ isDark: Bool) -> some View {
        modifier(DarkBackdropReporter(isDark: isDark))
    }
}

/// Molas ajustadas às posições do cartão medidas em gravações do app Música.
enum PlayerExpandMotion {
    /// Abrir, voltar ao topo e fechar devagar: rápida e sem ressalto.
    static let settle = Animation.spring(response: 0.34, dampingFraction: 1)

    /// Fechar com um puxão: continua na velocidade do dedo e passa um pouco do ponto antes de parar.
    /// - Parameter velocity: em "percursos por segundo" (1 = topo até o mini player em 1 s).
    static func close(velocity: CGFloat) -> Animation {
        guard velocity > 1 else { return settle }
        return .interpolatingSpring(stiffness: 400, damping: 32, initialVelocity: Double(min(velocity, 12)))
    }

    static let reduced = Animation.easeInOut(duration: 0.2)
}

/// Camada do player aberto. `progress` vai de 0 (exatamente sobre o mini player) a 1 (tela cheia).
struct ExpandingPlayerOverlay<Content: View, Mini: View>: View {
    let progress: CGFloat
    let drag: CGFloat
    let isClosing: Bool
    /// Aberto e parado (nenhuma animação nem dedo mexendo no cartão).
    let isResting: Bool
    /// Do toque no mini player até o cartão parar em tela cheia.
    let isOpening: Bool
    /// Claro ou escuro conforme a tela que está atrás do mini player.
    let backdropScheme: ColorScheme
    /// Posição e tamanho do mini player em coordenadas globais (zero se ainda não foi medido).
    let miniFrame: CGRect
    let onDragBegan: () -> Void
    let onDrag: (CGFloat) -> Void
    /// `velocity` em percursos por segundo; ver `PlayerExpandMotion.close`.
    let onDragEnded: (_ close: Bool, _ velocity: CGFloat) -> Void
    @ViewBuilder let mini: () -> Mini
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

                content()
                    .safeAreaPadding(.top, safeInsets.top)
                    .safeAreaPadding(.bottom, safeInsets.bottom)
                    .frame(width: size.width, height: size.height)
                    .modifier(
                        PlayerMorphEffect(
                            progress: progress,
                            drag: drag,
                            closing: isClosing ? 1 : 0,
                            isResting: isResting,
                            isOpening: isOpening,
                            backdropScheme: backdropScheme,
                            source: source,
                            size: size,
                            mini: mini()
                        )
                    )
                    .gesture(
                        PlayerDismissPan(
                            onBegan: onDragBegan,
                            onChanged: onDrag,
                            onEnded: { translation, velocity in
                                // Soltar com força fecha mesmo perto do topo; devagar, só passando de 1/4.
                                let projected = translation + velocity * 0.2
                                let remaining = max(source.minY - translation, 100)
                                onDragEnded(projected > max(120, source.minY * 0.25), velocity / remaining)
                            }
                        )
                    )
                    .allowsHitTesting(!isClosing)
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
