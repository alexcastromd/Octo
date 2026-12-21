import Foundation
import SwiftUI

/// Botão de vidro em pílula usado no cabeçalho de álbuns (Biblioteca e Estúdio).
struct AlbumHeaderButton: View {
    let title: String
    let icon: String
    var foreground: Color = .white
    let action: () -> Void

    init(_ title: String, icon: String, foreground: Color = .white, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.foreground = foreground
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
    }
}

/// Fundo da página de álbum: um toque da cor da capa no topo, que some no fundo do sistema.
struct AlbumTintBackground: View {
    let tint: Color?

    var body: some View {
        ZStack {
            Color(.systemBackground)
            if let tint {
                LinearGradient(
                    stops: [.init(color: tint, location: 0), .init(color: tint.opacity(0), location: 0.7)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
    }
}

/// Selo de formato sobre a capa nas grades da Biblioteca e do Estúdio.
struct ArtworkFormatBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .padding(8)
    }
}

/// Formata o rodapé de contagem e duração total dos álbuns (ex.: "16 músicas, 47 minutos").
/// Álbuns curtos com duração positiva abaixo de 30s exibem "1 minuto" em vez de "0 minutos".
enum AlbumFooterFormatter {
    static func format(trackCount: Int, totalDurationSeconds: Double) -> String {
        let songs = trackCount == 1 ? "1 música" : "\(trackCount) músicas"
        guard totalDurationSeconds.isFinite, totalDurationSeconds > 0 else { return songs }
        let minutes = Int((totalDurationSeconds / 60).rounded())
        if minutes >= 60 {
            return "\(songs), \(minutes / 60) h \(minutes % 60) min"
        }
        let clamped = max(minutes, 1)
        return "\(songs), \(clamped) \(clamped == 1 ? "minuto" : "minutos")"
    }

    static func format(trackCount: Int, durations: [Double?]) -> String {
        let total = durations.compactMap { $0 }.filter { $0.isFinite && $0 > 0 }.reduce(0, +)
        return format(trackCount: trackCount, totalDurationSeconds: total)
    }
}
