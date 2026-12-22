import SwiftUI
import UIKit
import XCTest
@testable import Octo

/// Quanto processador o Palco aberto gasta: parado, como é hoje e sem a animação do brilho.
///
/// Só mede, não reprova. O simulador não mostra bateria nem GPU, então o número serve para comparar
/// as três situações entre si. A unidade é milissegundos de processador por segundo de tela aberta.
@MainActor
final class PalcoEnergyTests: XCTestCase {
    private static let labels = ["L", "R", "C", "LFE", "Ls", "Rs", "Rls", "Rrs", "Ltf", "Rtf", "Ltb", "Rtb"]
    private static let samples = 3

    func testStageCPU() async throws {
        try await measureStage("Palco parado (CPU por segundo)", updates: false, animated: true)
        try await measureStage("Palco tocando, como hoje (CPU por segundo)", updates: true, animated: true)
        try await measureStage("Palco tocando, sem animar o brilho (CPU por segundo)", updates: true, animated: false)
    }

    private func measureStage(_ name: String, updates: Bool, animated: Bool) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let meter = ChannelMeter()
        meter.update(Self.levels(step: 0))
        let stage = LiveChannelStage(
            meter: meter, labels: Self.labels, muted: [], isPlaying: true, onTap: { _ in }, onLongPress: { _ in }
        )
        .frame(width: 360, height: 360)
        .transaction { if !animated { $0.disablesAnimations = true } }

        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: stage)
        window.windowLevel = .alert
        window.isHidden = false
        defer { window.isHidden = true }

        // Níveis novos 15 vezes por segundo, como o medidor do app.
        let feed = Task { @MainActor in
            var step = 1
            while updates, !Task.isCancelled {
                meter.update(Self.levels(step: step))
                step += 1
                try? await Task.sleep(for: .milliseconds(66))
            }
        }
        defer { feed.cancel() }

        // A primeira montagem da tela fica fora da conta.
        try await Task.sleep(for: .milliseconds(700))
        var results: [Double] = []
        for _ in 0..<Self.samples {
            let cpu = Self.cpuMilliseconds()
            let start = DispatchTime.now().uptimeNanoseconds
            try await Task.sleep(for: .seconds(1))
            let seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
            results.append((Self.cpuMilliseconds() - cpu) / seconds)
        }
        let sorted = results.sorted()
        // O workflow procura as linhas "TEMPO|" para montar a tabela do resumo.
        print(String(format: "\nTEMPO|%@|%.2f|%.2f|", name, sorted[sorted.count / 2], sorted[sorted.count - 1]))
    }

    /// Sobe e desce como música, sempre igual.
    private static func levels(step: Int) -> [Float] {
        labels.indices.map { 0.55 + 0.35 * sin(Float(step) * 0.9 + Float($0) * 1.7) }
    }

    /// Processador usado por todas as threads do app até agora.
    private static func cpuMilliseconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let seconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
        let micros = Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec)
        return seconds * 1000 + micros / 1000
    }
}
