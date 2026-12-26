import SwiftUI

/// Ajustes → "Fundo que respira". Desligado de fábrica: é um enfeite que gasta um pouco de bateria.
enum LivingBackgroundMode: String, CaseIterable, Identifiable {
    case off, soft, strong

    static let key = "player.livingBackground"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "Desligado"
        case .soft: return "Suave"
        case .strong: return "Forte"
        }
    }

    fileprivate var strength: Double {
        switch self {
        case .off: return 0
        case .soft: return 0.5
        case .strong: return 0.78
        }
    }
}

/// As seis luzes do fundo: cada uma acende onde o canal está em volta de você.
/// A ordem é a mesma de `ArtworkBackdrop.lights`.
enum LivingBackgroundLight: Int, CaseIterable {
    case frontLeft, center, frontRight, sideLeft, sideRight, bass

    /// Lugar na tela (0...1) e raio em relação à largura.
    fileprivate var spot: (x: Double, y: Double, radius: Double) {
        switch self {
        case .frontLeft: return (0.08, 0.20, 0.62)
        case .center: return (0.50, 0.30, 0.66)
        case .frontRight: return (0.92, 0.20, 0.62)
        case .sideLeft: return (0.00, 0.58, 0.68)
        case .sideRight: return (1.00, 0.60, 0.68)
        case .bass: return (0.50, 1.00, 1.00)
        }
    }

    /// Nível de cada luz a partir dos canais da faixa. Sem centro ou sem LFE (estéreo), a média
    /// da frente move essas luzes, para o fundo não ficar com buracos.
    static func levels(labels: [String], channels: [Float]) -> [Double] {
        var result = [Double](repeating: 0, count: allCases.count)
        var hasCenter = false, hasBass = false, hasSides = false
        for (label, level) in zip(labels, channels) {
            let light: LivingBackgroundLight
            switch label {
            case "L", "Lc", "Ltf": light = .frontLeft
            case "R", "Rc", "Rtf": light = .frontRight
            case "C", "M", "Ctf", "Ts": light = .center; hasCenter = true
            case "LFE", "LFE2": light = .bass; hasBass = true
            case "Rrs", "Rs", "Rsd", "Rw", "Rtm", "Rtb": light = .sideRight; hasSides = true
            default: light = .sideLeft; hasSides = true
            }
            result[light.rawValue] = max(result[light.rawValue], Double(level))
        }
        let left = result[frontLeft.rawValue], right = result[frontRight.rawValue]
        let front = (left + right) / 2
        if !hasCenter { result[center.rawValue] = front }
        if !hasBass { result[bass.rawValue] = front }
        if !hasSides {
            result[sideLeft.rawValue] = left * 0.9
            result[sideRight.rawValue] = right * 0.9
        }
        return result
    }
}

/// Suaviza os níveis e as cores entre um quadro e outro. Classe comum, de propósito: mudar isto
/// não pode pedir para a tela ser refeita (quem marca o passo é o relógio da view).
@MainActor
private final class LivingBackgroundMotion {
    private(set) var values = [Double](repeating: 0, count: 6)
    private(set) var colors: [SIMD3<Double>] = []
    private(set) var phase: Double = 0
    private var averages = [Double](repeating: 0, count: 6)
    private var silence: Double = 0
    private var last: Date?

    func step(to date: Date, levels: [Double], colors target: [SIMD3<Double>], isPlaying: Bool) {
        let dt = min(max(last.map { date.timeIntervalSince($0) } ?? 0, 0), 0.1)
        last = date
        if isPlaying { phase += dt }

        if colors.count != target.count {
            colors = target
        } else {
            let k = 1 - exp(-dt / 0.35)
            for i in colors.indices { colors[i] += (target[i] - colors[i]) * k }
        }

        // Em Atmos com o Espacial ligado o som pode passar por fora do medidor. Sem leitura nenhuma
        // por mais de um segundo, o fundo respira devagar sozinho em vez de ficar parado.
        let hasSignal = levels.contains { $0 > 0.02 }
        silence = hasSignal || !isPlaying ? 0 : silence + dt

        for i in values.indices {
            var goal = 0.0
            if isPlaying, silence > 1 {
                goal = 0.38 + 0.24 * sin(phase * 0.95 + Double(i) * 1.1)
            } else if isPlaying {
                // O medidor vive perto do topo em música comprimida: o que se vê é a variação em volta
                // da média recente, e não o volume em si.
                let x = min(max((levels[i] - 0.3) / 0.6, 0), 1)
                averages[i] += (x - averages[i]) * (1 - exp(-dt / 4))
                goal = min(max(x * 0.55 + (x - averages[i]) * 1.6, 0), 1)
            }
            // Acende rápido e apaga devagar: é o que parece respiração, e não pisca-pisca.
            values[i] += (goal - values[i]) * (1 - exp(-dt / (goal > values[i] ? 0.16 : 0.75)))
        }
    }
}

