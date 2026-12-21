import Foundation
import os
import XCTest
@testable import Octo

final class ExternalImportTests: XCTestCase {

    private func makeTempDirectory(prefix: String = "OctoExternalImportTests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func makeTestOfflineManager(
        fileCopier: @escaping @Sendable (URL, URL) throws -> Void = { src, dst in
            try LinkedFoldersManager.coordinatedCopy(from: src, to: dst)
        }
    ) throws -> (manager: OfflineManager, root: URL, docs: URL, cleanup: @MainActor () -> Void) {
        let root = try makeTempDirectory()
        let docs = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("AppSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)

        let manager = OfflineManager(
            documentsDir: docs,
            appSupportDir: support,
            scanOnInit: false,
            fileCopier: fileCopier
        )
        let cleanup: @MainActor () -> Void = {
            manager.flushIndex()
            try? FileManager.default.removeItem(at: root)
        }
        return (manager, root, docs, cleanup)
    }

    // MARK: - Enumeração de placeholders .icloud e filtro de dotfiles

    func testCollectImportableAudioFilesRecognizesICloudPlaceholdersAndIgnoresDotfiles() async throws {
        let fm = FileManager.default
        let root = try makeTempDirectory()
        defer { try? fm.removeItem(at: root) }

        let subDir = root.appendingPathComponent("CD 1", isDirectory: true)
        let hiddenDir = root.appendingPathComponent(".PastaOculta", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: hiddenDir, withIntermediateDirectories: true)

        // Arquivos válidos (placeholders .icloud e arquivos locais)
        try Data("stub".utf8).write(to: root.appendingPathComponent(".01 Abertura.flac.icloud"))
        try Data("local".utf8).write(to: root.appendingPathComponent("02 Local.m4a"))
        try Data("stub".utf8).write(to: root.appendingPathComponent(".03 Bonus.WAV.icloud"))
        try Data("stub".utf8).write(to: subDir.appendingPathComponent(".04 Subfaixa.mp3.icloud"))
        try Data("local".utf8).write(to: subDir.appendingPathComponent("05 Sublocal.flac"))

        // Arquivos que devem ser ignorados (dotfiles comuns, não-áudio e pasta oculta)
        try Data("meta".utf8).write(to: root.appendingPathComponent(".DS_Store"))
        try Data("hidden".utf8).write(to: root.appendingPathComponent(".oculta.flac"))
        try Data("deg".utf8).write(to: root.appendingPathComponent(".icloud"))
        try Data("deg".utf8).write(to: root.appendingPathComponent("..icloud"))
        try Data("img".utf8).write(to: root.appendingPathComponent(".capa.jpg.icloud"))
        try Data("txt".utf8).write(to: root.appendingPathComponent("leia-me.txt"))
        try Data("hidden".utf8).write(to: hiddenDir.appendingPathComponent("06 Ignorada.flac"))

        let collected = await Task.detached(priority: .userInitiated) {
            OfflineManager.collectImportableAudioFiles(in: root)
        }.value

        struct Snapshot: Equatable {
            let name: String
            let relativeDir: String
            let isCloudOnly: Bool
        }
        XCTAssertEqual(
            collected.map { Snapshot(name: $0.url.lastPathComponent, relativeDir: $0.relativeDir, isCloudOnly: $0.isCloudOnly) },
            [
                Snapshot(name: "01 Abertura.flac", relativeDir: "", isCloudOnly: true),
                Snapshot(name: "02 Local.m4a", relativeDir: "", isCloudOnly: false),
                Snapshot(name: "03 Bonus.WAV", relativeDir: "", isCloudOnly: true),
                Snapshot(name: "04 Subfaixa.mp3", relativeDir: "CD 1", isCloudOnly: true),
                Snapshot(name: "05 Sublocal.flac", relativeDir: "CD 1", isCloudOnly: false)
            ]
        )
        // Placeholders .icloud devem virar a URL lógica (sem ponto inicial nem sufixo .icloud).
        XCTAssertEqual(collected[0].url.standardizedFileURL.path, root.appendingPathComponent("01 Abertura.flac").standardizedFileURL.path)
        XCTAssertEqual(collected[3].url.standardizedFileURL.path, subDir.appendingPathComponent("04 Subfaixa.mp3").standardizedFileURL.path)
    }

    func testCollectImportableAudioFilesRespectsMaxDepthOfSixLevels() async throws {
        let fm = FileManager.default
        let root = try makeTempDirectory()
        defer { try? fm.removeItem(at: root) }

        var level6 = root
        for level in 1...6 {
            level6.appendPathComponent("L\(level)", isDirectory: true)
        }
        let level7 = level6.appendingPathComponent("L7", isDirectory: true)
        try fm.createDirectory(at: level7, withIntermediateDirectories: true)

        try Data("stub".utf8).write(to: level6.appendingPathComponent(".ok.flac.icloud"))
        try Data("stub".utf8).write(to: level7.appendingPathComponent(".profunda.flac.icloud"))

        let collected = await Task.detached(priority: .userInitiated) {
            OfflineManager.collectImportableAudioFiles(in: root)
        }.value

        XCTAssertEqual(collected.count, 1)
        XCTAssertEqual(collected.first?.url.lastPathComponent, "ok.flac")
        XCTAssertEqual(collected.first?.relativeDir, "L1/L2/L3/L4/L5/L6")
        XCTAssertEqual(collected.first?.isCloudOnly, true)
    }

    // MARK: - Importação de pasta só com placeholders .icloud

    @MainActor
    func testImportExternalFilesFromCloudOnlyFolderCopiesLogicalURLs() async throws {
        let fm = FileManager.default
        let recordedSources = OSAllocatedUnfairLock(initialState: [URL]())

        let env = try makeTestOfflineManager { src, dst in
            recordedSources.withLock { $0.append(src) }
            try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("conteudo-baixado-\(src.lastPathComponent)".utf8).write(to: dst)
        }
        defer { env.cleanup() }

        let externalRoot = try makeTempDirectory(prefix: "OctoCloudFolder")
        defer { try? fm.removeItem(at: externalRoot) }
        let albumFolder = externalRoot.appendingPathComponent("Album Nuvem", isDirectory: true)
        let disc2 = albumFolder.appendingPathComponent("CD 2", isDirectory: true)
        try fm.createDirectory(at: disc2, withIntermediateDirectories: true)

        try Data("stub".utf8).write(to: albumFolder.appendingPathComponent(".01 Intro.flac.icloud"))
        try Data("stub".utf8).write(to: disc2.appendingPathComponent(".02 Final.m4a.icloud"))
        try Data("meta".utf8).write(to: albumFolder.appendingPathComponent(".DS_Store"))

        await env.manager.importExternalFiles([albumFolder])

        let sources = recordedSources.withLock { $0 }
        XCTAssertEqual(
            sources.map(\.lastPathComponent),
            ["01 Intro.flac", "02 Final.m4a"]
        )

        let importedDir = env.docs.appendingPathComponent("Importadas/Album Nuvem", isDirectory: true)
        XCTAssertTrue(fm.fileExists(atPath: importedDir.appendingPathComponent("01 Intro.flac").path))
        XCTAssertTrue(fm.fileExists(atPath: importedDir.appendingPathComponent("CD 2/02 Final.m4a").path))

        XCTAssertEqual(env.manager.importNotice?.kind, .done)
        XCTAssertEqual(env.manager.importNotice?.title, "2 músicas importadas")
    }

    // MARK: - Fila serial FIFO e proteção contra sobrescrita concorrente

    @MainActor
    func testConcurrentImportExternalFilesSerializesFIFOAndPreventsOverwrite() async throws {
        let fm = FileManager.default
        struct CopyMetrics: Sendable {
            var active = 0
            var maxConcurrent = 0
            var sourceOrder: [String] = []
        }
        let metrics = OSAllocatedUnfairLock(initialState: CopyMetrics())

        let env = try makeTestOfflineManager { src, dst in
            metrics.withLock { state in
                state.active += 1
                state.maxConcurrent = max(state.maxConcurrent, state.active)
                state.sourceOrder.append(src.standardizedFileURL.path)
            }
            defer {
                metrics.withLock { $0.active -= 1 }
            }
            // Simula cópia demorada para expor qualquer corrida sem fila serial.
            Thread.sleep(forTimeInterval: 0.05)
            try LinkedFoldersManager.coordinatedCopy(from: src, to: dst)
        }
        defer { env.cleanup() }

        let externalRoot = try makeTempDirectory(prefix: "OctoConcurrentImport")
        defer { try? fm.removeItem(at: externalRoot) }
        let dirA = externalRoot.appendingPathComponent("OrigemA", isDirectory: true)
        let dirB = externalRoot.appendingPathComponent("OrigemB", isDirectory: true)
        try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)

        let sourceA = dirA.appendingPathComponent("Faixa.flac")
        let sourceB = dirB.appendingPathComponent("Faixa.flac")
        try Data("versao-A".utf8).write(to: sourceA)
        try Data("versao-B-diferente".utf8).write(to: sourceB)

        let manager = env.manager
        let first = Task { @MainActor in
            await manager.importExternalFiles([sourceA])
        }
        let second = Task { @MainActor in
            await manager.importExternalFiles([sourceB])
        }
        await first.value
        await second.value

        let recorded = metrics.withLock { $0 }
        XCTAssertEqual(recorded.maxConcurrent, 1)
        XCTAssertEqual(
            recorded.sourceOrder,
            [sourceA.standardizedFileURL.path, sourceB.standardizedFileURL.path]
        )

        let importDir = env.docs.appendingPathComponent("Importadas", isDirectory: true)
        let dest1 = importDir.appendingPathComponent("Faixa.flac")
        let dest2 = importDir.appendingPathComponent("Faixa (2).flac")
        XCTAssertTrue(fm.fileExists(atPath: dest1.path))
        XCTAssertTrue(fm.fileExists(atPath: dest2.path))
        XCTAssertEqual(try Data(contentsOf: dest1), Data("versao-A".utf8))
        XCTAssertEqual(try Data(contentsOf: dest2), Data("versao-B-diferente".utf8))
        XCTAssertEqual(env.manager.importNotice?.kind, .done)
        XCTAssertEqual(env.manager.importNotice?.title, "2 músicas importadas")
    }

