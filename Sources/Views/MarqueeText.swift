import SwiftUI

/// Texto de uma linha que desliza quando não cabe, como o título no app Música: espera um pouco,
/// anda até o fim e recomeça. Com "Reduzir Movimento" fica parado e corta no meio.
struct MarqueeText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playerIsMorphing) private var isMorphing
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0

    /// Durante a abertura do player o texto fica parado: duas animações juntas engasgavam.
    private var slides: Bool { boxWidth > 0 && textWidth > boxWidth + 1 && !reduceMotion && !isMorphing }

    var body: some View {
        Text(text)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(slides ? 0 : 1)
            .background(alignment: .leading) {
                // Largura do texto inteiro, sem ocupar espaço.
                Text(text)
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .overlay(alignment: .leading) {
                if slides {
                    MarqueeTrack(text: text, width: textWidth)
                        .frame(width: boxWidth, alignment: .leading)
                        .clipped()
                        .mask {
                            // Some aos poucos na borda direita, em vez de cortar a letra.
                            HStack(spacing: 0) {
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 16)
                            }
                        }
                        // Outra música: começa do início.
                        .id("\(text)|\(textWidth)")
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isStaticText)
    }
}

private struct MarqueeTrack: View {
    let text: String
    let width: CGFloat
    @State private var moved = false
    private let gap: CGFloat = 48

    var body: some View {
        HStack(spacing: gap) {
            Text(text).lineLimit(1).fixedSize()
            Text(text).lineLimit(1).fixedSize()
        }
        .offset(x: moved ? -(width + gap) : 0)
        .animation(
            .linear(duration: Double(width + gap) / 32).delay(2.5).repeatForever(autoreverses: false),
            value: moved
        )
        .onAppear { moved = true }
    }
}
