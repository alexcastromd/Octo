import CoreImage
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

    /// Converte uma `Color` (inclusive dinâmica ou construída em HSB) para sRGB explícita,
    /// evitando desvios de matiz e piscadas de cor durante animações e no Liquid Glass.
    static func stableSRGB(_ color: Color) -> Color {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return Color(.sRGB, red: Double(r), green: Double(g), blue: Double(b), opacity: Double(a))
        }
        return color
    }

    /// Resolve uma `Color` dinâmica usando o ambiente atual (claro/escuro e contraste),
    /// convertendo o `Color.Resolved` resultante para sRGB explícita no Liquid Glass.
    static func resolvedSRGB(_ color: Color, in environment: EnvironmentValues) -> Color {
        let resolved: Color.Resolved = color.resolve(in: environment)
        return Color(
            .sRGB,
            red: Double(resolved.red),
            green: Double(resolved.green),
            blue: Double(resolved.blue),
            opacity: Double(resolved.opacity)
        )
    }

    /// Versão da cor da capa que dá para usar em ícones e textos de destaque:
    /// escura o bastante no modo claro, clara o bastante no escuro.
    /// Capa quase sem cor devolve nil (fica o azul do app).
    static func readable(_ tint: Color?, dark: Bool) -> Color? {
        guard let tint else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(tint).getHue(&h, saturation: &s, brightness: &b, alpha: &a), s > 0.18 else { return nil }
        let ui: UIColor
        if dark {
            ui = UIColor(hue: h, saturation: min(s, 0.6), brightness: max(b, 0.92), alpha: 1)
        } else {
            ui = UIColor(hue: h, saturation: max(s, 0.75), brightness: min(b, 0.6), alpha: 1)
        }
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0, al: CGFloat = 0
        if ui.getRed(&r, green: &g, blue: &bl, alpha: &al) {
            return Color(.sRGB, red: Double(r), green: Double(g), blue: Double(bl), opacity: Double(al))
        }
        return Color(uiColor: ui)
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
    /// É a cor do cabeçalho do álbum e do fundo "Cor do álbum" dos players.
    static func panelColor(_ ui: UIColor?) -> Color? {
        guard let ui else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(uiColor: UIColor(hue: h, saturation: s * 0.85, brightness: min(b, 0.42), alpha: 1))
    }
}

/// Fundo liso com a cor da capa escurecida (como no app Música), com um leve escurecer para
/// baixo. Sempre escuro: o texto por cima é branco. Sem cor na capa, preto.
struct ArtworkSolidBackground: View {
    let tint: Color?

    var body: some View {
        ZStack {
            tint ?? Color.black
            LinearGradient(colors: [.clear, .black.opacity(0.3)], startPoint: .top, endPoint: .bottom)
        }
        .animation(.easeInOut(duration: 0.6), value: tint)
        .ignoresSafeArea()
    }
}

// MARK: - Capa desfocada no fundo

/// Versão desfocada da capa, feita UMA vez por capa numa imagem pequena (96 px) e só
/// ampliada na tela. Assim o fundo fica igual a um blur grande, sem o custo de desfocar
/// a tela inteira a cada quadro.
@MainActor
enum ArtworkBlur {
    private nonisolated static let context = CIContext(options: [.cacheIntermediates: false])
    /// A chave é o endereço da capa; guarda também a própria capa (fraca) para conferir:
    /// depois que uma capa sai da memória, outra imagem pode reaproveitar o mesmo endereço
    /// e o fundo mostraria o desfoque da capa errada.
    private final class Entry {
        weak var source: UIImage?
        let blurred: UIImage
        init(source: UIImage, blurred: UIImage) {
            self.source = source
            self.blurred = blurred
        }
    }
    private static var cache: [ObjectIdentifier: Entry] = [:]
    private static var order: [ObjectIdentifier] = []

    static func cachedBlurred(for image: UIImage?) -> UIImage? {
        guard let image else { return nil }
        let key = ObjectIdentifier(image)
        if let hit = cache[key] {
            if hit.source === image { return hit.blurred }
            cache.removeValue(forKey: key)
            order.removeAll { $0 == key }
        }
        return nil
    }

    static func blurred(from image: UIImage?) async -> UIImage? {
        guard let image, let cg = image.cgImage else { return nil }
        if let cached = cachedBlurred(for: image) { return cached }

        // Renderiza o desfoque fora da thread principal; o cache continua isolado no MainActor.
        let rendered: UIImage? = await Task.detached(priority: .userInitiated) {
            ArtworkBlur.renderBlurred(cgImage: cg)
        }.value

        guard !Task.isCancelled, let result = rendered else { return nil }
        let key = ObjectIdentifier(image)
        if cache[key] == nil {
            order.append(key)
        }
        cache[key] = Entry(source: image, blurred: result)
        if order.count > 6 {
            cache.removeValue(forKey: order.removeFirst())
        }
        return result
    }

