import UIKit
import XCTest
@testable import Octo

/// Cronometra o trabalho com as capas usando o código do próprio app.
///
/// Só mede, não reprova por lentidão: o Mac do GitHub varia de uma execução para outra e não é um
/// iPhone. Servem para comparar os números entre si e entre commits. Rodam só pela opção
/// "desempenho" do workflow de testes, compilados em Release: em Debug os laços ficam muito mais
/// lentos do que no app instalado.
@MainActor
final class ArtworkTimingTests: XCTestCase {
    private static let coverSides = [1000, 3000]
    private static let repetitions = 15
    private var dir: URL!

    override func setUp() async throws {
        try await super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OctoTempo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for side in Self.coverSides {
            let data = try XCTUnwrap(Self.makeCover(side: side).jpegData(compressionQuality: 0.9))
            try data.write(to: coverURL(side))
        }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
        try await super.tearDown()
    }

    /// Só a escolha da cor marcante.
    func testCoverColor() throws {
        for size in [ArtworkSize.thumb, .full] {
            let image = try XCTUnwrap(ArtworkStore.decodeThumbnail(at: coverURL(3000), size: size)).image
            try measure("Escolher a cor (capa em \(size.rawValue) px)") {
                XCTAssertNotNil(ArtworkTint.color(from: image))
            }
        }
    }

    /// Cor, desfoque e versão clara do fundo: o que é feito uma vez por capa.
    func testBlurredBackdrop() async throws {
        for size in [ArtworkSize.thumb, .full] {
            let cover = try XCTUnwrap(ArtworkStore.decodeThumbnail(at: coverURL(3000), size: size)).image
            let cg = try XCTUnwrap(cover.cgImage)
            // O resultado fica guardado na própria imagem: cada repetição precisa de uma nova.
            // A primeira também paga a preparação do Core Image, por isso fica fora da conta.
            _ = await ArtworkBackdrop.prepare(UIImage(cgImage: cg))
            var times: [Double] = []
            for _ in 0..<Self.repetitions {
                let image = UIImage(cgImage: cg)
                let start = DispatchTime.now().uptimeNanoseconds
                let backdrop = await ArtworkBackdrop.prepare(image)
                times.append(Self.milliseconds(since: start))
                XCTAssertNotNil(backdrop.soft)
            }
            report("Cor + desfoque completo (capa em \(size.rawValue) px)", times)
        }
    }

    /// Ler o arquivo e reduzir, em cada tamanho usado pelo app.
    func testOpeningCoverFile() throws {
        for side in Self.coverSides {
            for size in ArtworkSize.allCases {
                try measure("Abrir JPEG de \(side) px em \(size.rawValue) px") {
                    XCTAssertNotNil(ArtworkStore.decodeThumbnail(at: coverURL(side), size: size))
                }
            }
        }
    }

    /// Leitura na thread da tela: 10 linhas novas da Busca e a capa cheia ao abrir o Estúdio.
    func testReadsThatBlockTheScreen() throws {
        let filename = coverURL(3000).lastPathComponent
        let store = ArtworkStore(directory: dir)
        try measure("Tela parada: 10 miniaturas sem cache (Busca)") {
            for _ in 0..<10 {
                store.removeAll()
                XCTAssertNotNil(store.imageSync(for: filename, size: .thumb))
            }
        }
        try measure("Tela parada: capa cheia sem cache (Estúdio)") {
            store.removeAll()
            XCTAssertNotNil(store.imageSync(for: filename, size: .full))
        }
    }

    // MARK: - Medição

    private func measure(_ name: String, _ work: () throws -> Void) throws {
        try autoreleasepool { try work() }
        var times: [Double] = []
        for _ in 0..<Self.repetitions {
            let start = DispatchTime.now().uptimeNanoseconds
            try autoreleasepool { try work() }
            times.append(Self.milliseconds(since: start))
        }
        report(name, times)
    }

    /// O workflow procura as linhas "TEMPO|" para montar a tabela do resumo.
    private func report(_ name: String, _ times: [Double]) {
        let sorted = times.sorted()
        print(String(format: "\nTEMPO|%@|%.2f|%.2f|", name, sorted[sorted.count / 2], sorted[sorted.count - 1]))
    }

    private static func milliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func coverURL(_ side: Int) -> URL { dir.appendingPathComponent("capa-\(side).jpg") }

    /// Capa de manchas coloridas, sempre a mesma: uma cor lisa abriria rápido demais.
    private static func makeCover(side: Int) -> UIImage {
        var seed: UInt64 = 42
        func random() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat(seed >> 40) / CGFloat(1 << 24)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let length = CGFloat(side)
        return UIGraphicsImageRenderer(size: CGSize(width: length, height: length), format: format).image { context in
            for _ in 0..<2000 {
                UIColor(hue: random(), saturation: random(), brightness: random(), alpha: 0.6).setFill()
                let diameter = length * (0.02 + random() * 0.1)
                context.cgContext.fillEllipse(in: CGRect(
                    x: random() * length, y: random() * length, width: diameter, height: diameter
                ))
            }
        }
    }
}
