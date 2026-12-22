import AVFoundation
import os
import UIKit
import XCTest
@testable import Octo

/// Players do Estúdio (Stems e 7.1.4): trocas durante o carregamento e falhas.
@MainActor
final class StudioPlayerTests: PlayerTestCase {

    /// Carregamentos que só terminam quando o teste manda.
    @MainActor
    private final class Loads {
        private var waiting: [String: CheckedContinuation<StemsPlayer.LoadedStems, Error>] = [:]

        func start(_ track: StemsTrack) async throws -> StemsPlayer.LoadedStems {
            try await withCheckedThrowingContinuation { waiting[track.id] = $0 }
        }

        func isWaiting(_ track: StemsTrack) -> Bool { waiting[track.id] != nil }

        func finish(_ track: StemsTrack, with result: Result<StemsPlayer.LoadedStems, Error>) {
            waiting.removeValue(forKey: track.id)?.resume(with: result)
        }
    }

    private struct LoadError: LocalizedError {
        var errorDescription: String? { "Arquivo quebrado" }
    }

    /// A faixa não segura o arquivo de onde veio: sem guardar os dois, copiar o som dela falha (-11800).
    private var silenceAsset: AVURLAsset!
    private var silence: AVAssetTrack!
    private var loads: Loads!
    private var player: StemsPlayer!

    override func setUp() async throws {
        try await super.setUp()
        // Composição vazia falha no AVPlayer real: cada stem leva silêncio de verdade.
        let url = dir.appendingPathComponent("silencio.wav")
        try Self.silentWAV(seconds: 30).write(to: url)
        silenceAsset = AVURLAsset(url: url)
        silence = try await silenceAsset.loadTracks(withMediaType: .audio).first
        let loads = Loads()
        self.loads = loads
        player = StemsPlayer(sessionCoordinator: coordinator) { try await loads.start($0) }
    }

    override func tearDown() async throws {
        player.forgetAll()
        player = nil
        try await super.tearDown()
    }

    private func stems(_ title: String) -> StemsTrack {
        let id = UUID().uuidString // a mistura é salva por id: não pode vazar entre testes
        addTeardownBlock { await MainActor.run { StemsMixStore.save(StemsMix(), for: id) } }
        return StemsTrack(item: DriveItem(
            id: id, name: "\(title) [stems].m4a", mimeType: "audio/mp4", size: 1, folderName: nil, metaTitle: title
        ))
    }

