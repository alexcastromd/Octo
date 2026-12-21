import SwiftUI
import UIKit

/// Cor marcante da capa. Reduz a imagem a 24x24 (576 pixels, custo desprezível) e procura o
/// matiz que mais "aparece": cada pixel vota no seu matiz com peso pela saturação, então o rosa
/// do letreiro ganha da pele e do fundo cinza. Antes era a média de todos os pixels (1x1), que
/// quase sempre dava um marrom/roxo apagado. Capa sem cor (preto e branco) volta para a média.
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

        // Votos por matiz e soma das cores de cada matiz (para a cor final ser a média do grupo).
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
            // Quase cinza, quase preto ou quase branco não vota.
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
        // Pouca cor na capa inteira: fica com a média (o tom geral da foto).
        if colorful / n < 0.01 {
            base = UIColor(red: avgR / n, green: avgG / n, blue: avgB / n, alpha: 1)
        } else {
            // Vence o matiz com mais votos somando os vizinhos (um rosa não se divide em dois grupos).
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
        // Realça um pouco a saturação e segura o brilho numa faixa agradável.
        return UIColor(hue: h, saturation: min(1, s * 1.15 + 0.05), brightness: min(max(b, 0.38), 0.86), alpha: 1)
    }

    /// Versão da cor da capa que dá para usar em ícones e textos de destaque:
    /// escura o bastante no modo claro, clara o bastante no escuro.
    /// Capa quase sem cor devolve nil (fica o azul do app).
    static func readable(_ tint: Color?, dark: Bool) -> Color? {
        guard let tint else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(tint).getHue(&h, saturation: &s, brightness: &b, alpha: &a), s > 0.18 else { return nil }
        if dark {
            return Color(uiColor: UIColor(hue: h, saturation: min(s, 0.6), brightness: max(b, 0.92), alpha: 1))
        } else {
            return Color(uiColor: UIColor(hue: h, saturation: max(s, 0.75), brightness: min(b, 0.6), alpha: 1))
        }
    }
}

/// Fundo em degradê com a cor da capa, que some suavemente no fundo do sistema.
struct ArtworkTintBackground: View {
    let tint: Color?
    @Environment(\.colorScheme) private var colorScheme

    /// A capa define só o matiz (e um pouco da saturação). O brilho é fixado pelo modo,
    /// para o texto (preto no claro, branco no escuro) ter sempre contraste, qualquer que seja a capa.
    private var safeTint: Color? {
        guard let tint else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(tint).getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return tint }
        if colorScheme == .dark {
            return Color(hue: h, saturation: min(s, 0.85), brightness: 0.36)
        } else {
            return Color(hue: h, saturation: min(s, 0.70), brightness: 0.97)
        }
    }

    var body: some View {
        ZStack {
            Color(.systemBackground)
            if let tint = safeTint {
                LinearGradient(
                    stops: [
                        .init(color: tint.opacity(colorScheme == .dark ? 0.75 : 0.60), location: 0),
                        .init(color: tint.opacity(colorScheme == .dark ? 0.35 : 0.28), location: 0.55),
                        .init(color: tint.opacity(0.05), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                RadialGradient(
                    colors: [Color.accentColor.opacity(0.25), .clear],
                    center: .top, startRadius: 0, endRadius: 500
                )
            }
        }
        .ignoresSafeArea()
    }
}

extension ArtworkTint {
    /// Cor da capa escurecida o bastante para texto branco por cima (matiz da capa, brilho até 42%).
    /// Usada no cabeçalho da tela de detalhes do álbum.
    static func panelColor(_ ui: UIColor?) -> Color? {
        guard let ui else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(uiColor: UIColor(hue: h, saturation: s * 0.85, brightness: min(b, 0.42), alpha: 1))
    }
}

// MARK: - Capa desfocada no fundo (estilo Apple Music)

/// Fundo dos players em SwiftUI puro: a capa ampliada e desfocada sob um véu escuro suave.
/// Renderiza direto no primeiro quadro (sem pré-aquecimento nem atraso assíncrono).
struct ArtworkBlurBackground: View {
    let artwork: UIImage?

    var body: some View {
        ZStack {
            Color(white: 0.08)

            if let artwork {
                Color.clear
                    .overlay {
                        Image(uiImage: artwork)
                            .resizable()
                            .scaledToFill()
                            .scaleEffect(1.35)
                            .blur(radius: 70, opaque: true)
                            .saturation(1.3)
                            .brightness(-0.15)
                            .id(ObjectIdentifier(artwork))
                            .transition(.opacity)
                    }
                    .clipped()
                    .animation(.easeInOut(duration: 0.45), value: ObjectIdentifier(artwork))
            }

            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.28), location: 0),
                    .init(color: Color.black.opacity(0.32), location: 0.5),
                    .init(color: Color.black.opacity(0.55), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
}
