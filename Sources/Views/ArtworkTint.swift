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
            let w = s * s * v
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

    /// Cor da capa escurecida o bastante para texto branco por cima (matiz da capa, brilho até 42%).
    static func panelColor(_ ui: UIColor?) -> Color? {
        guard let ui else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(uiColor: UIColor(hue: h, saturation: s * 0.85, brightness: min(b, 0.42), alpha: 1))
    }
}

/// Fundo dos players em SwiftUI puro: a capa ampliada e desfocada sobre o tom base da capa.
/// Sem `.brightness` negativo para capas escuras (como SUPERNOVA) não virarem preto chapado.
struct ArtworkBlurBackground: View {
    let artwork: UIImage?

    var body: some View {
        let baseColor = ArtworkTint.panelColor(ArtworkTint.color(from: artwork)) ?? Color(white: 0.08)
        ZStack {
            baseColor

            if let artwork {
                Color.clear
                    .overlay {
                        Image(uiImage: artwork)
                            .resizable()
                            .scaledToFill()
                            .scaleEffect(1.35)
                            .blur(radius: 70, opaque: true)
                            .saturation(1.3)
                            .opacity(0.75)
                            .id(ObjectIdentifier(artwork))
                            .transition(.opacity)
                    }
                    .clipped()
                    .animation(.easeInOut(duration: 0.45), value: ObjectIdentifier(artwork))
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
        .ignoresSafeArea()
    }
}