    private func loaded(_ track: StemsTrack, groups names: [String]) throws -> StemsPlayer.LoadedStems {
        let composition = AVMutableComposition()
        var tracks: [Int: AVMutableCompositionTrack] = [:]
        var groups: [StemsManifest.Group] = []
        for (i, name) in names.enumerated() {
            let audio = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
            try audio.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: 30, preferredTimescale: 8_000)), of: silence, at: .zero)
            tracks[i] = audio
            groups.append(.init(nome: name, stems: [.init(id: name, nome: name, faixa: i, db: nil)]))
        }
        return StemsPlayer.LoadedStems(
            track: track,
            manifest: StemsManifest(versao: 1, grupos: groups, descartados: nil),
            compositionTracks: tracks,
            duration: 30,
            item: AVPlayerItem(asset: composition)
        )
    }

    // MARK: - Stems

    func testStaleStemsLoadDoesNotReplaceNewTrack() async throws {
        let a = stems("A"), b = stems("B")
        player.play(a, in: [a, b])
        await wait("carga de A") { self.loads.isWaiting(a) }
        player.play(b, in: [a, b])
        await wait("carga de B") { self.loads.isWaiting(b) }

        loads.finish(a, with: .success(try loaded(a, groups: ["Voz"])))
        await settle()
        XCTAssertTrue(player.isLoading)
        XCTAssertEqual(player.current?.id, b.id)

        loads.finish(b, with: .success(try loaded(b, groups: ["Baixo"])))
        await wait("B pronta") { self.player.isReady }
        XCTAssertEqual(player.manifest?.grupos.map(\.nome), ["Baixo"])
        XCTAssertTrue(player.isPlaying)
    }

    /// Mexer no mixer enquanto a próxima música carrega gravava a mistura na música errada.
    func testMixEditedWhileLoadingIsNotSavedOnNewTrack() async throws {
        let a = stems("A"), b = stems("B")
        var savedB = StemsMix()
        savedB.muted = ["Baixo"]
        StemsMixStore.save(savedB, for: b.id)

        let loadedA = try loaded(a, groups: ["Voz"])
        player.play(a, in: [a, b])
        await wait("carga de A") { self.loads.isWaiting(a) }
        loads.finish(a, with: .success(loadedA))
        await wait("A pronta") { self.player.isReady }

        player.play(b, in: [a, b])
        player.toggleGroup(loadedA.manifest.grupos[0])
        player.setGroupGain(0.4, for: loadedA.manifest.grupos[0])
        XCTAssertEqual(StemsMixStore.load(for: b.id), savedB)

        await wait("carga de B") { self.loads.isWaiting(b) }
        loads.finish(b, with: .success(try loaded(b, groups: ["Baixo", "Voz"])))
        await wait("B pronta") { self.player.isReady }
        XCTAssertEqual(player.mix, savedB)
    }

    func testStemsLoadFailureShowsErrorAndDoesNotPlay() async {
        let track = stems("Quebrada")
        player.play(track, in: [track])
        await wait("carga") { self.loads.isWaiting(track) }
        loads.finish(track, with: .failure(LoadError()))
        await wait("falha") { !self.player.isLoading }

        XCTAssertEqual(player.errorMessage, "Arquivo quebrado")
        player.resume()
        XCTAssertFalse(player.isPlaying)
    }

    /// Dar play na biblioteca enquanto os stems carregam: só um dos dois pode tocar.
    func testLibraryPlayerTakesOverWhileStemsLoad() async throws {
        let main = makePlayer()
        player.mainPlayer = main
        let track = stems("A")
        player.play(track, in: [track])
        await wait("carga") { self.loads.isWaiting(track) }

        main.router.activate(main)
        await settle()
        loads.finish(track, with: .success(try loaded(track, groups: ["Voz"])))
        await settle()

        XCTAssertTrue(main.router.isActive(main))
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.hasPlayerItem)
    }

    /// Ler a capa grande ao abrir a música parava a tela durante a animação do player.
    func testCoverLoadsInBackgroundAndClears() async throws {
        let folder = dir.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor.purple.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        try XCTUnwrap(picture.jpegData(compressionQuality: 0.9)).write(to: folder.appendingPathComponent("capa.jpg"))
        var item = stems("Com capa").item
        item.artworkFilename = "capa.jpg"
        let track = StemsTrack(item: item)
        player.offline = offline

        player.play(track, in: [track])
        XCTAssertNil(player.artwork, "a capa foi lida na thread da tela")
        await wait("capa") { self.player.artwork != nil }

        player.forgetAll()
        XCTAssertNil(player.artwork)
    }

    func testLoadStemsRunsOffMainActorAndBuildsComposition() async throws {
        let wavURL = dir.appendingPathComponent("off-main-\(UUID().uuidString).wav")
        try Self.silentWAV(seconds: 0.5).write(to: wavURL)
        let track = stems("Faixa Off-Main")

        let observedMainThread = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let loaded = try await StemsPlayer.loadStems(for: track, from: wavURL) { _ in
            observedMainThread.withLock { $0 = Thread.isMainThread }
        }

        XCTAssertEqual(observedMainThread.withLock { $0 }, false)
        XCTAssertEqual(loaded.track.id, track.id)
        XCTAssertEqual(loaded.compositionTracks.count, 1)
        XCTAssertEqual(loaded.manifest, StemsManifest.fallback(audioTrackCount: 1))
        XCTAssertGreaterThan(loaded.duration, 0)
        XCTAssertNil(loaded.warning)
    }

    func testLoadStemsCancelsDuringOffMainCompositionLoading() async throws {
        let wavURL = dir.appendingPathComponent("cancel-\(UUID().uuidString).wav")
        try Self.silentWAV(seconds: 0.5).write(to: wavURL)
        let track = stems("Faixa Cancelada")

        // 1. Tarefa já cancelada antes de iniciar.
        let preCancelledTask = Task<StemsPlayer.LoadedStems, Error> {
            try await StemsPlayer.loadStems(for: track, from: wavURL)
        }
        preCancelledTask.cancel()
        do {
            _ = try await preCancelledTask.value
            XCTFail("Esperava CancellationError para tarefa pré-cancelada.")
        } catch is CancellationError {
            // Esperado.
        }

        // 2. Cancelamento durante a inserção de faixas fora da main actor.
        let (readyStream, readyContinuation) = AsyncStream<Void>.makeStream()
        let taskBox = OSAllocatedUnfairLock<Task<StemsPlayer.LoadedStems, Error>?>(initialState: nil)
        defer { taskBox.withLock { $0 = nil } }
        let invokedBeforeInsert = OSAllocatedUnfairLock(initialState: false)

        let task = Task<StemsPlayer.LoadedStems, Error> {
            for await _ in readyStream { break }
            return try await StemsPlayer.loadStems(for: track, from: wavURL) { _ in
                invokedBeforeInsert.withLock { $0 = true }
                taskBox.withLock { $0?.cancel() }
            }
        }
        taskBox.withLock { $0 = task }
        readyContinuation.yield()
        readyContinuation.finish()

        do {
            _ = try await task.value
            XCTFail("Esperava CancellationError ao cancelar durante a montagem da composição.")
        } catch is CancellationError {
            XCTAssertTrue(invokedBeforeInsert.withLock { $0 })
        }
    }

    func testPartialLoadWarningMessagesAndNonisolatedAccess() async {
        let stem1 = StemsManifest.Stem(id: "s1", nome: "Voz", faixa: 0, db: nil)
        let stem2 = StemsManifest.Stem(id: "s2", nome: "Bateria", faixa: 1, db: nil)
        let stem3 = StemsManifest.Stem(id: "s3", nome: "Baixo", faixa: 2, db: nil)
        let stem4 = StemsManifest.Stem(id: "s4", nome: "Guitarra", faixa: 3, db: nil)

        let results = await Task.detached {
            (
                none: StemsPlayer.partialLoadWarning(for: [], failedTrackCount: 0),
                oneStem: StemsPlayer.partialLoadWarning(for: [stem1], failedTrackCount: 1),
                twoStems: StemsPlayer.partialLoadWarning(for: [stem1, stem2], failedTrackCount: 2),
                fourStems: StemsPlayer.partialLoadWarning(for: [stem1, stem2, stem3, stem4], failedTrackCount: 4),
                oneTrack: StemsPlayer.partialLoadWarning(for: [], failedTrackCount: 1),
                threeTracks: StemsPlayer.partialLoadWarning(for: [], failedTrackCount: 3)
            )
        }.value

        XCTAssertNil(results.none)
        XCTAssertEqual(results.oneStem, "1 stem não pôde ser carregado e foi ocultado (Voz).")
        XCTAssertEqual(results.twoStems, "2 stems não puderam ser carregados e foram ocultados (Voz, Bateria).")
        XCTAssertEqual(results.fourStems, "4 stems não puderam ser carregados e foram ocultados (Voz, Bateria, Baixo…).")
        XCTAssertEqual(results.oneTrack, "1 faixa de áudio não pôde ser carregada.")
        XCTAssertEqual(results.threeTracks, "3 faixas de áudio não puderam ser carregadas.")
    }

    // MARK: - 7.1.4

    func testSurroundEngineFailureStopsAndShowsError() throws {
        func file(channels: AVAudioChannelCount) throws -> URL {
            let url = dir.appendingPathComponent("\(channels).caf")
            let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
            let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 512))
            buffer.frameLength = 512
            try file.write(from: buffer)
            return url
        }
        let reader = try Merged714Reader(base: try file(channels: 8), heights: try file(channels: 4), chunk: 256)
        let pair = Surround714Pair(
            key: "Faixa",
            base: DriveItem(id: "base", name: "Faixa [7.1.4 base].flac", mimeType: "audio/flac", size: 1, folderName: nil),
            heights: DriveItem(id: "alturas", name: "Faixa [7.1.4 alturas].flac", mimeType: "audio/flac", size: 1, folderName: nil)
        )
        let surround = Surround714Player()
        surround.engineStarter = { _ in throw LoadError() }
        surround.finishLoading(pair, reader: reader, autoplay: false)
        surround.resume()

        XCTAssertFalse(surround.isPlaying)
        XCTAssertFalse(surround.hasActiveTimerForTesting)
        XCTAssertNotNil(surround.errorMessage)
    }
}
