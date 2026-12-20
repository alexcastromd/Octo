import Foundation
import Observation

/// Progresso dos downloads publicado SEPARADO do OfflineManager (mesma ideia do PlaybackClock e ChannelMeter).
///
/// O progresso muda a cada 1% durante o download. Mantido em um modelo `@Observable` dedicado,
/// apenas as subviews de progresso no Drive observam este objeto, sem invalidar as telas da biblioteca.
@MainActor
@Observable
final class DownloadProgressStore {
    private(set) var progressByID: [String: Double] = [:]

    func progress(for id: String) -> Double? {
        progressByID[id]
    }

    func isDownloading(_ id: String) -> Bool {
        progressByID[id] != nil
    }

    func setProgress(_ fraction: Double, for id: String) {
        guard progressByID[id] != fraction else { return }
        progressByID[id] = fraction
    }

    func clearProgress(for id: String) {
        guard progressByID[id] != nil else { return }
        progressByID.removeValue(forKey: id)
    }

    func clearAll() {
        guard !progressByID.isEmpty else { return }
        progressByID.removeAll()
    }
}
