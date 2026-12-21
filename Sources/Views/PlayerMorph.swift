import SwiftUI

// Desenho da transição mini player → tela cheia, igual à do app Música (medida quadro a quadro):
// um cartão de vidro cresce a partir do mini player, a capa voa até o lugar dela e o player,
// já no tamanho final, aparece por cima. Nada é ampliado: por isso textos e botões não "dão zoom".

/// Medidas do mini player que a transição precisa conhecer para a capa sair do lugar exato.
enum MiniPlayerMetrics {
    static let artworkSize: CGFloat = 32
    static let artworkRadius: CGFloat = 7
    static let horizontalPadding: CGFloat = 10
}

/// Onde a capa fica no player aberto. O `FullPlayerLayout` informa; a transição leva a capa até lá.
struct PlayerArtworkSlot {
    let bounds: Anchor<CGRect>
    let image: UIImage?
    /// Pausado, a capa fica menor.
    let scale: CGFloat
    let radius: CGFloat
    /// Falso quando o Palco ou os Stems ocupam o lugar da capa.
    let showsArtwork: Bool
}

struct PlayerArtworkSlotKey: PreferenceKey {
    static let defaultValue: PlayerArtworkSlot? = nil
    static func reduce(value: inout PlayerArtworkSlot?, nextValue: () -> PlayerArtworkSlot?) {
        value = value ?? nextValue()
    }
}

/// Opacidade das duas camadas do player durante a transição. Os controles acendem antes do fundo:
/// por um instante o texto já está claro sobre o vidro ainda translúcido, como no app Música.
struct PlayerLayerOpacity: Equatable {
    var controls: CGFloat = 1
    var background: CGFloat = 1
}

/// Aplica a opacidade de uma camada. É um modificador à parte para que só ele seja recalculado
/// a cada quadro, e não o player inteiro.
struct PlayerLayerFade: ViewModifier {
    @Environment(\.playerLayerOpacity) private var opacity
    let layer: KeyPath<PlayerLayerOpacity, CGFloat>

    func body(content: Content) -> some View {
        content.opacity(opacity[keyPath: layer])
    }
}

/// Animável: a mola mexe só em três números, e todo o resto deriva deles a cada quadro.
struct PlayerMorphEffect<Mini: View>: ViewModifier, Animatable {
    /// 0 = sobre o mini player, 1 = tela cheia. Pode passar de 0 no ressalto ao fechar.
    var progress: CGFloat
    /// Quanto o dedo já puxou o player para baixo.
    var drag: CGFloat
    /// 0 = abrindo, 1 = fechando. No app Música os dois sentidos não são espelhados: abrindo, o vidro
    /// aparece e o fundo entra aos poucos; fechando, o fundo fica até quase o fim.
    var closing: CGFloat
    /// Aberto e parado: a capa do próprio player já está visível e a que voa pode sair.
    let isResting: Bool
    let isOpening: Bool
    /// Claro ou escuro conforme a tela atrás do cartão: o vidro nasce igual ao do mini player.
    let backdropScheme: ColorScheme
    let source: CGRect
    let size: CGSize
    let mini: Mini

    // `nonisolated` porque o SwiftUI anima estes valores fora da thread principal.
    nonisolated var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(progress, AnimatablePair(drag, closing)) }
        set {
            progress = newValue.first
            drag = newValue.second.first
            closing = newValue.second.second
        }
    }

    func body(content: Content) -> some View {
        let p = min(max(progress, 0), 1)
        let width = Self.mix(source.width, size.width, p)
        let height = Self.mix(source.height, size.height, p)
        // Parado em tela cheia: sem cantos.
        let isFullScreen = p > 0.999 && drag < 0.5
        let radius = isFullScreen ? 0 : Self.mix(source.height / 2, 55, p)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // Multiplicado para trocar de sentido logo no começo, sem dar um salto.
        let direction = min(max(closing * 4, 0), 1)
        let layers = PlayerLayerOpacity(
            controls: Self.mix(Self.ramp(p, 0.4, 0.8), Self.ramp(p, 0.1, 0.35), direction),
            background: Self.mix(Self.ramp(p, 0.25, 0.95), Self.ramp(p, 0, 0.27), direction)
        )
        let miniOpacity = Self.mix(1 - Self.ramp(p, 0.25, 0.78), 1 - Self.ramp(p, 0.8, 0.98), direction)
        // O vidro só existe enquanto dá para ver através do cartão. Com o fundo opaco ele não aparece
        // (e ficaria sob o vidro da barra de baixo); encostado no mini player, o vidro que se vê é o
        // da cápsula do sistema, que continua lá, e os dois juntos dobrariam a borda.
        // Abrindo, ele só é desligado com o cartão parado: remover no meio do caminho travava um quadro.
        let showsGlass = progress > 0.004 && (layers.background < 0.999 || isOpening)
        // O fundo do player é sempre escuro: enquanto ele domina, o título do mini player fica claro.
        let miniScheme: ColorScheme = layers.background > 0.5 ? .dark : backdropScheme

        ZStack(alignment: .topLeading) {
            Color.black
                .opacity(0.22 * p * (1 - min(max(drag / max(size.height, 1), 0), 1)))
                .allowsHitTesting(false)

            content
                .environment(\.playerLayerOpacity, layers)
            .overlayPreferenceValue(PlayerArtworkSlotKey.self, alignment: .topLeading) { slot in
                if let slot, !isResting {
                    GeometryReader { geo in
                        flyingArtwork(slot, to: geo[slot.bounds], p: p)
                            // Com o Palco aberto não há capa no destino: ela some no caminho.
                            .opacity(slot.showsArtwork ? 1 : max(1 - layers.controls, miniOpacity))
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            // Na frente da capa, que cresce por trás do título.
            .overlay(alignment: .topLeading) {
                mini
                    .frame(width: width, height: source.height)
                    .environment(\.colorScheme, miniScheme)
                    .opacity(miniOpacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipShape(shape)
            // No próprio cartão (e não num fundo atrás dele) para o título e os botões do mini player
            // receberem o mesmo ajuste de contraste que têm no vidro da barra de abas.
            .octoGlass(in: shape, isActive: showsGlass)
            .environment(\.colorScheme, backdropScheme)
            .contentShape(shape)
            .offset(
                x: Self.mix(source.minX, 0, p),
                y: Self.mix(source.minY, drag, progress)
            )
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func flyingArtwork(_ slot: PlayerArtworkSlot, to bounds: CGRect, p: CGFloat) -> some View {
        let start = MiniPlayerMetrics.artworkSize
        let end = min(bounds.width, bounds.height) * slot.scale
        let side = Self.mix(start, end, p)
        let isLarge = slot.scale >= 1
        return ArtworkView(
            image: slot.image,
            cornerRadius: Self.mix(MiniPlayerMetrics.artworkRadius, slot.radius * slot.scale, p)
        )
        .frame(width: side, height: side)
        // Mesma sombra da capa do player, para a troca no fim não aparecer.
        .shadow(
            color: .black.opacity((isLarge ? 0.45 : 0.22) * p),
            radius: (isLarge ? 32 : 12) * p,
            y: (isLarge ? 16 : 6) * p
        )
        .offset(
            x: Self.mix(MiniPlayerMetrics.horizontalPadding, bounds.midX - end / 2, p),
            y: Self.mix((source.height - start) / 2, bounds.midY - end / 2, p)
        )
    }

    private static func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    /// 0 antes de `start`, 1 depois de `end`, linear no meio.
    private static func ramp(_ t: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
        min(max((t - start) / (end - start), 0), 1)
    }
}
