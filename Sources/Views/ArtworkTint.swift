import CoreImage
import ObjectiveC
import SwiftUI
import UIKit

/// Cor marcante da capa, usada no fundo da página de detalhes do álbum.
enum ArtworkTint {
    private static let side = 24
    private static let bins = 24

    static func color(from image: UIImage?) -> UIColor? {
        guard let cg = image?.cgImage else { return nil }
        let count = side * side
        var px = [UInt8](repeating: 0, count: count * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(
                data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        var score = [CGFloat](repeating: 0, count: bins)
        var sumR = [CGFloat](repeating: 0, count: bins)
        var sumG = [CGFloat](repeating: 0, count: bins)
        var sumB = [CGFloat](repeating: 0, count: bins)
        var avgR: CGFloat = 0, avgG: CGFloat = 0, avgB: CGFloat = 0
        var colorful: CGFloat = 0

        for i in 0..<count {
            let r = CGFloat(px[i * 4]) / 255, g = CGFloat(px[i * 4 + 1]) / 255, b = CGFloat(px[i * 4 + 2]) / 255
            avgR += r; avgG += g; avgB += b
            let maxC = max(r, g, b), minC = min(r, g, b)
            let v = maxC
            let s = maxC > 0 ? (maxC - minC) / maxC : 0
            guard s > 0.2, v > 0.18 else { continue }
            let d = maxC - minC
            var h: CGFloat
            if maxC == r { h = (g - b) / d } else if maxC == g { h = 2 + (b - r) / d } else { h = 4 + (r - g) / d }
            h /= 6
            if h < 0 { h += 1 }
            let bin = min(Int(h * CGFloat(bins)), bins - 1)
            // Pele, cabelo e madeira (laranja a amarelo-queimado) valem metade: em capas com foto eles
            // ocupam muita área e ganhavam da cor que marca a capa (o roxo de "Speak Now" dava marrom).
            // Capa toda laranja continua laranja, porque não há outra cor para passar na frente.
            let isSkinTone = h >= 8.0 / 360 && h <= 48.0 / 360
            let w = s * s * v * (isSkinTone ? 0.5 : 1)
            score[bin] += w
            sumR[bin] += r * w; sumG[bin] += g * w; sumB[bin] += b * w
            colorful += w
        }

        let n = CGFloat(count)
        let base: UIColor
        if colorful / n < 0.01 {
            base = UIColor(red: avgR / n, green: avgG / n, blue: avgB / n, alpha: 1)
        } else {
            var best = 0
            var bestScore: CGFloat = -1
            for i in 0..<bins {
                let total = score[(i + bins - 1) % bins] + score[i] + score[(i + 1) % bins]
                if total > bestScore { bestScore = total; best = i }
            }
            let group = [(best + bins - 1) % bins, best, (best + 1) % bins]
            var gw: CGFloat = 0, gr: CGFloat = 0, gg: CGFloat = 0, gb: CGFloat = 0
            for j in group {
                gw += score[j]; gr += sumR[j]; gg += sumG[j]; gb += sumB[j]
            }
            base = UIColor(red: gr / gw, green: gg / gw, blue: gb / gw, alpha: 1)
        }

        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return UIColor(hue: h, saturation: min(1, s * 1.15 + 0.05), brightness: min(max(b, 0.38), 0.86), alpha: 1)
    }

    /// Toque da cor da capa no topo da página do álbum: quase branco no modo claro, quase preto no
    /// escuro. O texto continua na cor do sistema, e álbuns claros e escuros ficam com o mesmo peso.
    static func pageColor(_ ui: UIColor?, in scheme: ColorScheme) -> Color? {
        guard let ui else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return scheme == .dark
            ? Color(uiColor: UIColor(hue: h, saturation: s * 0.42, brightness: 0.21, alpha: 1))
            : Color(uiColor: UIColor(hue: h, saturation: s * 0.14, brightness: 0.97, alpha: 1))
    }

    /// Cor da capa escurecida o bastante para texto branco por cima (matiz da capa, brilho até 42%).
    static func panelColor(_ ui: UIColor?) -> Color? {
        guard let ui else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(uiColor: UIColor(hue: h, saturation: s * 0.85, brightness: min(b, 0.42), alpha: 1))
    }
}

/// Fundo desfocado de uma capa, calculado uma vez numa miniatura e guardado junto da imagem.
/// Antes o desfoque de 70 pt era refeito na capa inteira a cada quadro da abertura do player.
final class ArtworkBackdrop: Sendable {
    let base: Color
    let blurred: UIImage?

    private static let side: CGFloat = 128
    /// 70 pt sobre a capa ampliada para cobrir a tela (~1180 pt), na escala da miniatura.
    private static let sigma = Double(side) * 0.06
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let key = UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))

    private init(image: UIImage) {
        base = ArtworkTint.panelColor(ArtworkTint.color(from: image)) ?? Color(white: 0.08)
        blurred = Self.blur(image)
    }

    static func cached(for image: UIImage) -> ArtworkBackdrop? {
        objc_getAssociatedObject(image, key) as? ArtworkBackdrop
    }

    /// Calcula fora da thread da tela (ou devolve o que já está pronto).
    @discardableResult
    static func prepare(_ image: UIImage) async -> ArtworkBackdrop {
        if let ready = cached(for: image) { return ready }
        return await Task.detached(priority: .userInitiated) {
            let backdrop = ArtworkBackdrop(image: image)
            objc_setAssociatedObject(image, key, backdrop, .OBJC_ASSOCIATION_RETAIN)
            return backdrop
        }.value
    }

    private static func blur(_ image: UIImage) -> UIImage? {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else { return nil }
        let scale = side / CGFloat(max(cg.width, cg.height))
        let width = max(1, Int(CGFloat(cg.width) * scale)), height = max(1, Int(CGFloat(cg.height) * scale))
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = ctx.makeImage() else { return nil }
        let input = CIImage(cgImage: small)
        let output = input
            .clampedToExtent()
            .applyingGaussianBlur(sigma: sigma)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.3])
            .cropped(to: input.extent)
        return context.createCGImage(output, from: input.extent).map { UIImage(cgImage: $0) }
    }
}

/// Fundo dos players: a capa ampliada e desfocada sobre o tom base da capa.
/// Sem `.brightness` negativo para capas escuras (como SUPERNOVA) não virarem preto chapado.
struct ArtworkBlurBackground: View {
    let artwork: UIImage?
    /// Fica na tela até o da capa nova estar pronto.
    @State private var loaded: ArtworkBackdrop?

    var body: some View {
        let backdrop = artwork.flatMap { ArtworkBackdrop.cached(for: $0) ?? loaded }
        let blurred = backdrop?.blurred
        ZStack {
            backdrop?.base ?? Color(white: 0.08)

            if let blurred {
                Color.clear
                    .overlay {
                        Image(uiImage: blurred)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .scaleEffect(1.35)
                            .opacity(0.75)
                    }
                    .clipped()
                    .id(ObjectIdentifier(blurred))
                    .transition(.opacity)
            }

            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.12), location: 0),
                    .init(color: Color.black.opacity(0.20), location: 0.5),
                    .init(color: Color.black.opacity(0.42), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .animation(.easeInOut(duration: 0.45), value: blurred.map { ObjectIdentifier($0) })
        .ignoresSafeArea()
        .task(id: artwork.map { ObjectIdentifier($0) }) {
            guard let artwork else {
                loaded = nil
                return
            }
            let ready = await ArtworkBackdrop.prepare(artwork)
            guard !Task.isCancelled else { return }
            loaded = ready
        }
    }
}
