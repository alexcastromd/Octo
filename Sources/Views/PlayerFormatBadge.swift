import SwiftUI

/// Selo do formato embaixo do título nos players do Estúdio ("7.1.4 · 12 canais", "Stems").
/// Vidro discreto, como os rótulos do iOS (sem pílula colorida): o ícone leva a cor da capa.
struct PlayerFormatBadge: View {
    let icon: String
    let title: String
    var detail: String = ""
    let accent: Color

    var body: some View {
        GlassBadgeLabel(icon: icon, title: title, detail: detail, iconColor: accent)
            .accessibilityElement(children: .combine)
    }
}

/// Conteúdo dos selos de vidro: ícone na cor de destaque, título e um detalhe mais apagado.
struct GlassBadgeLabel: View {
    let icon: String
    let title: String
    var detail: String = ""
    var iconColor: Color = .primary
    var showsChevron = false
    var interactive = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(iconColor)
                .contentTransition(.symbolEffect(.replace))
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            if !detail.isEmpty {
                Text(detail)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .octoGlass(in: Capsule(), interactive: interactive)
    }
}

/// Seletor de duas (ou mais) opções em vidro, igual ao "Capa | Palco" da barra de baixo:
/// a opção escolhida ganha vidro tingido com a cor da capa. Substitui o segmentado cinza do
/// sistema nos players (Espacial | Estéreo, 3D | Sistema).
struct GlassSegmented<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var tint: Color?
    @Namespace private var selectionNS

    private var hasSelection: Bool {
        options.contains { $0.value == selection }
    }

    var body: some View {
        let activeTint = ArtworkTint.stableSRGB(tint ?? Color.accentColor)
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { selection = option.value }
                } label: {
                    Text(option.title)
                        .font(.caption.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .matchedGeometryEffect(id: option.value, in: selectionNS, properties: .frame, isSource: true)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .background {
            // Uma única cápsula deslizante sem `glassEffect` aninhado: evita que o vidro
            // de dentro brigue com o vidro da cápsula de fora e pisque de cor ao alternar.
            if hasSelection {
                Capsule()
                    .fill(activeTint.opacity(0.48))
                    .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.75))
                    .matchedGeometryEffect(id: selection, in: selectionNS, properties: .frame, isSource: false)
                    .allowsHitTesting(false)
            }
        }
        .padding(2)
        .octoGlass(in: Capsule(), interactive: true)
        .sensoryFeedback(.selection, trigger: selection)
    }
}