/// Luzes com as cores da capa que se movem com a música, por cima do fundo desfocado do player.
/// Desligado, com Reduzir Movimento ou fora da tela, não desenha nada.
struct LivingBackground: View {
    let artwork: UIImage?
    let meter: ChannelMeter
    let labels: [String]
    let isPlaying: Bool

    @AppStorage(LivingBackgroundMode.key) private var modeRaw = LivingBackgroundMode.off.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var motion = LivingBackgroundMotion()
    @State private var lights: [SIMD3<Double>] = []
    /// Pausado e já apagado: o relógio para e não gasta mais nada.
    @State private var isResting = false

    /// Desenhado pequeno e ampliado: são só manchas suaves, e assim custa quase nada.
    private static let downscale: CGFloat = 6

    var body: some View {
        let mode = LivingBackgroundMode(rawValue: modeRaw) ?? .off
        if mode != .off && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: isResting || scenePhase != .active)) { context in
                glow(at: context.date, strength: mode.strength)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: artwork.map { ObjectIdentifier($0) }) {
                guard let artwork else { return }
                let ready = await ArtworkBackdrop.prepare(artwork)
                guard !Task.isCancelled else { return }
                lights = ready.lights
            }
            .task(id: isPlaying) {
                guard !isPlaying else {
                    isResting = false
                    return
                }
                // Tempo de as luzes se apagarem.
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { isResting = true }
            }
        }
    }

    private func glow(at date: Date, strength: Double) -> some View {
        motion.step(
            to: date,
            levels: LivingBackgroundLight.levels(labels: labels, channels: meter.latest),
            colors: lights,
            isPlaying: isPlaying
        )
        let values = motion.values, colors = motion.colors, phase = motion.phase
        let energy = values.reduce(0, +) / Double(max(values.count, 1))

        return GeometryReader { geo in
            Canvas { context, size in
                // Nos trechos calmos o fundo escurece um pouco, e a luz aparece mais.
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.14 * (1 - energy))))
                guard colors.count == LivingBackgroundLight.allCases.count else { return }
                for light in LivingBackgroundLight.allCases {
                    let i = light.rawValue
                    let value = values[i]
                    guard value > 0.01 else { continue }
                    let spot = light.spot
                    let drift = phase * 0.23 + Double(i) * 1.9
                    let center = CGPoint(
                        x: (spot.x + 0.08 * sin(drift)) * size.width,
                        y: (spot.y + 0.03 * cos(drift * 1.3)) * size.height
                    )
                    let radius = spot.radius * size.width * (0.9 + value * 0.45)
                    let color = Color(red: colors[i].x, green: colors[i].y, blue: colors[i].z)
                    let alpha = value * strength
                    let gradient = Gradient(stops: [
                        .init(color: color.opacity(alpha), location: 0),
                        .init(color: color.opacity(alpha * 0.82), location: 0.25),
                        .init(color: color.opacity(alpha * 0.45), location: 0.5),
                        .init(color: color.opacity(alpha * 0.13), location: 0.75),
                        .init(color: color.opacity(0), location: 1)
                    ])
                    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                    context.fill(
                        Path(rect),
                        with: .radialGradient(gradient, center: center, startRadius: 0, endRadius: radius)
                    )
                }
            }
            .frame(width: geo.size.width / Self.downscale, height: geo.size.height / Self.downscale)
            .scaleEffect(Self.downscale)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
