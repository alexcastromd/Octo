import Foundation
import ImageIO
import UIKit

/// Tamanho em que a capa é decodificada. Uma capa de 3000 px ocupa ~36 MB decodificada:
/// para uma linha de 46 pt basta uma miniatura de ~160 px (~100 KB).
enum ArtworkSize: Int, CaseIterable, Sendable {
    /// Linhas de lista, mini player, fila (até ~50 pt).
    case thumb = 160
    /// Grade de álbuns e capas médias (até ~250 pt).
    case medium = 720
    /// Player e cabeçalho do álbum.
    case full = 1400
}

/// Repositório de capas com `NSCache` limitado em bytes, limpeza em avisos de memória,
/// decodificação com downsampling via ImageIO fora da thread principal e deduplicação
/// de carregamentos simultâneos para a mesma chave (arquivo + tamanho).
final class ArtworkStore: @unchecked Sendable {
    /// Limite padrão de memória decodificada em cache (50 MB).
    static let defaultCostLimit = 50 * 1024 * 1024

    typealias ThumbnailDecoder = @Sendable (URL, ArtworkSize) -> (image: UIImage, cost: Int)?

    private final class InFlightLoad: @unchecked Sendable {
        let id: UUID
        let task: Task<UIImage?, Never>
        let generation: UInt64
        var waiters: Int

        init(id: UUID, task: Task<UIImage?, Never>, generation: UInt64, waiters: Int) {
            self.id = id
            self.task = task
            self.generation = generation
            self.waiters = waiters
        }
    }

    private final class WaiterState: @unchecked Sendable {
        var released = false
    }

    private let directory: URL
    private let baseCostLimit: Int
    private let cache: NSCache<NSString, UIImage>
    private let notificationCenter: NotificationCenter
    private let decoder: ThumbnailDecoder
    private var memoryWarningObserver: NSObjectProtocol?

    private let lock = NSLock()
    private var inFlight: [String: InFlightLoad] = [:]
    private var generation: UInt64 = 0

    var totalCostLimit: Int {
        lock.lock()
        defer { lock.unlock() }
        return cache.totalCostLimit
    }

