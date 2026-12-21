import SwiftUI

// MARK: - Liquid Glass

extension View {
    /// Vidro do sistema (Liquid Glass).
    func octoGlass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
    }

    /// Borda de rolagem "dura" sob as barras de vidro (navegação, abas e mini player).
    /// Sem isso o texto da lista passa nítido por trás do vidro e fica legível através dele
    /// ("fantasmas" sob o mini player e o botão Editar); com ela o conteúdo desfoca e esmaece na borda.
    /// Passa pelo ambiente: aplicado na `TabView`, vale para todas as listas e grades das abas.
    func octoSolidScrollEdges() -> some View {
        scrollEdgeEffectStyle(.hard, for: [.top, .bottom])
    }

    /// Vidro tingido quando há cor; vidro normal quando não há.
    func octoGlassTinted<S: Shape>(_ tint: Color?, in shape: S, interactive: Bool = true) -> some View {
        modifier(OctoTintedGlassModifier(tint: tint, shape: shape, interactive: interactive))
    }
}

/// Aplica um único `.glassEffect` sem ramificações estruturais, preservando a identidade
/// da view quando a cor de destaque muda e resolvendo cores dinâmicas pelo ambiente.
private struct OctoTintedGlassModifier<S: Shape>: ViewModifier {
    let tint: Color?
    let shape: S
    let interactive: Bool
    @Environment(\.self) private var environment

    private var glass: Glass {
        var style: Glass = .regular
        if let tint {
            let resolved = ArtworkTint.resolvedSRGB(tint, in: environment)
            style = style.tint(resolved.opacity(0.45))
        }
        if interactive {
            style = style.interactive()
        }
        return style
    }

    func body(content: Content) -> some View {
        content.glassEffect(glass, in: shape)
    }
}

/// Agrupa elementos de vidro vizinhos: as bordas se fundem e a troca de estado anima.
struct OctoGlassContainer<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        GlassEffectContainer(spacing: spacing) { content() }
    }
}

// MARK: - Badge de formato (7.1 / 5.1)

enum OctoFormat {
    /// Detecta 7.1 / 5.1 pelo nome do álbum (ex.: "[7.1 Surround]"). Usado só como selo visual na grade.
    /// Selo do álbum: usa os canais reais das faixas; se ainda não lidos, cai no nome.
    static func albumBadge(for album: AlbumGroup) -> String? {
        if album.tracks.contains(where: { $0.isAtmos == true }) { return "Atmos" }
        let maxChannels = album.tracks.compactMap { $0.channelCount }.max() ?? 0
        if let badge = album.tracks.first(where: { $0.channelCount == maxChannels })?.channelBadge {
            return badge
        }
        return albumBadge(for: album.title)
    }

    static func albumBadge(for title: String) -> String? {
        let t = title.lowercased()
        if t.contains("7.1") { return "7.1" }
        if t.contains("5.1") { return "5.1" }
        if t.contains("atmos") { return "Atmos" }
        return nil
    }
}

// MARK: - Palco: canais vistos de cima, com você no centro

struct ChannelStageView: View {
    /// Layout pré-calculado de uma caixa no palco, imutável fora dos ticks de 15 Hz do medidor.
    struct NodeLayout: Identifiable, Equatable {
        let idx: Int
        let label: String
        let key: String
        let unitOffset: CGPoint
        let isLFE: Bool

        var id: String { key }
    }

    let labels: [String]
    let muted: Set<Int>
    let isPlaying: Bool
    /// Níveis reais por canal (0...1). Vazio = sem medidor, usa só o brilho suave.
    var levels: [Float] = []
    let onTap: (Int) -> Void
    let onLongPress: (Int) -> Void

    private let layouts: [NodeLayout]

