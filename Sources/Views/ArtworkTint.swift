import SwiftUI
import UIKit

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
