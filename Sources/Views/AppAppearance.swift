import SwiftUI

// MARK: - Peças visuais dos Ajustes (no jeito do app Ajustes do iOS)

/// Ícone em quadrado colorido arredondado, como nas linhas do app Ajustes.
struct SettingsIcon: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Linha "ícone + título", com valor opcional à direita.
struct SettingsRow: View {
    let title: String
    let icon: String
    let color: Color
    var value: String? = nil
    /// O que a opção faz, logo abaixo dela (no rodapé da seção não dava para saber de qual era).
    var detail: String? = nil

    var body: some View {
        if let value {
            LabeledContent {
                Text(value)
            } label: {
                label
            }
        } else {
            label
        }
    }

    private var label: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            SettingsIcon(systemName: icon, color: color)
        }
    }
}
