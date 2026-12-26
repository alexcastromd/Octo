import SwiftUI

/// Selo do formato embaixo do título nos players ("7.1.4 · 12 canais", "Stems").
/// Vidro discreto, monocromático, como os rótulos nativos do iOS.
struct PlayerFormatBadge: View {
    let icon: String
    let title: String
    var detail: String = ""

    var body: some View {
        GlassBadgeLabel(icon: icon, title: title, detail: detail, iconColor: .primary)
            .accessibilityElement(children: .combine)
    }
}

/// Conteúdo dos selos de vidro: ícone, título e um detalhe mais apagado.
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

/// Aviso na Capa de que o Palco está alterado. O mixer continua valendo nas próximas músicas, e sem
/// isto dava para ouvir várias com canais mudos sem perceber. Tocar abre o Palco.
struct StageEditsNotice: View {
    let mutedCount: Int
    let onOpenStage: () -> Void

    var body: some View {
        Button(action: onOpenStage) {
            HStack(spacing: 6) {
                Image(systemName: mutedCount > 0 ? "speaker.slash.fill" : "slider.vertical.3")
                Text(mutedCount > 0
                    ? Plural.count(mutedCount, "canal mudo", "canais mudos")
                    : "Volume dos canais alterado")
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Abre o Palco")
        .padding(.top, 6)
    }
}
