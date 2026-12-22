import AVFoundation
import Observation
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

    private func volume(for track: AVMutableCompositionTrack, in audioMix: AVAudioMix?) -> Float? {
        guard let params = audioMix?.inputParameters.first(where: { $0.trackID == track.trackID }) else {
            return nil
        }
        var startVolume: Float = -1
        guard params.getVolumeRamp(for: .zero, startVolume: &startVolume, endVolume: nil, timeRange: nil) else {
            return nil
        }
        return startVolume
    }

    func testPreviewGainUpdatesAudioMixWithoutMutatingMixOrObserving() async throws {
        let track = stems("Prévia")
        let loadedTrack = try loaded(track, groups: ["Voz principal", "Bateria"])
        let voz = loadedTrack.manifest.grupos[0]
        let vozStem = voz.stems[0]
        let vozTrack = try XCTUnwrap(loadedTrack.compositionTracks[0])
        let bateriaTrack = try XCTUnwrap(loadedTrack.compositionTracks[1])

        player.play(track, in: [track])
        await wait("carga") { self.loads.isWaiting(track) }
        loads.finish(track, with: .success(loadedTrack))
        await wait("pronta") { self.player.isReady }

        let mixInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = player.mix
        } onChange: {
            mixInvalidated.withLock { $0 = true }
        }

        player.previewGroupGain(0.5, for: voz)
        await settle()

        XCTAssertFalse(mixInvalidated.withLock { $0 })
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertFalse(player.hasEdits)
        XCTAssertEqual(player.groupGain(voz), 1.0, accuracy: 0.001)
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 0.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: bateriaTrack, in: loadedTrack.item.audioMix)), 1.0, accuracy: 0.001)

        player.previewStemGain(0.4, for: vozStem)
        await settle()

        XCTAssertFalse(mixInvalidated.withLock { $0 })
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertFalse(player.hasEdits)
        XCTAssertEqual(player.stemGain(vozStem), 1.0, accuracy: 0.001)
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 0.2, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: bateriaTrack, in: loadedTrack.item.audioMix)), 1.0, accuracy: 0.001)
    }

    func testCommitMixFoldsLiveOverridesIntoMixAndPersists() async throws {
        let track = stems("Commit Prévia")
        let loadedTrack = try loaded(track, groups: ["Voz principal", "Bateria"])
        let voz = loadedTrack.manifest.grupos[0]
        let vozStem = voz.stems[0]
        let vozTrack = try XCTUnwrap(loadedTrack.compositionTracks[0])

        player.play(track, in: [track])
        await wait("carga") { self.loads.isWaiting(track) }
        loads.finish(track, with: .success(loadedTrack))
        await wait("pronta") { self.player.isReady }

        player.previewGroupGain(0.6, for: voz)
        player.previewStemGain(0.5, for: vozStem)
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())

        // Mesmo sem esperar o timer de 30 Hz, commitMix() incorpora as prévias e grava no disco.
        player.commitMix()

        XCTAssertEqual(player.mix.groupGains[voz.nome] ?? -1, 0.6, accuracy: 0.001)
        XCTAssertEqual(player.mix.stemGains[vozStem.id] ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(StemsMixStore.load(for: track.id), player.mix)
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 0.3, accuracy: 0.001)

        // Confirma que os overrides transitórios foram limpos após o commit.
        player.setGroupGain(1.0, for: voz)
        XCTAssertNil(player.mix.groupGains[voz.nome])
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 0.5, accuracy: 0.001)
    }

    func testSetGainReturningToBaselineClearsLiveOverrideAndRestoresAudioMix() async throws {
        let track = stems("Volta Baseline")
        let loadedTrack = try loaded(track, groups: ["Voz principal"])
        let voz = loadedTrack.manifest.grupos[0]
        let vozStem = voz.stems[0]
        let vozTrack = try XCTUnwrap(loadedTrack.compositionTracks[0])

        player.play(track, in: [track])
        await wait("carga") { self.loads.isWaiting(track) }
        loads.finish(track, with: .success(loadedTrack))
        await wait("pronta") { self.player.isReady }

        player.previewGroupGain(0.4, for: voz)
        await settle()
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 0.4, accuracy: 0.001)

        player.setGroupGain(1.0, for: voz)
        XCTAssertNil(player.mix.groupGains[voz.nome])
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 1.0, accuracy: 0.001)

        player.previewStemGain(0.3, for: vozStem)
        await settle()
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 0.3, accuracy: 0.001)

        player.setStemGain(1.0, for: vozStem)
        XCTAssertNil(player.mix.stemGains[vozStem.id])
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 1.0, accuracy: 0.001)
    }

    func testResetLevelsAndResetMixClearLiveOverrides() async throws {
        let track = stems("Reset Prévia")
        let loadedTrack = try loaded(track, groups: ["Voz principal", "Bateria"])
        let voz = loadedTrack.manifest.grupos[0]
        let bateria = loadedTrack.manifest.grupos[1]
        let vozStem = voz.stems[0]
        let vozTrack = try XCTUnwrap(loadedTrack.compositionTracks[0])
        let bateriaTrack = try XCTUnwrap(loadedTrack.compositionTracks[1])

        player.play(track, in: [track])
        await wait("carga") { self.loads.isWaiting(track) }
        loads.finish(track, with: .success(loadedTrack))
        await wait("pronta") { self.player.isReady }

        player.previewGroupGain(0.3, for: voz)
        player.previewStemGain(0.5, for: vozStem)
        await settle()
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 0.15, accuracy: 0.001)

        player.resetLevels(of: voz)
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 1.0, accuracy: 0.001)

        player.previewGroupGain(0.25, for: voz)
        player.previewGroupGain(0.5, for: bateria)
        await settle()
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 0.25, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: bateriaTrack, in: loadedTrack.item.audioMix)), 0.5, accuracy: 0.001)

        player.resetMix()
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loadedTrack.item.audioMix)), 1.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: bateriaTrack, in: loadedTrack.item.audioMix)), 1.0, accuracy: 0.001)
    }

    func testTrackSwitchCommitsAndClearsLiveOverridesBeforeLoadingNextTrack() async throws {
        let a = stems("A Prévia"), b = stems("B Prévia")
        let loadedA = try loaded(a, groups: ["Voz principal"])
        let loadedB = try loaded(b, groups: ["Voz principal"])
        let vozA = loadedA.manifest.grupos[0]
        let stemA = vozA.stems[0]
        let trackBComp = try XCTUnwrap(loadedB.compositionTracks[0])

        player.play(a, in: [a, b])
        await wait("carga de A") { self.loads.isWaiting(a) }
        loads.finish(a, with: .success(loadedA))
        await wait("A pronta") { self.player.isReady }

        player.previewGroupGain(0.4, for: vozA)
        player.previewStemGain(0.5, for: stemA)

        // Trocar de faixa no meio do arrasto grava a prévia da Faixa A e não vaza para a Faixa B.
        player.play(b, in: [a, b])
        await wait("carga de B") { self.loads.isWaiting(b) }
        loads.finish(b, with: .success(loadedB))
        await wait("B pronta") { self.player.isReady }

        let savedA = StemsMixStore.load(for: a.id)
        XCTAssertEqual(savedA.groupGains[vozA.nome] ?? -1, 0.4, accuracy: 0.001)
        XCTAssertEqual(savedA.stemGains[stemA.id] ?? -1, 0.5, accuracy: 0.001)

        XCTAssertEqual(player.current?.id, b.id)
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertEqual(StemsMixStore.load(for: b.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: trackBComp, in: loadedB.item.audioMix)), 1.0, accuracy: 0.001)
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