    init(
        directory: URL,
        costLimit: Int = ArtworkStore.defaultCostLimit,
        notificationCenter: NotificationCenter = .default,
        decoder: @escaping ThumbnailDecoder = ArtworkStore.decodeThumbnail
    ) {
        self.directory = directory
        self.baseCostLimit = max(1, costLimit)
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = self.baseCostLimit
        self.cache = cache
        self.notificationCenter = notificationCenter
        self.decoder = decoder

        // Em aviso de memória do sistema, descarta os bitmaps decodificados imediatamente
        // para reduzir o risco de encerramento por Jetsam em bibliotecas grandes.
        self.memoryWarningObserver = notificationCenter.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.removeAll()
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            notificationCenter.removeObserver(observer)
        }
    }

    /// Chave inclui a faixa de pixels para miniaturas nunca sobrescreverem capas em tamanho cheio.
    static func cacheKey(for filename: String, size: ArtworkSize) -> String {
        "\(filename)@\(size.rawValue)"
    }

    /// Consulta apenas em memória (sem I/O de disco nem decodificação).
    func cachedImage(for filename: String?, size: ArtworkSize = .full) -> UIImage? {
        guard let filename, !filename.isEmpty else { return nil }
        return cache.object(forKey: Self.cacheKey(for: filename, size: size) as NSString)
    }

    /// Leitura síncrona com fallback em disco (usada fora de `body`, ex.: `AudioPlayerManager`
    /// para `NowPlayingView` e `MPNowPlayingInfoCenter`).
    func imageSync(for filename: String?, size: ArtworkSize = .full) -> UIImage? {
        guard let filename, !filename.isEmpty else { return nil }
        let key = Self.cacheKey(for: filename, size: size)
        if let cached = cache.object(forKey: key as NSString) {
            return cached
        }
        let gen = currentGeneration()
        let url = directory.appendingPathComponent(filename)
        guard let decoded = decoder(url, size) else { return nil }
        storeIfCurrent(decoded.image, cost: decoded.cost, forKey: key, generation: gen)
        return decoded.image
    }

    /// Carrega e faz downsampling fora da thread principal, deduplicando pedidos
    /// concorrentes para a mesma chave e cancelando a decodificação se todos os
    /// chamadores saírem da tela.
    func loadImage(for filename: String?, size: ArtworkSize = .full) async -> UIImage? {
        guard let filename, !filename.isEmpty else { return nil }
        let key = Self.cacheKey(for: filename, size: size)
        if let cached = cache.object(forKey: key as NSString) {
            return cached
        }
        guard !Task.isCancelled else { return nil }

        let fileURL = directory.appendingPathComponent(filename)
        let entry = acquireLoad(forKey: key, fileURL: fileURL, size: size)
        let waiter = WaiterState()

        let image = await withTaskCancellationHandler {
            await entry.task.value
        } onCancel: {
            self.releaseWaiter(forKey: key, entry: entry, waiter: waiter, cancelIfUnused: true)
        }

        releaseWaiter(forKey: key, entry: entry, waiter: waiter, cancelIfUnused: false)
        return Task.isCancelled ? nil : image
    }

    /// Remove todas as faixas de tamanho de uma capa apagada ou regravada.
    func remove(filename: String) {
        let keys = ArtworkSize.allCases.map { Self.cacheKey(for: filename, size: $0) }
        var tasksToCancel: [Task<UIImage?, Never>] = []

        lock.lock()
        generation &+= 1
        for key in keys {
            if let entry = inFlight.removeValue(forKey: key) {
                tasksToCancel.append(entry.task)
            }
            cache.removeObject(forKey: key as NSString)
        }
        lock.unlock()

        for task in tasksToCancel {
            task.cancel()
        }
    }

    /// Limpa todo o cache em memória e cancela decodificações em andamento.
    func removeAll() {
        lock.lock()
        generation &+= 1
        let tasksToCancel = inFlight.values.map(\.task)
        inFlight.removeAll()
        cache.removeAllObjects()
        lock.unlock()

        for task in tasksToCancel {
            task.cancel()
        }
    }

    /// Ajusta o teto de memória do cache conforme o perfil energético/térmico ativo.
    /// Em estado térmico crítico, reduz o teto temporariamente e libera bitmaps decodificados;
    /// ao voltar para `.normal`, restaura o limite base original.
    func applyPowerProfile(_ profile: PowerProfile) {
        let targetLimit = max(1, Int((Double(baseCostLimit) * profile.artworkCacheCostLimitFactor).rounded()))
        lock.lock()
        cache.totalCostLimit = targetLimit
        lock.unlock()
        if profile == .critical {
            removeAll()
        }
    }

    /// Decodifica e reduz a imagem direto pelo ImageIO (o JPEG nem chega a ser aberto em
    /// tamanho cheio) e devolve o bitmap pronto para desenhar junto ao custo real em bytes.
    static func decodeThumbnail(at url: URL, size: ArtworkSize) -> (image: UIImage, cost: Int)? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: size.rawValue
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return (UIImage(cgImage: cg), cg.bytesPerRow * cg.height)
    }

    // MARK: - Helpers síncronos sob lock (evita chamar NSLock dentro de contexto async)

    private func currentGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    private func acquireLoad(forKey key: String, fileURL: URL, size: ArtworkSize) -> InFlightLoad {
        lock.lock()
        defer { lock.unlock() }

        if let existing = inFlight[key] {
            existing.waiters += 1
            return existing
        }

        let loadID = UUID()
        let loadGen = generation
        let decode = self.decoder
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> UIImage? in
            defer {
                self?.finishInFlight(key: key, id: loadID)
            }
            guard !Task.isCancelled else { return nil }
            guard let decoded = decode(fileURL, size) else { return nil }
            guard !Task.isCancelled else { return nil }
            self?.storeIfCurrent(decoded.image, cost: decoded.cost, forKey: key, generation: loadGen)
            return decoded.image
        }

        let created = InFlightLoad(id: loadID, task: task, generation: loadGen, waiters: 1)
        inFlight[key] = created
        return created
    }

    private func releaseWaiter(forKey key: String, entry: InFlightLoad, waiter: WaiterState, cancelIfUnused: Bool) {
        var shouldCancel = false

        lock.lock()
        if !waiter.released {
            waiter.released = true
            entry.waiters = max(0, entry.waiters - 1)
            if cancelIfUnused && entry.waiters == 0 {
                if inFlight[key]?.id == entry.id {
                    inFlight.removeValue(forKey: key)
                }
                shouldCancel = true
            }
        }
        lock.unlock()

        if shouldCancel {
            entry.task.cancel()
        }
    }

    private func finishInFlight(key: String, id: UUID) {
        lock.lock()
        if inFlight[key]?.id == id {
            inFlight.removeValue(forKey: key)
        }
        lock.unlock()
    }

    private func storeIfCurrent(_ image: UIImage, cost: Int, forKey key: String, generation expectedGeneration: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if generation == expectedGeneration {
            cache.setObject(image, forKey: key as NSString, cost: cost)
        }
    }
}

extension ArtworkStore: PowerAndMemoryClient {
    @MainActor
    func powerProfileDidChange(_ profile: PowerProfile) {
        applyPowerProfile(profile)
    }

    @MainActor
    func handleMemoryWarning() {
        removeAll()
    }
}