    private nonisolated static func renderBlurred(cgImage cg: CGImage) -> UIImage? {
        let side: CGFloat = 96
        let scale = side / CGFloat(max(cg.width, cg.height, 1))
        var input = CIImage(cgImage: cg)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let extent = input.extent
        input = input.clampedToExtent()
            // Desfoque menor que antes (9): com 9 a capa virava uma cor chapada e parecia
            // que não havia desfoque nenhum. Com 4,5 as manchas de cor da capa continuam lá.
            .applyingGaussianBlur(sigma: 4.5)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.5])
            .cropped(to: extent)
        guard let out = context.createCGImage(input, from: extent) else { return nil }
        return UIImage(cgImage: out)
    }
}

/// Fundo dos players: a capa inteira ampliada, bem desfocada e escurecida, sempre escuro
/// (os players forçam o modo escuro com `octoDarkPlayer`, então o texto é branco).
/// Receita escolhida entre variações: ampliação 1,5×, saturação alta e véu preto leve,
/// mais forte embaixo onde ficam o progresso e os controles. Sem capa, o degradê de cor.
struct ArtworkBlurBackground: View {
    let artwork: UIImage?
    let fallbackTint: Color?
    /// Players do Estúdio usam um véu mais escuro e saturação mais contida.
    var darker: Bool = false

    @State private var blurred: UIImage?
    /// O fade de 0,6 s só vale depois que o player já está aberto. Antes ele rodava no meio do
    /// zoom do mini player: a animação pegava o tamanho do fundo mudando a cada quadro, o fundo
    /// ficava para trás e aparecia uma faixa preta (a base `Color.black`) ao lado do cartão.
    @State private var allowsFade = false

    private var artworkID: ObjectIdentifier? {
        artwork.map { ObjectIdentifier($0) }
    }

    var body: some View {
        let activeBlur = blurred ?? ArtworkBlur.cachedBlurred(for: artwork)
        ZStack {
            darker ? StudioTheme.background : Color.black
            // A cor da capa fica SEMPRE por baixo (já vem da memória no primeiro quadro). Como no
            // app Música, o cartão do zoom nasce colorido e o desfoque só entra por cima, em
            // fade: se a imagem atrasar, a lacuna aparece na cor do álbum, não preta.
            ArtworkTintBackground(tint: fallbackTint)
                .overlay(darker ? StudioTheme.background.opacity(0.45) : Color.clear)
            if let blurred = activeBlur {
                // A imagem já vem desfocada pelo CoreImage (96 px). A escala 1,5 evita bordas
                // transparentes e pega o miolo da capa sem empilhar um segundo blur em SwiftUI.
                Color.clear
                    .overlay {
                        Image(uiImage: blurred)
                            .resizable()
                            .interpolation(.medium)
                            .scaledToFill()
                            .saturation(darker ? 1.15 : 1.5)
                            .brightness(darker ? -0.28 : -0.2)
                            .id(ObjectIdentifier(blurred))
                            .transition(.opacity)
                    }
                    .scaleEffect(1.5)
                    .clipped()
                LinearGradient(
                    stops: darker ? [
                        .init(color: StudioTheme.background.opacity(0.46), location: 0),
                        .init(color: StudioTheme.background.opacity(0.56), location: 0.5),
                        .init(color: StudioTheme.background.opacity(0.74), location: 1)
                    ] : [
                        .init(color: Color.black.opacity(0.30), location: 0),
                        .init(color: Color.black.opacity(0.30), location: 0.5),
                        .init(color: Color.black.opacity(0.50), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .task(id: artworkID) {
            guard let artwork else {
                blurred = nil
                return
            }
            if let cached = ArtworkBlur.cachedBlurred(for: artwork) {
                blurred = cached
                return
            }
            let result = await ArtworkBlur.blurred(from: artwork)
            guard !Task.isCancelled else { return }
            blurred = result
        }
        .task {
            try? await Task.sleep(for: .seconds(1))
            allowsFade = true
        }
        .animation(allowsFade ? .easeInOut(duration: 0.6) : nil, value: activeBlur.map { ObjectIdentifier($0) })
        .ignoresSafeArea()
    }
}

extension View {
    /// Players com fundo de capa desfocada são sempre escuros: texto e ícones brancos,
    /// barra de status clara. `nil` devolve o modo do sistema (fundos "Cor do álbum"/"Simples").
    func octoDarkPlayer(_ on: Bool = true) -> some View {
        preferredColorScheme(on ? .dark : nil)
    }
}