    init(
        labels: [String],
        muted: Set<Int>,
        isPlaying: Bool,
        levels: [Float] = [],
        onTap: @escaping (Int) -> Void,
        onLongPress: @escaping (Int) -> Void
    ) {
        self.labels = labels
        self.muted = muted
        self.isPlaying = isPlaying
        self.levels = levels
        self.onTap = onTap
        self.onLongPress = onLongPress
        self.layouts = Self.nodeLayouts(for: labels)
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = side / 2 - 28

            ZStack {
                ChannelStageBackdropView(side: side, center: center)

                ChannelStageNodesView(
                    layouts: layouts,
                    muted: muted,
                    isPlaying: isPlaying,
                    levels: levels,
                    center: center,
                    radius: radius,
                    onTap: onTap,
                    onLongPress: onLongPress
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    /// Pré-calcula chaves, deslocamentos unitários e marcação de LFE a partir dos rótulos,
    /// fora do caminho de observação a 15 Hz do medidor.
    static func nodeLayouts(for labels: [String]) -> [NodeLayout] {
        let hasFrontCenters = labels.contains { label in
            let upper = label.uppercased()
            return upper == "LC" || upper == "RC"
        }
        let count = labels.count
        return nodeKeys(labels).map { idx, label, key in
            NodeLayout(
                idx: idx,
                label: label,
                key: key,
                unitOffset: unitOffset(for: label, index: idx, count: count, hasFrontCenters: hasFrontCenters),
                isLFE: label.uppercased() == "LFE"
            )
        }
    }

    /// Chave estável de cada caixa: o nome; nome + posição só se o nome se repete.
    static func nodeKeys(_ labels: [String]) -> [(idx: Int, label: String, key: String)] {
        if labels.count <= 16 {
            return labels.enumerated().map { i, label in
                var isDuplicate = false
                for j in labels.indices where j != i && labels[j] == label {
                    isDuplicate = true
                    break
                }
                return (i, label, isDuplicate ? "\(label)#\(i)" : label)
            }
        }
        var counts: [String: Int] = [:]
        counts.reserveCapacity(labels.count)
        for l in labels { counts[l, default: 0] += 1 }
        return labels.enumerated().map { i, l in
            (i, l, (counts[l] ?? 0) > 1 ? "\(l)#\(i)" : l)
        }
    }

    /// Posição de cada caixa no círculo (0° = frente, sentido horário). LFE fica dentro, atrás de você.
    static func unitOffset(for label: String, index: Int, count: Int, hasFrontCenters: Bool = false) -> CGPoint {
        let key = label.uppercased()
        if key == "LFE" || key == "LFE2" {
            return CGPoint(x: 0, y: 0.58)
        }
        // Canais de altura ficam num anel interno, no mesmo ângulo do canal de base.
        let heightDegrees: Double?
        switch key {
        case "LTF": heightDegrees = -40
        case "RTF": heightDegrees = 40
        case "CTF", "TS": heightDegrees = 0
        case "LTB": heightDegrees = -140
        case "RTB": heightDegrees = 140
        case "CTB": heightDegrees = 180
        case "LTM": heightDegrees = -90
        case "RTM": heightDegrees = 90
        default: heightDegrees = nil
        }
        if let a = heightDegrees {
            let rad = a * .pi / 180
            let r = key == "TS" ? 0.0 : 0.55
            return CGPoint(x: r * sin(rad), y: -r * cos(rad))
        }
        // Com Lc/Rc são 5 caixas na frente: 20° entre elas não cabia e L/Lc, R/Rc se encavalavam.
        let degrees: Double
        switch key {
        case "L": degrees = hasFrontCenters ? -58 : -45
        case "R": degrees = hasFrontCenters ? 58 : 45
        case "LC": degrees = hasFrontCenters ? -29 : -25
        case "RC": degrees = hasFrontCenters ? 29 : 25
        case "C", "M": degrees = 0
        case "LS", "LSD": degrees = -105
        case "RS", "RSD": degrees = 105
        case "RLS", "LRS", "LB": degrees = -150
        case "RRS", "RB": degrees = 150
        case "CS": degrees = 180
        case "LW": degrees = -70
        case "RW": degrees = 70
        default:
            degrees = Double(index) / Double(max(count, 1)) * 360.0
        }
        let rad = degrees * .pi / 180
        return CGPoint(x: sin(rad), y: -cos(rad))
    }
}

/// Fundo estático do palco (anéis de referência e marcador do ouvinte).
/// Não observa `ChannelMeter`, evitando reavaliar o body a 15 Hz durante a reprodução.
private struct ChannelStageBackdropView: View, Equatable {
    let side: CGFloat
    let center: CGPoint

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                .frame(width: side - 4, height: side - 4)
                .position(center)

            Circle()
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                .frame(width: side * 0.62, height: side * 0.62)
                .position(center)

            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color.primary.opacity(0.14), Color.primary.opacity(0)],
                        center: .center,
                        startRadius: 0,
                        endRadius: side * 0.22
                    )
                )
                .frame(width: side * 0.44, height: side * 0.44)
                .position(center)

            Image(systemName: "person.fill")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 58, height: 58)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().stroke(Color.primary.opacity(0.18), lineWidth: 1))
                .position(center)
                .accessibilityLabel("Você")
        }
    }
}

/// Camada de nós do palco com layout pré-calculado, animações, gestos e acessibilidade.
private struct ChannelStageNodesView: View {
    let layouts: [ChannelStageView.NodeLayout]
    let muted: Set<Int>
    let isPlaying: Bool
    let levels: [Float]
    let center: CGPoint
    let radius: CGFloat
    let onTap: (Int) -> Void
    let onLongPress: (Int) -> Void

