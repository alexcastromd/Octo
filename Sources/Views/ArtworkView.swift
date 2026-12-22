import SwiftUI
import UIKit

struct ArtworkView: View {
    @Environment(OfflineManager.self) private var offline: OfflineManager?

    private let staticImage: UIImage?
    private let filename: String?
    private let size: ArtworkSize
    let cornerRadius: CGFloat
    var symbolName: String = "music.note"

    @State private var loadedImage: UIImage?
    @State private var loadedKey: String?

    init(image: UIImage?, cornerRadius: CGFloat, symbolName: String = "music.note") {
        self.staticImage = image
        self.filename = nil
        self.size = .full
        self.cornerRadius = cornerRadius
        self.symbolName = symbolName
    }

    init(
        filename: String?,
        size: ArtworkSize = .full,
        cornerRadius: CGFloat,
        symbolName: String = "music.note",
        fallbackImage: UIImage? = nil
    ) {
        self.staticImage = fallbackImage
        self.filename = filename
        self.size = size
        self.cornerRadius = cornerRadius
        self.symbolName = symbolName
    }

    private var requestKey: String? {
        guard staticImage == nil, let filename, !filename.isEmpty else { return nil }
        return ArtworkStore.cacheKey(for: filename, size: size)
    }

    private var displayedImage: UIImage? {
        if let staticImage { return staticImage }
        if let cached = offline?.cachedArtworkImage(for: filename, size: size) { return cached }
        if let requestKey, loadedKey == requestKey { return loadedImage }
        // Capa grande ainda sendo lida: mostra a da grade em vez do quadrado cinza.
        if requestKey != nil, size == .full { return offline?.cachedArtworkPreview(for: filename) }
        return nil
    }

    var body: some View {
        // Sem capa: degradê cinza com a nota em branco (como o app Música), no lugar
        // do cinza chapado com o ícone escuro, que parecia espaço vazio.
        LinearGradient(
            colors: [Color(.systemGray4), Color(.systemGray2)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
            .overlay {
                if let image = displayedImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    GeometryReader { geo in
                        Image(systemName: symbolName == "square.stack.fill" ? "music.note" : symbolName)
                            .font(.system(size: geo.size.width * 0.36, weight: .regular))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .task(id: requestKey) {
                guard let requestKey, let filename, let offline else {
                    loadedImage = nil
                    loadedKey = nil
                    return
                }
                if let cached = offline.cachedArtworkImage(for: filename, size: size) {
                    loadedImage = cached
                    loadedKey = requestKey
                    return
                }
                let image = await offline.loadArtworkImage(for: filename, size: size)
                guard !Task.isCancelled else { return }
                loadedImage = image
                loadedKey = requestKey
            }
    }
}