    // MARK: - Reserva de destino e deduplicação por mesmo nome e tamanho

    @MainActor
    func testReserveImportDestinationPreventsCollisionAndPreservesDeduplication() throws {
        let fm = FileManager.default
        let env = try makeTestOfflineManager()
        defer { env.cleanup() }

        let externalRoot = try makeTempDirectory(prefix: "OctoReserveDest")
        defer { try? fm.removeItem(at: externalRoot) }
        let importDir = env.docs.appendingPathComponent("Importadas", isDirectory: true)
        try fm.createDirectory(at: importDir, withIntermediateDirectories: true)

        let source1 = externalRoot.appendingPathComponent("Faixa.flac")
        try Data("12345678".utf8).write(to: source1)

        // Enquanto o primeiro destino está reservado (cópia em andamento), a segunda reserva
        // precisa escolher "Faixa (2).flac" em vez de colidir ou descartar como duplicata.
        let reserved1 = try XCTUnwrap(env.manager.reserveImportDestination(for: source1, in: importDir))
        let reserved2 = try XCTUnwrap(env.manager.reserveImportDestination(for: source1, in: importDir))
        XCTAssertEqual(reserved1.lastPathComponent, "Faixa.flac")
        XCTAssertEqual(reserved2.lastPathComponent, "Faixa (2).flac")

        try Data("12345678".utf8).write(to: reserved1)
        env.manager.releaseImportDestination(reserved1)
        env.manager.releaseImportDestination(reserved2)

        // Já gravado no disco com mesmo nome e mesmo tamanho: deduplica retornando nil.
        XCTAssertNil(env.manager.reserveImportDestination(for: source1, in: importDir))

        // Mesmo nome com tamanho diferente: escolhe "Faixa (2).flac".
        let sourceDifferentSize = externalRoot.appendingPathComponent("sub/Faixa.flac")
        try fm.createDirectory(at: sourceDifferentSize.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("1234567890123456".utf8).write(to: sourceDifferentSize)
        let reserved3 = try XCTUnwrap(env.manager.reserveImportDestination(for: sourceDifferentSize, in: importDir))
        XCTAssertEqual(reserved3.lastPathComponent, "Faixa (2).flac")
        env.manager.releaseImportDestination(reserved3)
    }

    // MARK: - Preservação do fluxo de Documents/Inbox

    @MainActor
    func testImportExternalFilesPreservesInboxMoveBehavior() async throws {
        let fm = FileManager.default
        let env = try makeTestOfflineManager()
        defer { env.cleanup() }

        let inboxDir = env.docs.appendingPathComponent("Inbox", isDirectory: true)
        try fm.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        let inboxFile = inboxDir.appendingPathComponent("AirDrop.flac")
        try Data("audio-airdrop".utf8).write(to: inboxFile)

        await env.manager.importExternalFiles([inboxFile])

        let movedFile = env.docs.appendingPathComponent("Importadas/AirDrop.flac")
        XCTAssertTrue(fm.fileExists(atPath: movedFile.path))
        XCTAssertFalse(fm.fileExists(atPath: inboxFile.path))
        XCTAssertEqual(try Data(contentsOf: movedFile), Data("audio-airdrop".utf8))
        XCTAssertEqual(env.manager.importNotice?.kind, .done)
    }
}