    /// Canal (e quando) em que o toque longo acabou de isolar. O toque simples do SwiftUI
    /// também dispara ao soltar o dedo depois de um toque longo: sem isto, isolar um canal
    /// já o mutava em seguida. Fica simultâneo para não atrapalhar a rolagem da tela.
    @State private var longPressed: (idx: Int, at: Date)?

    var body: some View {
        ZStack {
            // Identificado pelo NOME do canal, não pela posição: entre faixas com ordens
            // diferentes (FLAC L R C… × E-AC-3 L C R…) as caixas trocavam de lugar animando.
            ForEach(layouts) { layout in
                node(for: layout)
                    .position(
                        x: center.x + layout.unitOffset.x * radius,
                        y: center.y + layout.unitOffset.y * radius
                    )
            }
        }
    }

    private func node(for layout: ChannelStageView.NodeLayout) -> some View {
        let idx = layout.idx
        let label = layout.label
        let isMuted = muted.contains(idx)
        // Monocromático (v3): a cor fica com a capa; o brilho mostra o nível de cada canal.
        let tint: Color = .primary
        let shape = RoundedRectangle(cornerRadius: layout.isLFE ? 14 : 24, style: .continuous)
        // Sem medidor: nível fixo (sem animação infinita, que gastava CPU à toa)
        let level: Double = isMuted ? 0 : (idx < levels.count ? Double(levels[idx]) : (isPlaying ? 0.45 : 0.2))

        return ZStack {
            // "Brilho" barato: um círculo que cresce com o nível (no lugar de sombra animada)
            shape
                .fill(tint.opacity(0.10 + level * 0.30))
                .scaleEffect(1 + level * 0.45)
            Text(label)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(isMuted ? Color.secondary : Color.primary)
                .frame(width: 48, height: 48)
                .background(shape.fill(tint.opacity(isMuted ? 0.06 : 0.14 + level * 0.5)))
                .overlay(shape.stroke(tint.opacity(isMuted ? 0.2 : 0.45 + level * 0.45), lineWidth: 1))
        }
        .frame(width: 48, height: 48)
        .scaleEffect(isMuted ? 0.86 : 1)
        .animation(.linear(duration: 0.1), value: level)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isMuted)
        .contentShape(shape)
        .onTapGesture {
            // Soltou o dedo do toque longo neste canal: não é um toque novo.
            if let last = longPressed, last.idx == idx, Date().timeIntervalSince(last.at) < 5 {
                longPressed = nil
                return
            }
            longPressed = nil
            onTap(idx)
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.35).onEnded { _ in
                longPressed = (idx, Date())
                onLongPress(idx)
            }
        )
        .accessibilityElement()
        .accessibilityLabel("Canal \(label)")
        .accessibilityValue(isMuted ? "Mudo" : "Ativo")
        .accessibilityAddTraits(.isButton)
    }
}

/// Subview isolada que observa `meter.levels` (15x/s), mantendo o fundo estático e o
/// pré-cálculo de layout fora do caminho de invalidação do medidor.
private struct LiveChannelStageNodesView: View {
    let layouts: [ChannelStageView.NodeLayout]
    let meter: ChannelMeter
    let muted: Set<Int>
    let isPlaying: Bool
    let center: CGPoint
    let radius: CGFloat
    let onTap: (Int) -> Void
    let onLongPress: (Int) -> Void

    var body: some View {
        ChannelStageNodesView(
            layouts: layouts,
            muted: muted,
            isPlaying: isPlaying,
            levels: meter.levels,
            center: center,
            radius: radius,
            onTap: onTap,
            onLongPress: onLongPress
        )
    }
}

/// Palco ligado ao medidor. Só a subview de nós observa os níveis (15x/s);
/// o fundo estático e o resto do app não são redesenhados a cada atualização.
struct LiveChannelStage: View {
    let meter: ChannelMeter
    let labels: [String]
    let muted: Set<Int>
    let isPlaying: Bool
    let onTap: (Int) -> Void
    let onLongPress: (Int) -> Void

    private let layouts: [ChannelStageView.NodeLayout]

    init(
        meter: ChannelMeter,
        labels: [String],
        muted: Set<Int>,
        isPlaying: Bool,
        onTap: @escaping (Int) -> Void,
        onLongPress: @escaping (Int) -> Void
    ) {
        self.meter = meter
        self.labels = labels
        self.muted = muted
        self.isPlaying = isPlaying
        self.onTap = onTap
        self.onLongPress = onLongPress
        self.layouts = ChannelStageView.nodeLayouts(for: labels)
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = side / 2 - 28

            ZStack {
                ChannelStageBackdropView(side: side, center: center)

                LiveChannelStageNodesView(
                    layouts: layouts,
                    meter: meter,
                    muted: muted,
                    isPlaying: isPlaying,
                    center: center,
                    radius: radius,
                    onTap: onTap,
                    onLongPress: onLongPress
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
