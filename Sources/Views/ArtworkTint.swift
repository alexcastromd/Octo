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

    /// Branco ou preto por cima da cor da capa, o que der para ler.
    static func textScheme(over ui: UIColor) -> ColorScheme {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b) < 0.3 ? .dark : .light
    }

    /// Versão viva da cor da capa, para o meio do degradê: uma cor escura (azul-marinho) indo direto
    /// para o branco passa por cinza.
    static func washColor(_ ui: UIColor) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(uiColor: UIColor(hue: h, saturation: min(s, 0.85), brightness: max(b, 0.88), alpha: 1))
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
    /// Mesmo desfoque com menos preto: as áreas escuras da capa puxam para a cor dela.
    let soft: UIImage?
    /// Cor viva da capa, para o medidor do Mixer.
    let accent: Color
    /// Seis luzes do fundo vivo, tiradas da região da capa onde cada uma acende
    /// (na ordem de `LivingBackgroundLight`).
    let lights: [SIMD3<Double>]

    private static let side: CGFloat = 128
    /// 70 pt sobre a capa ampliada para cobrir a tela (~1180 pt), na escala da miniatura.
    private static let sigma = Double(side) * 0.06
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let key = UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))

    private init(image: UIImage) {
        let tint = ArtworkTint.color(from: image)
        base = ArtworkTint.panelColor(tint) ?? Color(white: 0.08)
        let blurredImage = Self.blur(image)
        blurred = blurredImage.map { UIImage(cgImage: $0) }
        soft = blurredImage.flatMap { Self.soften($0, tint: tint) }.map { UIImage(cgImage: $0) }
        accent = tint.map { ArtworkTint.washColor($0) } ?? .white
        lights = Self.lights(blurredImage, tint: tint)
    }

    /// Média da capa em 3 x 3 pedaços, puxada para a cor marcante. O brilho tem teto para o texto
    /// branco do player continuar legível por cima da luz acesa.
    private static func lights(_ image: CGImage?, tint: UIColor?) -> [SIMD3<Double>] {
        let cells = [0, 1, 2, 3, 5, 7]
        var grid = [UInt8](repeating: 90, count: 9 * 4)
        if let image {
            grid.withUnsafeMutableBytes { buffer in
                guard let ctx = CGContext(
                    data: buffer.baseAddress, width: 3, height: 3, bitsPerComponent: 8, bytesPerRow: 12,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return }
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: 3, height: 3))
            }
        }
        var tr: CGFloat = 0, tg: CGFloat = 0, tb: CGFloat = 0, a: CGFloat = 0
        let hasTint = tint?.getRed(&tr, green: &tg, blue: &tb, alpha: &a) ?? false
        let tintRGB = SIMD3(Double(tr), Double(tg), Double(tb))
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }

        return cells.map { cell in
            var c = SIMD3(Double(grid[cell * 4]), Double(grid[cell * 4 + 1]), Double(grid[cell * 4 + 2])) / 255
            if hasTint { c = c * 0.5 + tintRGB * 0.5 }
            // Mais cor, sem passar dos limites.
            let gray = (c.x + c.y + c.z) / 3
            c = (SIMD3(repeating: gray) + (c - SIMD3(repeating: gray)) * 1.3).clamped(lowerBound: SIMD3(repeating: 0.02), upperBound: SIMD3(repeating: 1))
            let luminance = 0.2126 * linear(c.x) + 0.7152 * linear(c.y) + 0.0722 * linear(c.z)
            let scale = pow(0.28 / max(luminance, 0.001), 1 / 2.2)
            return (c * scale).clamped(lowerBound: SIMD3(repeating: 0), upperBound: SIMD3(repeating: 1))
        }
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

    private static func blur(_ image: UIImage) -> CGImage? {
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
        return context.createCGImage(output, from: input.extent)
    }

    /// Mistura um pouco da cor da capa e levanta as áreas pretas, sem clarear além do ponto em que o
    /// texto branco continua legível (contraste de pelo menos 4,5).
    private static func soften(_ image: CGImage, tint: UIColor?) -> CGImage? {
        let width = image.width, height = image.height
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = ctx.data else { return nil }

        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        tint?.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(hue: h, saturation: s * 0.85, brightness: 0.5, alpha: 1).getRed(&red, green: &green, blue: &blue, alpha: &a)
        let base = [Double(red), Double(green), Double(blue)]

        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let px = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        for i in 0..<(width * height) {
            var c = (0..<3).map { k in
                min(1, (Double(px[i * 4 + k]) / 255 * 0.70 + base[k] * 0.30) * 0.95 + base[k] * 0.08)
            }
            let luminance = 0.2126 * linear(c[0]) + 0.7152 * linear(c[1]) + 0.0722 * linear(c[2])
            if luminance > 0.18 {
                let scale = pow(0.18 / luminance, 1 / 2.2)
                c = c.map { $0 * scale }
            }
            for k in 0..<3 { px[i * 4 + k] = UInt8((c[k] * 255).rounded()) }
        }
        return ctx.makeImage()
    }
}

/// Fundo dos players: a capa ampliada e desfocada sobre o tom base da capa.
/// Sem `.brightness` negativo para capas escuras (como SUPERNOVA) não virarem preto chapado.
struct ArtworkBlurBackground: View {
    /// Ajustes → "Fundo do player mais leve".
    static let softKey = "player.softBackground"

    let artwork: UIImage?
    @AppStorage(ArtworkBlurBackground.softKey) private var isSoft = false
    /// Fica na tela até o da capa nova estar pronto.
    @State private var loaded: ArtworkBackdrop?

    var body: some View {
        let backdrop = artwork.flatMap { ArtworkBackdrop.cached(for: $0) ?? loaded }
        let blurred = isSoft ? backdrop?.soft : backdrop?.blurred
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
                            .opacity(isSoft ? 1 : 0.75)
                    }
                    .clipped()
                    .id(ObjectIdentifier(blurred))
                    .transition(.opacity)
            }

            if !isSoft {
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
