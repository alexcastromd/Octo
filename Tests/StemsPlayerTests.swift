import AVFoundation
import CoreMedia
import CoreVideo
import MediaPlayer
import os
import UIKit
import XCTest
@testable import Octo

@MainActor
final class StemsPlayerTests: XCTestCase {

    private var testMixSuiteName: String!
    private var testMixDefaults: UserDefaults!

    /// Faixa de áudio de silêncio (WAV 8 kHz, 8 bits, 240 s) inserida nas composições do fixture.
    /// Composição vazia falha no AVPlayer real (e o StemsPlayer trata a falha); um item falso
    /// com status fixo é dado como terminado na hora. Com mídia de verdade, nenhum dos dois.
    nonisolated(unsafe) private static var silentSourceTrack: AVAssetTrack?

    override func setUp() async throws {
        try await super.setUp()
        let suiteName = "OctoTests.StemsPlayerTests.\(UUID().uuidString)"
        testMixSuiteName = suiteName
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        testMixDefaults = defaults
        StemsMixStore.storage = defaults
        if Self.silentSourceTrack == nil {
            let url = try Self.writeSilentWAV(seconds: 240)
            Self.silentSourceTrack = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first
        }
    }

    override func tearDownWithError() throws {
        StemsMixStore.storage = .standard
        if let suiteName = testMixSuiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        testMixDefaults = nil
        testMixSuiteName = nil
        try super.tearDownWithError()
    }

    /// Composição com uma faixa de silêncio: o AVPlayer real não descarta o item por falta de mídia.
    nonisolated static func makeSilentComposition() -> AVMutableComposition {
        let composition = AVMutableComposition()
        if let source = silentSourceTrack,
           let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let range = CMTimeRange(start: .zero, duration: CMTime(seconds: 240, preferredTimescale: 8000))
            try? track.insertTimeRange(range, of: source, at: .zero)
        }
        return composition
    }

    private static func writeSilentWAV(seconds: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stems-tests-silence.wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let sampleRate: UInt32 = 8000
        let dataSize = UInt32(seconds) * sampleRate
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36) + dataSize)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1))            // PCM, mono
        append(sampleRate); append(sampleRate)           // taxa, bytes/s
        append(UInt16(1)); append(UInt16(8))            // alinhamento, bits
        data.append(contentsOf: Array("data".utf8)); append(dataSize)
        data.append(Data(repeating: 0x80, count: Int(dataSize))) // 8 bits sem sinal: 0x80 = silêncio
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: - Helpers

    private func makeTrack(id: String = UUID().uuidString, title: String) -> StemsTrack {
        let item = DriveItem(
            id: id,
            name: "\(title) [stems].m4a",
            mimeType: "audio/mp4",
            size: 1024,
            folderName: nil,
            metaTitle: title,
            metaArtist: "Artista Teste",
            metaAlbum: "Álbum Teste",
            durationSeconds: 180
        )
        return StemsTrack(item: item)
    }

    private func makeLoadedStems(
        for track: StemsTrack,
        groupNames: [String],
        duration: Double = 180,
        item customItem: AVPlayerItem? = nil
    ) -> StemsPlayer.LoadedStems {
        let composition = AVMutableComposition()
        var tracks: [Int: AVMutableCompositionTrack] = [:]
        var groups: [StemsManifest.Group] = []
        for (i, name) in groupNames.enumerated() {
            if let compTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                if let source = Self.silentSourceTrack {
                    let range = CMTimeRange(start: .zero, duration: CMTime(seconds: 240, preferredTimescale: 8000))
                    try? compTrack.insertTimeRange(range, of: source, at: .zero)
                }
                tracks[i] = compTrack
            }
            let stem = StemsManifest.Stem(id: "stem-\(i)", nome: name, faixa: i, db: nil)
            groups.append(StemsManifest.Group(nome: name, stems: [stem]))
        }
        let manifest = StemsManifest(versao: 1, grupos: groups, descartados: nil)
        let item = customItem ?? AVPlayerItem(asset: composition)
        return StemsPlayer.LoadedStems(
            track: track,
            manifest: manifest,
            compositionTracks: tracks,
            duration: duration,
            item: item
        )
    }

    /// A composição vazia do fixture falha de verdade no AVPlayer; o StemsPlayer agora trata
    /// essa falha (estado `.failed`). Testes que precisam do estado `.ready` por vários passos
    /// usam um item com status fixo `.readyToPlay`.
    /// Composição vazia de propósito: com mídia, o AVPlayer real começa a tocar de verdade e
    /// interfere nos passos de seek/pausa simulados (o status fixo impede a falha por falta de mídia).
    private func makeNonFailingItem() -> AVPlayerItem {
        StubPlayerItem(asset: AVMutableComposition(), status: .readyToPlay)
    }

    private func resetNowPlayingOnTeardown() {
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        addTeardownBlock {
            await MainActor.run {
                let center = MPNowPlayingInfoCenter.default()
                center.nowPlayingInfo = nil
                center.playbackState = .stopped
            }
        }
    }

    private final class StubAVPlayer: AVPlayer {
        private var stubbedTimeControlStatus: AVPlayer.TimeControlStatus = .paused

        override var timeControlStatus: AVPlayer.TimeControlStatus {
            stubbedTimeControlStatus
        }

        func setTimeControlStatus(_ status: AVPlayer.TimeControlStatus) {
            willChangeValue(forKey: #keyPath(AVPlayer.timeControlStatus))
            stubbedTimeControlStatus = status
            didChangeValue(forKey: #keyPath(AVPlayer.timeControlStatus))
        }
    }

    private final class StubPlayerItem: AVPlayerItem {
        private var stubbedStatus: AVPlayerItem.Status
        private var stubbedError: Error?

        init(asset: AVAsset = StemsPlayerTests.makeSilentComposition(), status: AVPlayerItem.Status = .unknown, error: Error? = nil) {
            self.stubbedStatus = status
            self.stubbedError = error
            super.init(asset: asset, automaticallyLoadedAssetKeys: nil)
        }

        override var status: AVPlayerItem.Status { stubbedStatus }
        override var error: Error? { stubbedError }

        func transition(to status: AVPlayerItem.Status, error: Error? = nil) {
            willChangeValue(forKey: #keyPath(AVPlayerItem.status))
            stubbedStatus = status
            stubbedError = error
            didChangeValue(forKey: #keyPath(AVPlayerItem.status))
        }
    }

    /// Controla manualmente quando cada carregamento assíncrono termina (ou retorna após cancelamento).
    @MainActor
    private final class PendingLoad {
        let track: StemsTrack
        private let cancelledLock = OSAllocatedUnfairLock(initialState: false)
        private var continuation: CheckedContinuation<StemsPlayer.LoadedStems, Error>?
        private var pendingResult: Result<StemsPlayer.LoadedStems, Error>?

        var wasCancelled: Bool { cancelledLock.withLock { $0 } }

        init(track: StemsTrack) {
            self.track = track
        }

        func awaitResult() async throws -> StemsPlayer.LoadedStems {
            let lock = cancelledLock
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    if let pendingResult {
                        self.pendingResult = nil
                        cont.resume(with: pendingResult)
                    } else {
                        self.continuation = cont
                    }
                }
            } onCancel: {
                lock.withLock { $0 = true }
            }
        }

        func finish(with loaded: StemsPlayer.LoadedStems) {
            if let continuation {
                self.continuation = nil
                continuation.resume(returning: loaded)
            } else {
                pendingResult = .success(loaded)
            }
        }

        func fail(with error: Error) {
            if let continuation {
                self.continuation = nil
                continuation.resume(throwing: error)
            } else {
                pendingResult = .failure(error)
            }
        }
    }

    /// Dois `Task.yield()` não bastavam no simulador do CI: carga concluída → commit e
    /// KVO → Task @MainActor às vezes levavam mais saltos, e os testes falhavam ao acaso.
    private func yieldToMainActor() async {
        for _ in 0..<20 {
            await Task.yield()
        }
    }

    // MARK: - Rapid track switching

    func testRapidTrackSwitchClearsPreviousStateAndGatesPlaybackUntilReady() async {
        let trackA = makeTrack(title: "Faixa A")
        let trackB = makeTrack(title: "Faixa B")
        var pending: [String: PendingLoad] = [:]

        let player = StemsPlayer { track in
            let load = PendingLoad(track: track)
            pending[track.id] = load
            return try await load.awaitResult()
        }

        // Carrega Faixa A e confirma estado ready.
        player.play(trackA, in: [trackA, trackB])
        await yieldToMainActor()
        XCTAssertTrue(player.isLoading)
        XCTAssertNil(player.manifest)
        XCTAssertFalse(player.hasPlayerItem)

        let loadedA = makeLoadedStems(for: trackA, groupNames: ["Voz principal", "Bateria"], duration: 200)
        pending[trackA.id]?.finish(with: loadedA)
        await yieldToMainActor()

        XCTAssertTrue(player.isReady)
        XCTAssertFalse(player.isLoading)
        XCTAssertEqual(player.current?.id, trackA.id)
        XCTAssertEqual(player.manifest?.grupos.map(\.nome), ["Voz principal", "Bateria"])
        XCTAssertEqual(player.duration, 200)
        XCTAssertTrue(player.hasPlayerItem)
        XCTAssertTrue(player.isPlaying)

        // Troca imediatamente para Faixa B: estado antigo precisa sumir antes de qualquer await.
        player.play(trackB, in: [trackA, trackB])

        XCTAssertTrue(player.isLoading)
        XCTAssertFalse(player.isReady)
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertNil(player.manifest)
        XCTAssertEqual(player.duration, 0)
        XCTAssertFalse(player.hasPlayerItem)
        XCTAssertFalse(player.isPlaying)

        // Comandos de reprodução/seek durante o carregamento não podem tocar item antigo.
        player.resume()
        player.remotePlay()
        player.remoteToggle()
        player.seek(to: 42)
        player.remoteSeek(to: 55)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.clock.time, 0)

        await yieldToMainActor()
        let loadedB = makeLoadedStems(for: trackB, groupNames: ["Guitarras", "Baixo"], duration: 150)
        pending[trackB.id]?.finish(with: loadedB)
        await yieldToMainActor()

        XCTAssertTrue(player.isReady)
        XCTAssertFalse(player.isLoading)
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertEqual(player.manifest?.grupos.map(\.nome), ["Guitarras", "Baixo"])
        XCTAssertEqual(player.duration, 150)
        XCTAssertTrue(player.hasPlayerItem)
        XCTAssertTrue(player.isPlaying)
    }

    func testStaleLoadReturningAfterSwitchDoesNotOverwriteNewTrack() async {
        let trackA = makeTrack(title: "Faixa A")
        let trackB = makeTrack(title: "Faixa B")
        var pending: [String: PendingLoad] = [:]

        let player = StemsPlayer { track in
            let load = PendingLoad(track: track)
            pending[track.id] = load
            return try await load.awaitResult()
        }

        player.play(trackA, in: [trackA, trackB])
        await yieldToMainActor()

        // Troca para B enquanto A ainda está suspensa.
        player.play(trackB, in: [trackA, trackB])
        await yieldToMainActor()

        XCTAssertEqual(pending[trackA.id]?.wasCancelled, true)

        // Mesmo que o carregamento antigo de A devolva um valor após o cancelamento, ele é ignorado.
        let loadedA = makeLoadedStems(for: trackA, groupNames: ["Voz antiga"], duration: 100)
        pending[trackA.id]?.finish(with: loadedA)
        await yieldToMainActor()

        XCTAssertTrue(player.isLoading)
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertNil(player.manifest)
        XCTAssertFalse(player.hasPlayerItem)

        let loadedB = makeLoadedStems(for: trackB, groupNames: ["Bateria nova"], duration: 240)
        pending[trackB.id]?.finish(with: loadedB)
        await yieldToMainActor()

        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertEqual(player.manifest?.grupos.map(\.nome), ["Bateria nova"])
        XCTAssertEqual(player.duration, 240)
    }

    // MARK: - Mix edits during loading

    func testMixEditsDuringLoadingDoNotWriteUnderNewTrackID() async {
        let trackA = makeTrack(title: "Faixa A")
        let trackB = makeTrack(title: "Faixa B")
        var savedMixB = StemsMix()
        savedMixB.muted = ["Baixo"]
        StemsMixStore.save(savedMixB, for: trackB.id)

        var pending: [String: PendingLoad] = [:]
        let player = StemsPlayer { track in
            let load = PendingLoad(track: track)
            pending[track.id] = load
            return try await load.awaitResult()
        }

        // Carrega A primeiro.
        player.play(trackA, in: [trackA, trackB])
        await yieldToMainActor()
        let loadedA = makeLoadedStems(for: trackA, groupNames: ["Voz principal", "Bateria"])
        let staleGroup = loadedA.manifest.grupos[0]
        let staleStem = staleGroup.stems[0]
        pending[trackA.id]?.finish(with: loadedA)
        await yieldToMainActor()

        // Começa a carregar B (suspenso): mistura de B ainda NÃO deve ter sido carregada nem sobrescrita.
        player.play(trackB, in: [trackA, trackB])
        XCTAssertTrue(player.isLoading)
        XCTAssertTrue(player.mix.isEmpty)

        // Tenta editar mistura com grupos antigos da Faixa A enquanto B carrega.
        player.toggleGroup(staleGroup)
        player.solo(staleGroup)
        player.setGroupGain(0.4, for: staleGroup)
        player.setStemGain(0.3, for: staleStem)
        player.resetLevels(of: staleGroup)
        player.resetMix()

        // StemsMixStore de B precisa continuar intacto (sem "Voz principal") e o de A sem alterações.
        XCTAssertEqual(StemsMixStore.load(for: trackB.id), savedMixB)
        XCTAssertEqual(StemsMixStore.load(for: trackA.id), StemsMix())
        XCTAssertTrue(player.mix.isEmpty)

        // Quando B entra em ready, a mistura salva de B é carregada.
        await yieldToMainActor()
        let loadedB = makeLoadedStems(for: trackB, groupNames: ["Baixo", "Guitarras"])
        pending[trackB.id]?.finish(with: loadedB)
        await yieldToMainActor()

        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.mix, savedMixB)
    }

    // MARK: - Deletion during loading

    func testForgetCancelsInFlightLoadAndLeavesPlayerIdle() async {
        let track = makeTrack(title: "Faixa Apagada")
        var pending: PendingLoad?

        let player = StemsPlayer { t in
            let load = PendingLoad(track: t)
            pending = load
            return try await load.awaitResult()
        }

        player.play(track, in: [track])
        await yieldToMainActor()
        XCTAssertTrue(player.isLoading)

        player.forget(track)
        await yieldToMainActor()

        XCTAssertEqual(pending?.wasCancelled, true)
        XCTAssertFalse(player.isLoading)
        XCTAssertNil(player.current)
        XCTAssertNil(player.manifest)
        XCTAssertEqual(player.duration, 0)
        XCTAssertFalse(player.hasPlayerItem)

        // Mesmo se o carregamento retornar depois do cancelamento, a faixa apagada não ressuscita.
        pending?.finish(with: makeLoadedStems(for: track, groupNames: ["Voz principal"]))
        await yieldToMainActor()

        XCTAssertNil(player.current)
        XCTAssertNil(player.manifest)
        XCTAssertEqual(player.duration, 0)
        XCTAssertFalse(player.hasPlayerItem)
        XCTAssertFalse(player.isPlaying)
    }

    func testForgetAllCancelsInFlightLoadAndLeavesPlayerIdle() async {
        let track = makeTrack(title: "Faixa Apagada Tudo")
        var pending: PendingLoad?

        let player = StemsPlayer { t in
            let load = PendingLoad(track: t)
            pending = load
            return try await load.awaitResult()
        }

        player.play(track, in: [track])
        await yieldToMainActor()

        player.forgetAll()
        await yieldToMainActor()

        XCTAssertEqual(pending?.wasCancelled, true)
        XCTAssertNil(player.current)
        XCTAssertNil(player.manifest)
        XCTAssertEqual(player.duration, 0)
        XCTAssertFalse(player.hasPlayerItem)

        pending?.finish(with: makeLoadedStems(for: track, groupNames: ["Bateria"]))
        await yieldToMainActor()

        XCTAssertNil(player.current)
        XCTAssertNil(player.manifest)
        XCTAssertEqual(player.duration, 0)
        XCTAssertFalse(player.hasPlayerItem)
        XCTAssertFalse(player.isPlaying)
    }

    // MARK: - Cross-player takeover during loading

    func testMainPlayerWillPlayCancelsInFlightLoadAndPreventsTakeover() async {
        await assertTakeoverCancelsLoad(notification: .mainPlayerWillPlay)
    }

    func testSurround714WillPlayCancelsInFlightLoadAndPreventsTakeover() async {
        await assertTakeoverCancelsLoad(notification: .surround714WillPlay)
    }

    private func assertTakeoverCancelsLoad(notification: Notification.Name) async {
        let track = makeTrack(title: "Faixa Stems")
        var pending: PendingLoad?

        let mainPlayer = AudioPlayerManager()
        let player = StemsPlayer { t in
            let load = PendingLoad(track: t)
            pending = load
            return try await load.awaitResult()
        }
        player.mainPlayer = mainPlayer

        let stemsWillPlayCount = OSAllocatedUnfairLock(initialState: 0)
        let token = NotificationCenter.default.addObserver(
            forName: .stemsWillPlay,
            object: nil,
            queue: .main
        ) { _ in
            stemsWillPlayCount.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        player.play(track, in: [track])
        await yieldToMainActor()
        XCTAssertTrue(player.isLoading)

        NotificationCenter.default.post(name: notification, object: nil)
        await yieldToMainActor()

        XCTAssertEqual(pending?.wasCancelled, true)
        XCTAssertFalse(player.isLoading)
        XCTAssertFalse(player.isFrontmost)
        XCTAssertNil(mainPlayer.remoteOverride)

        // Mesmo que o carregamento termine depois da notificação, não pode assumir reprodução.
        pending?.finish(with: makeLoadedStems(for: track, groupNames: ["Voz principal"]))
        await yieldToMainActor()

        XCTAssertEqual(stemsWillPlayCount.withLock { $0 }, 0)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isFrontmost)
        XCTAssertNil(mainPlayer.remoteOverride)
        XCTAssertFalse(player.hasPlayerItem)
    }

    // MARK: - Failure state

    func testLoadFailureTransitionsToFailedAndGatesResume() async {
        let track = makeTrack(title: "Faixa Quebrada")
        struct DummyError: LocalizedError {
            var errorDescription: String? { "Erro simulado" }
        }

        let player = StemsPlayer { _ in
            throw DummyError()
        }

        player.play(track, in: [track])
        await yieldToMainActor()

        XCTAssertFalse(player.isLoading)
        XCTAssertFalse(player.isReady)
        XCTAssertEqual(player.current?.id, track.id)
        XCTAssertNil(player.manifest)
        XCTAssertEqual(player.errorMessage, "Erro simulado")
        XCTAssertFalse(player.hasPlayerItem)

        player.resume()
        XCTAssertFalse(player.isPlaying)
    }

    func testForgetReleasesRemoteOverrideAndClearsNowPlayingCenter() async {
        let track = makeTrack(title: "Faixa Tela Bloqueada")
        var pending: PendingLoad?
        let mainPlayer = AudioPlayerManager()
        let player = StemsPlayer { t in
            let load = PendingLoad(track: t)
            pending = load
            return try await load.awaitResult()
        }
        player.mainPlayer = mainPlayer
        defer {
            let center = MPNowPlayingInfoCenter.default()
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
        }

        player.play(track, in: [track])
        await yieldToMainActor()
        pending?.finish(with: makeLoadedStems(for: track, groupNames: ["Voz"]))
        await yieldToMainActor()

        XCTAssertTrue(mainPlayer.remoteOverride === player)
        XCTAssertEqual(
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String,
            "Faixa Tela Bloqueada"
        )

        player.forget(track)

        XCTAssertNil(mainPlayer.remoteOverride)
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .stopped)
    }

    // MARK: - Stale end-of-track notifications

    func testStaleEndNotificationDoesNotAdvanceOrStopNewTrack() async {
        let trackA = makeTrack(title: "Faixa A")
        let trackB = makeTrack(title: "Faixa B")
        let trackC = makeTrack(title: "Faixa C")
        let queue = [trackA, trackB, trackC]
        var pending: [String: PendingLoad] = [:]

        let player = StemsPlayer { track in
            let load = PendingLoad(track: track)
            pending[track.id] = load
            return try await load.awaitResult()
        }

        player.play(trackA, in: queue)
        await yieldToMainActor()
        let loadedA = makeLoadedStems(for: trackA, groupNames: ["Voz"], duration: 180)
        pending[trackA.id]?.finish(with: loadedA)
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)

        // Enfileira notificação de fim da Faixa A e troca imediatamente para a Faixa B antes do Task rodar.
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: loadedA.item)
        player.play(trackB, in: queue)
        await yieldToMainActor()

        // A notificação obsoleta de A não pode pular para C nem cancelar o carregamento de B.
        XCTAssertTrue(player.isLoading)
        XCTAssertEqual(player.current?.id, trackB.id)

        let loadedB = makeLoadedStems(for: trackB, groupNames: ["Bateria"], duration: 180)
        pending[trackB.id]?.finish(with: loadedB)
        await yieldToMainActor()

        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertTrue(player.isPlaying)

        // Já uma notificação válida do item atual (B) deve avançar normalmente para C.
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: loadedB.item)
        await yieldToMainActor()

        XCTAssertTrue(player.isLoading)
        XCTAssertEqual(player.current?.id, trackC.id)
    }

    func testStaleEndNotificationAfterForgetDoesNotAdvance() async {
        let trackA = makeTrack(title: "Faixa A")
        let trackB = makeTrack(title: "Faixa B")
        var pending: [String: PendingLoad] = [:]

        let player = StemsPlayer { track in
            let load = PendingLoad(track: track)
            pending[track.id] = load
            return try await load.awaitResult()
        }

        player.play(trackA, in: [trackA, trackB])
        await yieldToMainActor()
        let loadedA = makeLoadedStems(for: trackA, groupNames: ["Voz"], duration: 180)
        pending[trackA.id]?.finish(with: loadedA)
        await yieldToMainActor()

        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: loadedA.item)
        player.forget(trackA)
        await yieldToMainActor()

        XCTAssertNil(player.current)
        XCTAssertFalse(player.isLoading)
        XCTAssertFalse(player.isPlaying)
    }

    // MARK: - Restart near end seek ordering

    private struct RecordedSeek {
        let target: CMTime
        let toleranceBefore: CMTime
        let toleranceAfter: CMTime
        let completion: (Bool) -> Void
    }

    func testResumeNearEndWaitsForZeroToleranceSeekBeforePlaying() async {
        let track = makeTrack(title: "Faixa Fim")
        var pending: PendingLoad?
        let player = StemsPlayer { t in
            let load = PendingLoad(track: t)
            pending = load
            return try await load.awaitResult()
        }

        var seeks: [RecordedSeek] = []
        var playCalls = 0
        var simulatedTime: Double = 0
        player.seekHandlerForTesting = { target, before, after, completion in
            seeks.append(RecordedSeek(target: target, toleranceBefore: before, toleranceAfter: after, completion: completion))
        }
        player.onPlayForTesting = { playCalls += 1 }
        player.currentTimeForTesting = { simulatedTime }

        player.play(track, in: [track])
        await yieldToMainActor()
        pending?.finish(with: makeLoadedStems(for: track, groupNames: ["Voz"], duration: 180))
        await yieldToMainActor()

        player.pause()
        playCalls = 0
        simulatedTime = 179.8

        player.resume()

        XCTAssertEqual(seeks.count, 1)
        XCTAssertEqual(CMTimeCompare(seeks[0].target, .zero), 0)
        XCTAssertEqual(CMTimeCompare(seeks[0].toleranceBefore, .zero), 0)
        XCTAssertEqual(CMTimeCompare(seeks[0].toleranceAfter, .zero), 0)
        XCTAssertEqual(playCalls, 0)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.clock.time, 0)

        simulatedTime = 0
        seeks[0].completion(true)
        await yieldToMainActor()

        XCTAssertEqual(playCalls, 1)
        XCTAssertTrue(player.isPlaying)
        XCTAssertFalse(player.isSeekInProgressForTesting)
        XCTAssertFalse(player.hasChaseTimeForTesting)
    }

    func testResumeNearEndSkipsPlayWhenPausedOrInterruptedOrAborted() async {
        let trackA = makeTrack(title: "Faixa A")
        let trackB = makeTrack(title: "Faixa B")
        var pending: [String: PendingLoad] = [:]
        let player = StemsPlayer { t in
            let load = PendingLoad(track: t)
            pending[t.id] = load
            return try await load.awaitResult()
        }

        var seeks: [RecordedSeek] = []
        var playCalls = 0
        var simulatedTime: Double = 0
        player.seekHandlerForTesting = { target, before, after, completion in
            seeks.append(RecordedSeek(target: target, toleranceBefore: before, toleranceAfter: after, completion: completion))
        }
        player.onPlayForTesting = { playCalls += 1 }
        player.currentTimeForTesting = { simulatedTime }

        player.play(trackA, in: [trackA, trackB])
        await yieldToMainActor()
        pending[trackA.id]?.finish(with: makeLoadedStems(for: trackA, groupNames: ["Voz"], duration: 180, item: makeNonFailingItem()))
        await yieldToMainActor()

        // 1. Pausar durante o seek de reinício impede play() na conclusão.
        player.pause()
        playCalls = 0
        seeks.removeAll()
        simulatedTime = 179.9
        player.resume()
        XCTAssertEqual(seeks.count, 1)
        player.pause()
        seeks[0].completion(true)
        await yieldToMainActor()
        XCTAssertEqual(playCalls, 0)
        XCTAssertFalse(player.isPlaying)

        // 2. Seek manual durante o reinício invalida o play() pendente.
        playCalls = 0
        seeks.removeAll()
        simulatedTime = 179.9
        player.resume()
        XCTAssertEqual(seeks.count, 1)
        player.seek(to: 45)
        XCTAssertEqual(seeks.count, 2)
        seeks[0].completion(true)
        await yieldToMainActor()
        XCTAssertEqual(playCalls, 0)
        simulatedTime = 45
        seeks[1].completion(true)
        await yieldToMainActor()
        XCTAssertEqual(playCalls, 0)
        XCTAssertFalse(player.isSeekInProgressForTesting)

        // 3. Seek abortado (finished == false) não chama play() e limpa isPlaying.
        player.pause()
        playCalls = 0
        seeks.removeAll()
        simulatedTime = 179.9
        player.resume()
        XCTAssertEqual(seeks.count, 1)
        seeks[0].completion(false)
        await yieldToMainActor()
        XCTAssertEqual(playCalls, 0)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isSeekInProgressForTesting)

        // 4. Trocar de faixa durante o seek de reinício impede play() na conclusão antiga.
        playCalls = 0
        seeks.removeAll()
        simulatedTime = 179.9
        player.resume()
        XCTAssertEqual(seeks.count, 1)
        player.play(trackB, in: [trackA, trackB])
        seeks[0].completion(true)
        await yieldToMainActor()
        XCTAssertEqual(playCalls, 0)
        XCTAssertTrue(player.isLoading)
        XCTAssertEqual(player.current?.id, trackB.id)

        // 5. Esquecer a faixa atual durante o seek de reinício impede play() na conclusão antiga.
        simulatedTime = 0
        pending[trackB.id]?.finish(with: makeLoadedStems(for: trackB, groupNames: ["Bateria"], duration: 180, item: makeNonFailingItem()))
        await yieldToMainActor()
        player.pause()
        playCalls = 0
        seeks.removeAll()
        simulatedTime = 179.9
        player.resume()
        XCTAssertEqual(seeks.count, 1)
        player.forget(trackB)
        seeks[0].completion(true)
        await yieldToMainActor()
        XCTAssertEqual(playCalls, 0)
        XCTAssertNil(player.current)
        XCTAssertFalse(player.isPlaying)
    }

    // MARK: - Aborted chase-seek retries

    func testAbortedChaseSeekRetriesAndCompletesWhenSubsequentSeekFinishes() async {
        let track = makeTrack(title: "Faixa Seek")
        var pending: PendingLoad?
        let player = StemsPlayer { t in
            let load = PendingLoad(track: t)
            pending = load
            return try await load.awaitResult()
        }

        var seeks: [RecordedSeek] = []
        var simulatedTime: Double = 0
        player.seekHandlerForTesting = { target, before, after, completion in
            seeks.append(RecordedSeek(target: target, toleranceBefore: before, toleranceAfter: after, completion: completion))
        }
        player.currentTimeForTesting = { simulatedTime }

        player.play(track, in: [track])
        await yieldToMainActor()
        pending?.finish(with: makeLoadedStems(for: track, groupNames: ["Voz"], duration: 180))
        await yieldToMainActor()

        player.seek(to: 60)
        XCTAssertEqual(seeks.count, 1)
        XCTAssertTrue(player.isSeekInProgressForTesting)
        XCTAssertTrue(player.hasChaseTimeForTesting)

        // Primeira tentativa abortada: mantém chaseTime e dispara nova tentativa para 60s.
        seeks[0].completion(false)
        await yieldToMainActor()

        XCTAssertEqual(seeks.count, 2)
        XCTAssertEqual(seeks[1].target.seconds, 60, accuracy: 0.01)
        XCTAssertTrue(player.isSeekInProgressForTesting)
        XCTAssertTrue(player.hasChaseTimeForTesting)

        // Segunda tentativa conclui com sucesso.
        simulatedTime = 60
        seeks[1].completion(true)
        await yieldToMainActor()

        XCTAssertEqual(seeks.count, 2)
        XCTAssertFalse(player.isSeekInProgressForTesting)
        XCTAssertFalse(player.hasChaseTimeForTesting)
        XCTAssertEqual(player.clock.time, 60, accuracy: 0.01)
    }

    func testAbortedChaseSeekStopsAtBoundedRetryLimit() async {
        let track = makeTrack(title: "Faixa Quebrada Seek")
        var pending: PendingLoad?
        let player = StemsPlayer { t in
            let load = PendingLoad(track: t)
            pending = load
            return try await load.awaitResult()
        }

        var seeks: [RecordedSeek] = []
        player.seekHandlerForTesting = { target, before, after, completion in
            seeks.append(RecordedSeek(target: target, toleranceBefore: before, toleranceAfter: after, completion: completion))
        }

        player.play(track, in: [track])
        await yieldToMainActor()
        pending?.finish(with: makeLoadedStems(for: track, groupNames: ["Voz"], duration: 180))
        await yieldToMainActor()

        player.seek(to: 90)
        var completedIndex = 0
        while completedIndex < seeks.count && completedIndex < 10 {
            seeks[completedIndex].completion(false)
            completedIndex += 1
            await yieldToMainActor()
        }

        XCTAssertEqual(seeks.count, 1 + StemsPlayer.maxChaseSeekRetries)
        XCTAssertFalse(player.isSeekInProgressForTesting)
        XCTAssertFalse(player.hasChaseTimeForTesting)
    }

    // MARK: - Rapid next/previous during loading

    func testRapidNextDuringLoadingPreservesAutoplay() async {
        let trackA = makeTrack(title: "Faixa A")
        let trackB = makeTrack(title: "Faixa B")
        let trackC = makeTrack(title: "Faixa C")
        let queue = [trackA, trackB, trackC]
        var pending: [String: PendingLoad] = [:]

        let player = StemsPlayer { track in
            let load = PendingLoad(track: track)
            pending[track.id] = load
            return try await load.awaitResult()
        }

        player.play(trackA, in: queue)
        await yieldToMainActor()
        pending[trackA.id]?.finish(with: makeLoadedStems(for: trackA, groupNames: ["Voz"]))
        await yieldToMainActor()
        XCTAssertTrue(player.isPlaying)

        // Primeiro next() entra em .loading para B; segundo next() ainda durante .loading pula para C.
        player.next()
        XCTAssertTrue(player.isLoading)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.current?.id, trackB.id)

        player.next()
        await yieldToMainActor()
        XCTAssertTrue(player.isLoading)
        XCTAssertEqual(player.current?.id, trackC.id)

        pending[trackC.id]?.finish(with: makeLoadedStems(for: trackC, groupNames: ["Guitarras"]))
        await yieldToMainActor()

        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackC.id)
        XCTAssertTrue(player.isPlaying)
    }

    func testRapidPreviousDuringLoadingPreservesAutoplay() async {
        let trackA = makeTrack(title: "Faixa A")
        let trackB = makeTrack(title: "Faixa B")
        let queue = [trackA, trackB]
        var pending: [String: PendingLoad] = [:]

        let player = StemsPlayer { track in
            let load = PendingLoad(track: track)
            pending[track.id] = load
            return try await load.awaitResult()
        }

        player.play(trackA, in: queue)
        await yieldToMainActor()
        pending[trackA.id]?.finish(with: makeLoadedStems(for: trackA, groupNames: ["Voz"]))
        await yieldToMainActor()
        XCTAssertTrue(player.isPlaying)

        // Avança para B (em .loading) e volta imediatamente para A antes de B concluir.
        player.next()
        XCTAssertTrue(player.isLoading)
        XCTAssertEqual(player.current?.id, trackB.id)

        player.previous()
        await yieldToMainActor()
        XCTAssertTrue(player.isLoading)
        XCTAssertEqual(player.current?.id, trackA.id)

        pending[trackA.id]?.finish(with: makeLoadedStems(for: trackA, groupNames: ["Voz"]))
        await yieldToMainActor()

        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackA.id)
        XCTAssertTrue(player.isPlaying)
    }

    func testRapidNextWhilePausedOrPausedDuringLoadingStaysPaused() async {
        let trackA = makeTrack(title: "Faixa A")
        let trackB = makeTrack(title: "Faixa B")
        let trackC = makeTrack(title: "Faixa C")
        let queue = [trackA, trackB, trackC]
        var pending: [String: PendingLoad] = [:]

        let player = StemsPlayer { track in
            let load = PendingLoad(track: track)
            pending[track.id] = load
            return try await load.awaitResult()
        }

        player.play(trackA, in: queue)
        await yieldToMainActor()
        pending[trackA.id]?.finish(with: makeLoadedStems(for: trackA, groupNames: ["Voz"]))
        await yieldToMainActor()

        // Pausado antes de avançar: pular rápido durante .loading mantém pausado.
        player.pause()
        player.next()
        player.next()
        await yieldToMainActor()
        pending[trackC.id]?.finish(with: makeLoadedStems(for: trackC, groupNames: ["Baixo"]))
        await yieldToMainActor()

        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackC.id)
        XCTAssertFalse(player.isPlaying)

        // Tocando -> previous() entra em .loading com autoplay -> pause() cancela autoplay -> previous() mantém pausado.
        player.resume()
        XCTAssertTrue(player.isPlaying)
        player.previous()
        XCTAssertTrue(player.isLoading)
        player.pause()
        player.previous()
        await yieldToMainActor()
        pending[trackA.id]?.finish(with: makeLoadedStems(for: trackA, groupNames: ["Voz"]))
        await yieldToMainActor()

        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackA.id)
        XCTAssertFalse(player.isPlaying)
    }

    // MARK: - Item failure observation and timeControlStatus Now Playing

    func testItemStatusFailedTransitionsToFailedAndClearsNowPlaying() async {
        resetNowPlayingOnTeardown()
        let track = makeTrack(title: "Faixa Decode")
        let stubItem = StubPlayerItem(status: .readyToPlay)
        let mainPlayer = AudioPlayerManager()

        let player = StemsPlayer { t in
            self.makeLoadedStems(for: t, groupNames: ["Voz", "Bateria"], duration: 210, item: stubItem)
        }
        player.mainPlayer = mainPlayer

        player.play(track, in: [track])
        await yieldToMainActor()

        XCTAssertTrue(player.isReady)
        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.hasPlayerItem)
        XCTAssertTrue(mainPlayer.remoteOverride === player)
        XCTAssertNotNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)

        let decodeError = NSError(
            domain: "StemsPlayerTests",
            code: -123,
            userInfo: [NSLocalizedDescriptionKey: "Erro de decodificação AAC"]
        )
        stubItem.transition(to: .failed, error: decodeError)
        await yieldToMainActor()

        XCTAssertFalse(player.isReady)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.hasPlayerItem)
        XCTAssertEqual(player.current?.id, track.id)
        XCTAssertEqual(player.errorMessage, "Erro de decodificação AAC")
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .stopped)
        XCTAssertNil(mainPlayer.remoteOverride)
    }

    func testAlreadyFailedItemIsDetectedOnInitialStatusObservation() async {
        resetNowPlayingOnTeardown()
        let track = makeTrack(title: "Faixa Já Falhada")
        let initialError = NSError(
            domain: "StemsPlayerTests",
            code: -456,
            userInfo: [NSLocalizedDescriptionKey: "Item já falhou antes do commit"]
        )
        let stubItem = StubPlayerItem(status: .failed, error: initialError)
        let mainPlayer = AudioPlayerManager()

        let player = StemsPlayer { t in
            self.makeLoadedStems(for: t, groupNames: ["Voz"], duration: 120, item: stubItem)
        }
        player.mainPlayer = mainPlayer

        player.play(track, in: [track])
        await yieldToMainActor()
        await yieldToMainActor()

        XCTAssertFalse(player.isReady)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.hasPlayerItem)
        XCTAssertEqual(player.current?.id, track.id)
        XCTAssertEqual(player.errorMessage, "Item já falhou antes do commit")
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .stopped)
        XCTAssertNil(mainPlayer.remoteOverride)
    }

    func testFailedToPlayToEndTimeNotificationTransitionsToFailedAndIgnoresStaleItem() async {
        resetNowPlayingOnTeardown()
        let trackA = makeTrack(title: "Faixa A")
        let trackB = makeTrack(title: "Faixa B")
        let itemA = StubPlayerItem(status: .readyToPlay)
        let itemB = StubPlayerItem(status: .readyToPlay)
        let mainPlayer = AudioPlayerManager()

        let player = StemsPlayer { t in
            let item = t.id == trackA.id ? itemA : itemB
            return self.makeLoadedStems(for: t, groupNames: ["Voz"], duration: 180, item: item)
        }
        player.mainPlayer = mainPlayer

        player.play(trackA, in: [trackA, trackB])
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)

        // Troca para Faixa B e dispara falha atrasada da Faixa A: deve ser ignorada.
        player.play(trackB, in: [trackA, trackB])
        await yieldToMainActor()
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertTrue(player.isReady)

        itemA.transition(
            to: .failed,
            error: NSError(domain: "StemsPlayerTests", code: -1, userInfo: [NSLocalizedDescriptionKey: "Erro antigo"])
        )
        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: itemA,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(
                domain: "StemsPlayerTests",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Erro antigo"]
            )]
        )
        await yieldToMainActor()

        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertNil(player.errorMessage)

        // Agora falha a Faixa B ativa via notificação .AVPlayerItemFailedToPlayToEndTime.
        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: itemB,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(
                domain: "StemsPlayerTests",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Falha no meio da faixa"]
            )]
        )
        await yieldToMainActor()

        XCTAssertFalse(player.isReady)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.hasPlayerItem)
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertEqual(player.errorMessage, "Falha no meio da faixa")
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .stopped)
        XCTAssertNil(mainPlayer.remoteOverride)
    }

    func testNowPlayingRatePausesDuringBufferingAndTracksTimeControlStatus() async {
        resetNowPlayingOnTeardown()
        let track = makeTrack(title: "Faixa Buffer")
        let stubAVPlayer = StubAVPlayer()
        stubAVPlayer.setTimeControlStatus(.waitingToPlayAtSpecifiedRate)
        let mainPlayer = AudioPlayerManager()

        let player = StemsPlayer(player: stubAVPlayer) { t in
            self.makeLoadedStems(for: t, groupNames: ["Voz", "Bateria"], duration: 200)
        }
        player.mainPlayer = mainPlayer

        player.play(track, in: [track])
        await yieldToMainActor()

        // Intenção do usuário é tocar, mas enquanto faz buffer a tela bloqueada fica com taxa 0.
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double,
            0.0
        )
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)

        // Quando o AVPlayer começa a tocar de fato, o KVO atualiza a taxa para 1.0 e .playing.
        stubAVPlayer.setTimeControlStatus(.playing)
        await yieldToMainActor()

        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double,
            1.0
        )
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)

        // Se voltar a fazer buffer no meio da faixa, a taxa volta para 0.0 sem perder isPlaying.
        stubAVPlayer.setTimeControlStatus(.waitingToPlayAtSpecifiedRate)
        await yieldToMainActor()

        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double,
            0.0
        )
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)

        // Ao pausar explicitamente, a taxa segue 0.0 mesmo se o player reportar .playing.
        stubAVPlayer.setTimeControlStatus(.playing)
        await yieldToMainActor()
        player.pause()

        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double,
            0.0
        )
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
    }

    func testLoadFailureClearsOwnedNowPlayingAndPreservesForeignRemoteOverride() async {
        resetNowPlayingOnTeardown()
        let trackA = makeTrack(title: "Faixa OK")
        let trackB = makeTrack(title: "Faixa Falha")
        struct DummyError: LocalizedError {
            var errorDescription: String? { "Falha ao abrir" }
        }

        let mainPlayer = AudioPlayerManager()
        let player = StemsPlayer { t in
            if t.id == trackB.id {
                throw DummyError()
            }
            return self.makeLoadedStems(for: t, groupNames: ["Voz"], duration: 180)
        }
        player.mainPlayer = mainPlayer

        // Faixa A assume a tela bloqueada; ao trocar para Faixa B que falha, deve limpar tudo.
        player.play(trackA, in: [trackA, trackB])
        await yieldToMainActor()
        XCTAssertTrue(mainPlayer.remoteOverride === player)
        XCTAssertNotNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)

        player.play(trackB, in: [trackA, trackB])
        await yieldToMainActor()

        XCTAssertEqual(player.errorMessage, "Falha ao abrir")
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .stopped)
        XCTAssertNil(mainPlayer.remoteOverride)

        // Se outro player for dono do remoteOverride, uma falha aqui não pode limpá-lo.
        let otherTarget = StemsPlayer()
        mainPlayer.remoteOverride = otherTarget
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: "Outro Player"]
        MPNowPlayingInfoCenter.default().playbackState = .playing

        player.play(trackB, in: [trackB])
        await yieldToMainActor()

        XCTAssertTrue(mainPlayer.remoteOverride === otherTarget)
        XCTAssertEqual(
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String,
            "Outro Player"
        )
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)
    }

    // MARK: - Manifest binding and mix sanitization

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

    func testManifestRejectsDuplicateFaixaAndFallsBack() throws {
        let duplicateAcrossGroups = StemsManifest(
            versao: 1,
            grupos: [
                StemsManifest.Group(
                    nome: "Voz",
                    stems: [StemsManifest.Stem(id: "voz", nome: "Voz", faixa: 0, db: nil)]
                ),
                StemsManifest.Group(
                    nome: "Bateria",
                    stems: [StemsManifest.Stem(id: "bateria", nome: "Bateria", faixa: 0, db: nil)]
                )
            ],
            descartados: nil
        )
        XCTAssertFalse(duplicateAcrossGroups.isValid(audioTrackCount: 2))

        let duplicateWithinGroup = StemsManifest(
            versao: 1,
            grupos: [
                StemsManifest.Group(
                    nome: "Guitarras",
                    stems: [
                        StemsManifest.Stem(id: "gtr-1", nome: "Guitarra L", faixa: 1, db: nil),
                        StemsManifest.Stem(id: "gtr-2", nome: "Guitarra R", faixa: 1, db: nil)
                    ]
                )
            ],
            descartados: nil
        )
        XCTAssertFalse(duplicateWithinGroup.isValid(audioTrackCount: 2))

        let encoded = try JSONEncoder().encode(duplicateAcrossGroups)
        let metadataText = StemsManifest.prefix + String(decoding: encoded, as: UTF8.self)
        XCTAssertNil(StemsManifest.decode(from: metadataText, audioTrackCount: 2))
        XCTAssertEqual(
            StemsManifest.load(fromMetadataTexts: [metadataText], audioTrackCount: 2),
            StemsManifest.fallback(audioTrackCount: 2)
        )

        let subsetManifest = StemsManifest(
            versao: 1,
            grupos: [
                StemsManifest.Group(
                    nome: "Voz",
                    stems: [StemsManifest.Stem(id: "voz", nome: "Voz", faixa: 2, db: nil)]
                ),
                StemsManifest.Group(
                    nome: "Baixo",
                    stems: [StemsManifest.Stem(id: "baixo", nome: "Baixo", faixa: 0, db: nil)]
                )
            ],
            descartados: nil
        )
        XCTAssertTrue(subsetManifest.isValid(audioTrackCount: 3))
        XCTAssertEqual(subsetManifest.referencedTrackIndices(audioTrackCount: 3), [0, 2])
    }

    func testApplyMixMutesUnmappedTracksAndDeduplicatesParameters() async throws {
        let track = makeTrack(title: "Faixa Não Mapeada")
        let composition = AVMutableComposition()
        let mappedTrack = try XCTUnwrap(
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        )
        let unmappedDictTrack = try XCTUnwrap(
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        )
        let unmappedCompositionOnlyTrack = try XCTUnwrap(
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        )

        // Manifesto com faixa duplicada (0) e sem referência às faixas extras (1 e composição-only).
        let manifest = StemsManifest(
            versao: 1,
            grupos: [
                StemsManifest.Group(
                    nome: "Voz",
                    stems: [StemsManifest.Stem(id: "voz", nome: "Voz", faixa: 0, db: nil)]
                ),
                StemsManifest.Group(
                    nome: "Dobra",
                    stems: [StemsManifest.Stem(id: "dobra", nome: "Dobra", faixa: 0, db: nil)]
                )
            ],
            descartados: nil
        )
        let item = AVPlayerItem(asset: composition)
        let loaded = StemsPlayer.LoadedStems(
            track: track,
            manifest: manifest,
            compositionTracks: [0: mappedTrack, 1: unmappedDictTrack],
            duration: 180,
            item: item
        )

        let player = StemsPlayer { _ in loaded }
        player.play(track, in: [track])
        await yieldToMainActor()

        let params = try XCTUnwrap(item.audioMix?.inputParameters)
        XCTAssertEqual(params.count, 3)
        XCTAssertEqual(params.filter { $0.trackID == mappedTrack.trackID }.count, 1)
        XCTAssertEqual(params.filter { $0.trackID == unmappedDictTrack.trackID }.count, 1)
        XCTAssertEqual(params.filter { $0.trackID == unmappedCompositionOnlyTrack.trackID }.count, 1)

        XCTAssertEqual(try XCTUnwrap(volume(for: mappedTrack, in: item.audioMix)), 1.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: unmappedDictTrack, in: item.audioMix)), 0.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: unmappedCompositionOnlyTrack, in: item.audioMix)), 0.0, accuracy: 0.001)
    }

    func testCommitReadySanitizesStaleSoloAndUnknownMutedGroups() async throws {
        let track = makeTrack(title: "Faixa Solo Órfão")
        var staleMix = StemsMix()
        staleMix.solo = "Grupo Removido"
        staleMix.muted = ["Grupo Inexistente", "Bateria"]
        StemsMixStore.save(staleMix, for: track.id)

        let loaded = makeLoadedStems(for: track, groupNames: ["Voz principal", "Bateria"])
        let vozGroup = loaded.manifest.grupos[0]
        let bateriaGroup = loaded.manifest.grupos[1]
        let vozTrack = try XCTUnwrap(loaded.compositionTracks[0])
        let bateriaTrack = try XCTUnwrap(loaded.compositionTracks[1])

        let player = StemsPlayer { _ in loaded }
        player.play(track, in: [track])
        await yieldToMainActor()

        XCTAssertNil(player.mix.solo)
        XCTAssertEqual(player.mix.muted, ["Bateria"])
        XCTAssertTrue(player.isGroupOn(vozGroup))
        XCTAssertFalse(player.isGroupOn(bateriaGroup))
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 1.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: bateriaTrack, in: loaded.item.audioMix)), 0.0, accuracy: 0.001)

        // Quando só havia solo órfão salvo, todos os grupos válidos tocam normalmente.
        let trackSoloOnly = makeTrack(title: "Faixa Só Solo Órfão")
        var soloOnlyMix = StemsMix()
        soloOnlyMix.solo = "Outro Grupo Removido"
        StemsMixStore.save(soloOnlyMix, for: trackSoloOnly.id)

        let loadedSoloOnly = makeLoadedStems(for: trackSoloOnly, groupNames: ["Voz principal", "Bateria"])
        let playerSoloOnly = StemsPlayer { _ in loadedSoloOnly }
        playerSoloOnly.play(trackSoloOnly, in: [trackSoloOnly])
        await yieldToMainActor()

        XCTAssertNil(playerSoloOnly.mix.solo)
        XCTAssertTrue(playerSoloOnly.mix.muted.isEmpty)
        for group in loadedSoloOnly.manifest.grupos {
            XCTAssertTrue(playerSoloOnly.isGroupOn(group))
        }
        for i in 0..<2 {
            let compTrack = try XCTUnwrap(loadedSoloOnly.compositionTracks[i])
            XCTAssertEqual(try XCTUnwrap(volume(for: compTrack, in: loadedSoloOnly.item.audioMix)), 1.0, accuracy: 0.001)
        }
    }

    func testToggleGroupWhileSoloClearsSoloAndMutedGroups() async throws {
        let track = makeTrack(title: "Faixa Saída Solo")
        let loaded = makeLoadedStems(for: track, groupNames: ["Voz principal", "Bateria", "Baixo"])
        let voz = loaded.manifest.grupos[0]
        let bateria = loaded.manifest.grupos[1]
        let baixo = loaded.manifest.grupos[2]

        let player = StemsPlayer { _ in loaded }
        player.play(track, in: [track])
        await yieldToMainActor()

        // Muta um grupo, faz solo em outro e sai do solo tocando em um grupo.
        player.toggleGroup(voz)
        XCTAssertEqual(player.mix.muted, ["Voz principal"])
        XCTAssertFalse(player.isGroupOn(voz))

        player.solo(bateria)
        XCTAssertEqual(player.mix.solo, "Bateria")
        XCTAssertFalse(player.isGroupOn(voz))
        XCTAssertTrue(player.isGroupOn(bateria))
        XCTAssertFalse(player.isGroupOn(baixo))

        player.toggleGroup(bateria)
        XCTAssertNil(player.mix.solo)
        XCTAssertTrue(player.mix.muted.isEmpty)
        XCTAssertTrue(player.isGroupOn(voz))
        XCTAssertTrue(player.isGroupOn(bateria))
        XCTAssertTrue(player.isGroupOn(baixo))

        for i in 0..<3 {
            let compTrack = try XCTUnwrap(loaded.compositionTracks[i])
            XCTAssertEqual(try XCTUnwrap(volume(for: compTrack, in: loaded.item.audioMix)), 1.0, accuracy: 0.001)
        }
    }

    // MARK: - Helpers para fixtures locais e espera determinística

    private func waitUntil(
        timeout: TimeInterval = 5.0,
        pollIntervalNanoseconds: UInt64 = 10_000_000,
        _ condition: () -> Bool
    ) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !condition() {
            if ProcessInfo.processInfo.systemUptime >= deadline {
                return false
            }
            try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }
        return true
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OctoStemsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSilentPCMSampleBuffer(frameCount: Int = 22_050, sampleRate: Double = 44_100) throws -> CMSampleBuffer {
        let channels: UInt32 = 2
        let bytesPerFrame: UInt32 = channels * 2
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        let fmtStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        )
        guard fmtStatus == 0, let formatDesc else {
            throw NSError(
                domain: "StemsPlayerTests",
                code: Int(fmtStatus),
                userInfo: [NSLocalizedDescriptionKey: "Falha ao criar CMAudioFormatDescription"]
            )
        }

        let byteCount = frameCount * Int(bytesPerFrame)
        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else {
            throw NSError(
                domain: "StemsPlayerTests",
                code: Int(blockStatus),
                userInfo: [NSLocalizedDescriptionKey: "Falha ao criar CMBlockBuffer"]
            )
        }

        let fillStatus = CMBlockBufferFillDataBytes(
            with: 0,
            blockBuffer: blockBuffer,
            offsetIntoDestination: 0,
            dataLength: byteCount
        )
        guard fillStatus == kCMBlockBufferNoErr else {
            throw NSError(
                domain: "StemsPlayerTests",
                code: Int(fillStatus),
                userInfo: [NSLocalizedDescriptionKey: "Falha ao zerar CMBlockBuffer"]
            )
        }

        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: frameCount,
            presentationTimeStamp: .zero,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == 0, let sampleBuffer else {
            throw NSError(
                domain: "StemsPlayerTests",
                code: Int(sampleStatus),
                userInfo: [NSLocalizedDescriptionKey: "Falha ao criar CMSampleBuffer"]
            )
        }
        return sampleBuffer
    }

    private func writeMultiTrackM4A(
        at url: URL,
        trackCount: Int,
        manifest: StemsManifest? = nil
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        if let manifest {
            let data = try JSONEncoder().encode(manifest)
            let text = StemsManifest.prefix + String(decoding: data, as: UTF8.self)
            let metaItem = AVMutableMetadataItem()
            metaItem.identifier = .iTunesMetadataDescription
            metaItem.value = text as NSString
            writer.metadata = [metaItem]
        }

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ]
        var inputs: [AVAssetWriterInput] = []
        for _ in 0..<trackCount {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else {
                throw NSError(
                    domain: "StemsPlayerTests",
                    code: -10,
                    userInfo: [NSLocalizedDescriptionKey: "Não foi possível adicionar faixa de áudio ao AVAssetWriter"]
                )
            }
            writer.add(input)
            inputs.append(input)
        }

        guard writer.startWriting() else {
            throw writer.error ?? NSError(
                domain: "StemsPlayerTests",
                code: -11,
                userInfo: [NSLocalizedDescriptionKey: "Falha ao iniciar escrita do .m4a"]
            )
        }
        writer.startSession(atSourceTime: .zero)

        let frameCount = 22_050
        for input in inputs {
            var retries = 0
            while !input.isReadyForMoreMediaData && retries < 100 {
                try await Task.sleep(nanoseconds: 5_000_000)
                retries += 1
            }
            let sampleBuffer = try makeSilentPCMSampleBuffer(frameCount: frameCount)
            guard input.append(sampleBuffer) else {
                throw writer.error ?? NSError(
                    domain: "StemsPlayerTests",
                    code: -12,
                    userInfo: [NSLocalizedDescriptionKey: "Falha ao anexar áudio no .m4a"]
                )
            }
            input.markAsFinished()
        }

        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frameCount), timescale: 44_100))
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? NSError(
                domain: "StemsPlayerTests",
                code: -13,
                userInfo: [NSLocalizedDescriptionKey: "AVAssetWriter não concluiu o .m4a"]
            )
        }
    }

    private func writeVideoOnlyMP4(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 64,
                kCVPixelBufferHeightKey as String: 64
            ]
        )
        guard writer.canAdd(input) else {
            throw NSError(
                domain: "StemsPlayerTests",
                code: -20,
                userInfo: [NSLocalizedDescriptionKey: "Não foi possível adicionar faixa de vídeo ao AVAssetWriter"]
            )
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? NSError(
                domain: "StemsPlayerTests",
                code: -21,
                userInfo: [NSLocalizedDescriptionKey: "Falha ao iniciar escrita do .mp4 sem áudio"]
            )
        }
        writer.startSession(atSourceTime: .zero)

        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            64,
            kCVPixelFormatType_32BGRA,
            nil,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else {
            throw NSError(
                domain: "StemsPlayerTests",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Falha ao criar CVPixelBuffer"]
            )
        }
        guard adaptor.append(pixelBuffer, withPresentationTime: .zero) else {
            throw writer.error ?? NSError(
                domain: "StemsPlayerTests",
                code: -22,
                userInfo: [NSLocalizedDescriptionKey: "Falha ao anexar frame de vídeo"]
            )
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 30))
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? NSError(
                domain: "StemsPlayerTests",
                code: -23,
                userInfo: [NSLocalizedDescriptionKey: "AVAssetWriter não concluiu o .mp4 sem áudio"]
            )
        }
    }

    private func makeMultiStemLoadedStems(
        for track: StemsTrack,
        duration: Double = 180
    ) throws -> (loaded: StemsPlayer.LoadedStems, bateria: StemsManifest.Group, bumbo: StemsManifest.Stem, caixa: StemsManifest.Stem, voz: StemsManifest.Group, vozStem: StemsManifest.Stem) {
        let composition = AVMutableComposition()
        let track0 = try XCTUnwrap(
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        )
        let track1 = try XCTUnwrap(
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        )
        let track2 = try XCTUnwrap(
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        )
        if let source = Self.silentSourceTrack {
            let range = CMTimeRange(start: .zero, duration: CMTime(seconds: 240, preferredTimescale: 8000))
            for compTrack in [track0, track1, track2] {
                try? compTrack.insertTimeRange(range, of: source, at: .zero)
            }
        }

        let bumbo = StemsManifest.Stem(id: "bumbo", nome: "Bumbo", faixa: 0, db: nil)
        let caixa = StemsManifest.Stem(id: "caixa", nome: "Caixa", faixa: 1, db: nil)
        let bateria = StemsManifest.Group(nome: "Bateria", stems: [bumbo, caixa])
        let vozStem = StemsManifest.Stem(id: "voz", nome: "Voz principal", faixa: 2, db: nil)
        let voz = StemsManifest.Group(nome: "Voz", stems: [vozStem])

        let manifest = StemsManifest(versao: 1, grupos: [bateria, voz], descartados: nil)
        let item = AVPlayerItem(asset: composition)
        let loaded = StemsPlayer.LoadedStems(
            track: track,
            manifest: manifest,
            compositionTracks: [0: track0, 1: track1, 2: track2],
            duration: duration,
            item: item
        )
        return (loaded, bateria, bumbo, caixa, voz, vozStem)
    }

    // MARK: - StemsMixStore cache isolation

    func testStemsMixStoreInvalidatesCacheWhenStorageChangesAndLeavesStandardUntouched() throws {
        let standardBefore = UserDefaults.standard.data(forKey: StemsMixStore.key)
        let suiteAName = "OctoTests.StemsMixStore.A.\(UUID().uuidString)"
        let suiteBName = "OctoTests.StemsMixStore.B.\(UUID().uuidString)"
        let suiteA = try XCTUnwrap(UserDefaults(suiteName: suiteAName))
        let suiteB = try XCTUnwrap(UserDefaults(suiteName: suiteBName))
        defer {
            StemsMixStore.storage = testMixDefaults
            UserDefaults.standard.removePersistentDomain(forName: suiteAName)
            UserDefaults.standard.removePersistentDomain(forName: suiteBName)
        }

        let trackID = "track-cache-isolation-\(UUID().uuidString)"
        var mixA = StemsMix()
        mixA.muted = ["Bateria"]
        mixA.groupGains["Voz"] = 0.6

        StemsMixStore.storage = suiteA
        StemsMixStore.save(mixA, for: trackID)
        XCTAssertEqual(StemsMixStore.load(for: trackID), mixA)

        // Trocar storage deve invalidar o cache em memória imediatamente.
        StemsMixStore.storage = suiteB
        XCTAssertEqual(StemsMixStore.load(for: trackID), StemsMix())

        var mixB = StemsMix()
        mixB.solo = "Baixo"
        StemsMixStore.save(mixB, for: trackID)
        XCTAssertEqual(StemsMixStore.load(for: trackID), mixB)

        // Voltar para suite A lê o valor persistido de A, não o cache de B.
        StemsMixStore.storage = suiteA
        XCTAssertEqual(StemsMixStore.load(for: trackID), mixA)

        // UserDefaults.standard não deve ter sido modificado.
        XCTAssertEqual(UserDefaults.standard.data(forKey: StemsMixStore.key), standardBefore)
    }

    // MARK: - StemsLibrary

    func testStemsLibraryIsStemsFileAndNameWithoutTag() {
        func makeItem(_ name: String) -> DriveItem {
            DriveItem(id: UUID().uuidString, name: name, mimeType: "audio/mp4", size: 512, folderName: nil)
        }

        // Detecção sem diferenciar maiúsculas/minúsculas.
        XCTAssertTrue(StemsLibrary.isStemsFile(makeItem("Minha Música [stems].m4a")))
        XCTAssertTrue(StemsLibrary.isStemsFile(makeItem("Minha Música [STEMS].m4a")))
        XCTAssertTrue(StemsLibrary.isStemsFile(makeItem("Minha Música [Stems].mp4")))
        XCTAssertTrue(StemsLibrary.isStemsFile(makeItem("Faixa Sem Extensão [stems]")))

        // Arquivos comuns ou sem a tag válida no nome base.
        XCTAssertFalse(StemsLibrary.isStemsFile(makeItem("Minha Música.m4a")))
        XCTAssertFalse(StemsLibrary.isStemsFile(makeItem("Minha Música.flac")))
        XCTAssertFalse(StemsLibrary.isStemsFile(makeItem("Faixa [7.1.4 base].flac")))
        XCTAssertFalse(StemsLibrary.isStemsFile(makeItem("Faixa stems.m4a")))
        XCTAssertFalse(StemsLibrary.isStemsFile(makeItem("Faixa.[stems]")))

        // Remoção da tag preservando título limpo.
        XCTAssertEqual(StemsLibrary.nameWithoutTag("Minha Música [stems].m4a"), "Minha Música")
        XCTAssertEqual(StemsLibrary.nameWithoutTag("Minha Música [STEMS].m4a"), "Minha Música")
        XCTAssertEqual(StemsLibrary.nameWithoutTag("Minha Música [Stems].mp4"), "Minha Música")
        XCTAssertEqual(StemsLibrary.nameWithoutTag("Minha Música   [stems].m4a"), "Minha Música")
        XCTAssertEqual(StemsLibrary.nameWithoutTag("Faixa [stems] Ao Vivo [STEMS].m4a"), "Faixa [stems] Ao Vivo")
        XCTAssertEqual(StemsLibrary.nameWithoutTag("Música Comum.m4a"), "Música Comum")
        XCTAssertEqual(StemsLibrary.nameWithoutTag("Música Sem Extensão"), "Música Sem Extensão")
    }

    func testStemsLibraryTracksFiltersAndMapsMetadata() {
        let items: [DriveItem] = [
            DriveItem(
                id: "s1",
                name: "Abertura [stems].m4a",
                mimeType: "audio/mp4",
                size: 1000,
                folderName: nil,
                metaTitle: nil
            ),
            DriveItem(
                id: "regular-1",
                name: "Faixa Comum.flac",
                mimeType: "audio/flac",
                size: 2000,
                folderName: nil
            ),
            DriveItem(
                id: "s2",
                name: "Refrão [STEMS].m4a",
                mimeType: "audio/mp4",
                size: 3000,
                folderName: nil,
                metaTitle: "Título da Tag"
            ),
            DriveItem(
                id: "surround-1",
                name: "Espacial [7.1.4 base].flac",
                mimeType: "audio/flac",
                size: 4000,
                folderName: nil
            )
        ]

        XCTAssertTrue(StemsLibrary.tracks(from: []).isEmpty)

        let tracks = StemsLibrary.tracks(from: items)
        XCTAssertEqual(tracks.map(\.id), ["s1", "s2"])
        XCTAssertEqual(tracks[0].title, "Abertura")
        XCTAssertEqual(tracks[1].title, "Título da Tag")
    }

    // MARK: - StemsManifest.pruning & partialLoadWarning

    func testManifestPruningRemovesUnavailableStemsAndEmptyGroups() {
        let bumbo = StemsManifest.Stem(id: "bumbo", nome: "Bumbo", faixa: 0, db: -3.0)
        let caixa = StemsManifest.Stem(id: "caixa", nome: "Caixa", faixa: 1, db: -4.0)
        let voz = StemsManifest.Stem(id: "voz", nome: "Voz principal", faixa: 2, db: -1.5)
        let baixo = StemsManifest.Stem(id: "baixo", nome: "Baixo", faixa: 3, db: -2.0)
        let descartado = StemsManifest.Dropped(id: "ruido", nome: "Ruído", db: -60.0)

        let manifest = StemsManifest(
            versao: 2,
            grupos: [
                StemsManifest.Group(nome: "Bateria", stems: [bumbo, caixa]),
                StemsManifest.Group(nome: "Voz", stems: [voz]),
                StemsManifest.Group(nome: "Baixo", stems: [baixo])
            ],
            descartados: [descartado]
        )

        // 1. Todos disponíveis: manifesto intacto e sem falhas.
        let full = manifest.pruning(toAvailableTrackIndices: [0, 1, 2, 3])
        XCTAssertEqual(full.manifest, manifest)
        XCTAssertTrue(full.failedStems.isEmpty)

        // 2. Remoção parcial em Bateria (caixa) e grupo inteiro vazio (Voz) descartado.
        let partial = manifest.pruning(toAvailableTrackIndices: [0, 3])
        XCTAssertEqual(partial.manifest.versao, 2)
        XCTAssertEqual(partial.manifest.descartados, [descartado])
        XCTAssertEqual(partial.manifest.grupos.map(\.nome), ["Bateria", "Baixo"])
        XCTAssertEqual(partial.manifest.grupos[0].stems, [bumbo])
        XCTAssertEqual(partial.manifest.grupos[1].stems, [baixo])
        XCTAssertEqual(partial.failedStems, [caixa, voz])

        // 3. Nenhuma faixa disponível: todos os grupos descartados e todos os stems listados como falha.
        let empty = manifest.pruning(toAvailableTrackIndices: [])
        XCTAssertTrue(empty.manifest.grupos.isEmpty)
        XCTAssertEqual(empty.failedStems, [bumbo, caixa, voz, baixo])
    }

    func testPartialLoadWarningFormatsPortugueseMessagesForAllCounts() {
        let s1 = StemsManifest.Stem(id: "1", nome: "Voz principal", faixa: 0, db: nil)
        let s2 = StemsManifest.Stem(id: "2", nome: "Bateria", faixa: 1, db: nil)
        let s3 = StemsManifest.Stem(id: "3", nome: "Baixo", faixa: 2, db: nil)
        let s4 = StemsManifest.Stem(id: "4", nome: "Guitarras", faixa: 3, db: nil)

        XCTAssertNil(StemsPlayer.partialLoadWarning(for: [], failedTrackCount: 0))

        XCTAssertEqual(
            StemsPlayer.partialLoadWarning(for: [s1], failedTrackCount: 1),
            "1 stem não pôde ser carregado e foi ocultado (Voz principal)."
        )
        XCTAssertEqual(
            StemsPlayer.partialLoadWarning(for: [s1, s2], failedTrackCount: 2),
            "2 stems não puderam ser carregados e foram ocultados (Voz principal, Bateria)."
        )
        XCTAssertEqual(
            StemsPlayer.partialLoadWarning(for: [s1, s2, s3], failedTrackCount: 3),
            "3 stems não puderam ser carregados e foram ocultados (Voz principal, Bateria, Baixo)."
        )
        XCTAssertEqual(
            StemsPlayer.partialLoadWarning(for: [s1, s2, s3, s4], failedTrackCount: 4),
            "4 stems não puderam ser carregados e foram ocultados (Voz principal, Bateria, Baixo…)."
        )

        XCTAssertEqual(
            StemsPlayer.partialLoadWarning(for: [], failedTrackCount: 1),
            "1 faixa de áudio não pôde ser carregada."
        )
        XCTAssertEqual(
            StemsPlayer.partialLoadWarning(for: [], failedTrackCount: 3),
            "3 faixas de áudio não puderam ser carregadas."
        )
    }

    // MARK: - defaultLoad(_:) com OfflineManager isolado e fixtures locais

    func testDefaultLoadSuccessWithEmbeddedManifestAndFallback() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let docsDir = tempDir.appendingPathComponent("Documents", isDirectory: true)
        let supportDir = tempDir.appendingPathComponent("AppSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let offline = OfflineManager(
            documentsDir: docsDir,
            appSupportDir: supportDir,
            scanOnInit: false
        )
        defer { offline.flushIndex() }

        // 1. Arquivo .m4a multi-faixa com manifesto OCTO-STEMS embutido.
        let embeddedManifest = StemsManifest(
            versao: 1,
            grupos: [
                StemsManifest.Group(
                    nome: "Voz",
                    stems: [StemsManifest.Stem(id: "voz", nome: "Voz principal", faixa: 0, db: nil)]
                ),
                StemsManifest.Group(
                    nome: "Bateria",
                    stems: [StemsManifest.Stem(id: "bateria", nome: "Bateria", faixa: 1, db: nil)]
                )
            ],
            descartados: nil
        )
        let manifestFile = "Com Manifesto [stems].m4a"
        try await writeMultiTrackM4A(
            at: docsDir.appendingPathComponent(manifestFile),
            trackCount: 2,
            manifest: embeddedManifest
        )
        var itemWithManifest = DriveItem(
            id: "local-manifest-\(UUID().uuidString)",
            name: manifestFile,
            mimeType: "audio/mp4",
            size: 1024,
            folderName: nil,
            metaTitle: "Com Manifesto"
        )
        itemWithManifest.localRelativePath = manifestFile
        let trackWithManifest = StemsTrack(item: itemWithManifest)

        let player = StemsPlayer()
        player.offline = offline
        defer { player.forgetAll() }

        player.play(trackWithManifest, in: [trackWithManifest])
        let loadedManifestOK = await waitUntil(timeout: 5.0) { !player.isLoading }
        XCTAssertTrue(loadedManifestOK, "defaultLoad deveria concluir dentro do timeout")
        XCTAssertTrue(player.isReady)
        XCTAssertNil(player.errorMessage)
        XCTAssertNil(player.warningMessage)
        XCTAssertEqual(player.manifest, embeddedManifest)
        XCTAssertGreaterThan(player.duration, 0)
        XCTAssertTrue(player.hasPlayerItem)

        // 2. Arquivo .m4a multi-faixa sem manifesto: cai no fallback por faixa.
        let fallbackFile = "Sem Manifesto [stems].m4a"
        try await writeMultiTrackM4A(
            at: docsDir.appendingPathComponent(fallbackFile),
            trackCount: 2,
            manifest: nil
        )
        var itemWithoutManifest = DriveItem(
            id: "local-fallback-\(UUID().uuidString)",
            name: fallbackFile,
            mimeType: "audio/mp4",
            size: 1024,
            folderName: nil,
            metaTitle: "Sem Manifesto"
        )
        itemWithoutManifest.localRelativePath = fallbackFile
        let trackWithoutManifest = StemsTrack(item: itemWithoutManifest)

        player.play(trackWithoutManifest, in: [trackWithoutManifest])
        let loadedFallbackOK = await waitUntil(timeout: 5.0) { !player.isLoading }
        XCTAssertTrue(loadedFallbackOK, "defaultLoad sem manifesto deveria concluir dentro do timeout")
        XCTAssertTrue(player.isReady)
        XCTAssertNil(player.errorMessage)
        XCTAssertNil(player.warningMessage)
        XCTAssertEqual(player.manifest, StemsManifest.fallback(audioTrackCount: 2))
        XCTAssertGreaterThan(player.duration, 0)
    }

    func testDefaultLoadFailurePathsMissingCorruptAndNoAudioTracks() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let docsDir = tempDir.appendingPathComponent("Documents", isDirectory: true)
        let supportDir = tempDir.appendingPathComponent("AppSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let offline = OfflineManager(
            documentsDir: docsDir,
            appSupportDir: supportDir,
            scanOnInit: false
        )
        defer { offline.flushIndex() }

        let player = StemsPlayer()
        player.offline = offline
        defer { player.forgetAll() }

        // 1. Arquivo ausente no disco.
        var missingItem = DriveItem(
            id: "missing-\(UUID().uuidString)",
            name: "Ausente [stems].m4a",
            mimeType: "audio/mp4",
            size: 512,
            folderName: nil,
            metaTitle: "Ausente"
        )
        missingItem.localRelativePath = "nao-existe [stems].m4a"
        let missingTrack = StemsTrack(item: missingItem)

        player.play(missingTrack, in: [missingTrack])
        let missingDone = await waitUntil(timeout: 5.0) { !player.isLoading }
        XCTAssertTrue(missingDone)
        XCTAssertFalse(player.isReady)
        XCTAssertEqual(player.errorMessage, "O arquivo desta música não está no iPhone.")

        // 2. Arquivo corrompido.
        let corruptName = "Corrompido [stems].m4a"
        try Data("conteudo invalido que nao e um m4a".utf8)
            .write(to: docsDir.appendingPathComponent(corruptName))
        var corruptItem = DriveItem(
            id: "corrupt-\(UUID().uuidString)",
            name: corruptName,
            mimeType: "audio/mp4",
            size: 64,
            folderName: nil,
            metaTitle: "Corrompido"
        )
        corruptItem.localRelativePath = corruptName
        let corruptTrack = StemsTrack(item: corruptItem)

        player.play(corruptTrack, in: [corruptTrack])
        let corruptDone = await waitUntil(timeout: 5.0) { !player.isLoading }
        XCTAssertTrue(corruptDone)
        XCTAssertFalse(player.isReady)
        XCTAssertTrue(
            player.errorMessage?.hasPrefix("Não foi possível abrir os stems: ") == true,
            "Mensagem inesperada para arquivo corrompido: \(player.errorMessage ?? "nil")"
        )

        // 3. Arquivo de mídia válido sem faixas de áudio (somente vídeo).
        let noAudioName = "Sem Audio [stems].mp4"
        try await writeVideoOnlyMP4(at: docsDir.appendingPathComponent(noAudioName))
        var noAudioItem = DriveItem(
            id: "no-audio-\(UUID().uuidString)",
            name: noAudioName,
            mimeType: "video/mp4",
            size: 1024,
            folderName: nil,
            metaTitle: "Sem Audio"
        )
        noAudioItem.localRelativePath = noAudioName
        let noAudioTrack = StemsTrack(item: noAudioItem)

        player.play(noAudioTrack, in: [noAudioTrack])
        let noAudioDone = await waitUntil(timeout: 5.0) { !player.isLoading }
        XCTAssertTrue(noAudioDone)
        XCTAssertFalse(player.isReady)
        XCTAssertEqual(player.errorMessage, "Este arquivo não tem faixas de áudio.")
    }

    // MARK: - Mixagem em estado .ready

    func testReadyMixGainNormalizationProductAndPersistence() async throws {
        let track = makeTrack(title: "Faixa Ganhos")
        let setup = try makeMultiStemLoadedStems(for: track)
        let track0 = try XCTUnwrap(setup.loaded.compositionTracks[0])
        let track1 = try XCTUnwrap(setup.loaded.compositionTracks[1])
        let track2 = try XCTUnwrap(setup.loaded.compositionTracks[2])

        let player = StemsPlayer { _ in setup.loaded }
        defer { player.forgetAll() }
        player.play(track, in: [track])
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)

        // normalizedGain: limites (< 0, 0, 0.994, 0.995, 1.0, > 1.0).
        player.setGroupGain(-0.5, for: setup.bateria)
        XCTAssertEqual(player.groupGain(setup.bateria), 0.0, accuracy: 0.0001)
        XCTAssertEqual(player.mix.groupGains[setup.bateria.nome], 0.0)

        player.setGroupGain(0.994, for: setup.bateria)
        XCTAssertEqual(try XCTUnwrap(player.mix.groupGains[setup.bateria.nome]), 0.994, accuracy: 0.0001)

        player.setGroupGain(0.995, for: setup.bateria)
        XCTAssertNil(player.mix.groupGains[setup.bateria.nome])
        XCTAssertEqual(player.groupGain(setup.bateria), 1.0, accuracy: 0.0001)
        XCTAssertFalse(player.hasEdits)

        player.setGroupGain(1.5, for: setup.bateria)
        XCTAssertNil(player.mix.groupGains[setup.bateria.nome])
        XCTAssertEqual(player.groupGain(setup.bateria), 1.0, accuracy: 0.0001)

        // Produto groupVolume * stemGain em applyMix(to:).
        player.setGroupGain(0.5, for: setup.bateria)
        player.setStemGain(0.4, for: setup.bumbo)
        player.setStemGain(0.8, for: setup.caixa)

        XCTAssertTrue(player.hasEdits)
        XCTAssertEqual(try XCTUnwrap(volume(for: track0, in: setup.loaded.item.audioMix)), 0.20, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track1, in: setup.loaded.item.audioMix)), 0.40, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track2, in: setup.loaded.item.audioMix)), 1.0, accuracy: 0.001)
        XCTAssertEqual(StemsMixStore.load(for: track.id), player.mix)

        // Repetir o mesmo ganho com persist: true após arrasto (persist: false) deve comitar a mistura.
        player.setGroupGain(0.7, for: setup.voz, persist: false)
        XCTAssertNil(StemsMixStore.load(for: track.id).groupGains[setup.voz.nome])
        player.setGroupGain(0.7, for: setup.voz, persist: true)
        XCTAssertEqual(try XCTUnwrap(StemsMixStore.load(for: track.id).groupGains[setup.voz.nome]), 0.7, accuracy: 0.001)

        player.setStemGain(0.6, for: setup.vozStem, persist: false)
        XCTAssertNil(StemsMixStore.load(for: track.id).stemGains[setup.vozStem.id])
        player.setStemGain(0.6, for: setup.vozStem, persist: true)
        XCTAssertEqual(try XCTUnwrap(StemsMixStore.load(for: track.id).stemGains[setup.vozStem.id]), 0.6, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track2, in: setup.loaded.item.audioMix)), 0.42, accuracy: 0.001)
    }

    func testReadyMixUnmuteOutsideSoloAndRepeatedSoloToggle() async throws {
        let track = makeTrack(title: "Faixa Mute Solo")
        let setup = try makeMultiStemLoadedStems(for: track)
        let track0 = try XCTUnwrap(setup.loaded.compositionTracks[0])
        let track1 = try XCTUnwrap(setup.loaded.compositionTracks[1])
        let track2 = try XCTUnwrap(setup.loaded.compositionTracks[2])

        let player = StemsPlayer { _ in setup.loaded }
        defer { player.forgetAll() }
        player.play(track, in: [track])
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)

        // Mutar e desmutar fora de solo.
        player.toggleGroup(setup.bateria)
        XCTAssertFalse(player.isGroupOn(setup.bateria))
        XCTAssertEqual(player.mix.muted, ["Bateria"])
        XCTAssertEqual(try XCTUnwrap(volume(for: track0, in: setup.loaded.item.audioMix)), 0.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track1, in: setup.loaded.item.audioMix)), 0.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track2, in: setup.loaded.item.audioMix)), 1.0, accuracy: 0.001)

        player.toggleGroup(setup.bateria)
        XCTAssertTrue(player.isGroupOn(setup.bateria))
        XCTAssertTrue(player.mix.muted.isEmpty)
        XCTAssertEqual(try XCTUnwrap(volume(for: track0, in: setup.loaded.item.audioMix)), 1.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track1, in: setup.loaded.item.audioMix)), 1.0, accuracy: 0.001)

        // Ligar solo e desligar repetindo solo no mesmo grupo (preserva mute anterior).
        player.toggleGroup(setup.voz)
        XCTAssertEqual(player.mix.muted, ["Voz"])

        player.solo(setup.bateria)
        XCTAssertEqual(player.mix.solo, "Bateria")
        XCTAssertTrue(player.isGroupOn(setup.bateria))
        XCTAssertFalse(player.isGroupOn(setup.voz))
        XCTAssertEqual(try XCTUnwrap(volume(for: track0, in: setup.loaded.item.audioMix)), 1.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track2, in: setup.loaded.item.audioMix)), 0.0, accuracy: 0.001)

        player.solo(setup.bateria)
        XCTAssertNil(player.mix.solo)
        XCTAssertTrue(player.isGroupOn(setup.bateria))
        XCTAssertFalse(player.isGroupOn(setup.voz))
        XCTAssertEqual(player.mix.muted, ["Voz"])
        XCTAssertEqual(try XCTUnwrap(volume(for: track0, in: setup.loaded.item.audioMix)), 1.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track2, in: setup.loaded.item.audioMix)), 0.0, accuracy: 0.001)
    }

    func testReadyMixResetLevelsAndResetMix() async throws {
        let track = makeTrack(title: "Faixa Reset")
        let setup = try makeMultiStemLoadedStems(for: track)
        let track0 = try XCTUnwrap(setup.loaded.compositionTracks[0])
        let track1 = try XCTUnwrap(setup.loaded.compositionTracks[1])
        let track2 = try XCTUnwrap(setup.loaded.compositionTracks[2])

        let player = StemsPlayer { _ in setup.loaded }
        defer { player.forgetAll() }
        player.play(track, in: [track])
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)

        player.setGroupGain(0.5, for: setup.bateria)
        player.setStemGain(0.4, for: setup.bumbo)
        player.setStemGain(0.6, for: setup.caixa)
        player.setGroupGain(0.7, for: setup.voz)
        player.toggleGroup(setup.bateria)

        // resetLevels(of:) limpa ganhos do grupo e de seus stems, sem afetar mute nem outros grupos.
        player.resetLevels(of: setup.bateria)
        XCTAssertNil(player.mix.groupGains[setup.bateria.nome])
        XCTAssertNil(player.mix.stemGains[setup.bumbo.id])
        XCTAssertNil(player.mix.stemGains[setup.caixa.id])
        XCTAssertEqual(player.mix.muted, ["Bateria"])
        XCTAssertEqual(try XCTUnwrap(player.mix.groupGains[setup.voz.nome]), 0.7, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track0, in: setup.loaded.item.audioMix)), 0.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track2, in: setup.loaded.item.audioMix)), 0.7, accuracy: 0.001)

        // Desmutando Bateria confirma que seus níveis voltaram a 1.0.
        player.toggleGroup(setup.bateria)
        XCTAssertEqual(try XCTUnwrap(volume(for: track0, in: setup.loaded.item.audioMix)), 1.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track1, in: setup.loaded.item.audioMix)), 1.0, accuracy: 0.001)

        // resetMix() limpa solo, mutes e todos os ganhos no estado, no AVAudioMix e no StemsMixStore.
        player.solo(setup.voz)
        player.resetMix()
        XCTAssertTrue(player.mix.isEmpty)
        XCTAssertFalse(player.hasEdits)
        XCTAssertTrue(StemsMixStore.load(for: track.id).isEmpty)
        XCTAssertEqual(try XCTUnwrap(volume(for: track0, in: setup.loaded.item.audioMix)), 1.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track1, in: setup.loaded.item.audioMix)), 1.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: track2, in: setup.loaded.item.audioMix)), 1.0, accuracy: 0.001)
    }

    func testReadyMixThrottlingAndWillResignActiveCommit() async throws {
        let track = makeTrack(title: "Faixa Throttle")
        let setup = try makeMultiStemLoadedStems(for: track)
        let track2 = try XCTUnwrap(setup.loaded.compositionTracks[2])

        let player = StemsPlayer { _ in setup.loaded }
        defer { player.forgetAll() }
        player.play(track, in: [track])
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)

        // Atualiza lastAudioMixApplyTime imediatamente antes dos arrastos (persist: false).
        player.setGroupGain(0.8, for: setup.voz, persist: true)
        XCTAssertEqual(try XCTUnwrap(volume(for: track2, in: setup.loaded.item.audioMix)), 0.8, accuracy: 0.001)

        // Dentro da janela de 1/30 s: chamadas consecutivas com persist: false ficam agendadas (coalescidas).
        player.setGroupGain(0.3, for: setup.voz, persist: false)
        player.setGroupGain(0.6, for: setup.voz, persist: false)
        XCTAssertEqual(try XCTUnwrap(volume(for: track2, in: setup.loaded.item.audioMix)), 0.8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(StemsMixStore.load(for: track.id).groupGains[setup.voz.nome]), 0.8, accuracy: 0.001)

        // Após a janela de throttling (~33 ms), o valor coalescido (0.6) é aplicado no AVAudioMix sem gravar em disco.
        let throttledApplied = await waitUntil(timeout: 1.0, pollIntervalNanoseconds: 5_000_000) {
            guard let v = self.volume(for: track2, in: setup.loaded.item.audioMix) else { return false }
            return abs(v - 0.6) < 0.001
        }
        XCTAssertTrue(throttledApplied, "scheduleApplyMix deveria aplicar o ganho coalescido após a janela de 30 Hz")
        XCTAssertEqual(try XCTUnwrap(StemsMixStore.load(for: track.id).groupGains[setup.voz.nome]), 0.8, accuracy: 0.001)

        // Depois de ultrapassar 1/30 s sem aplicar, novo arrasto aplica imediatamente no AVAudioMix.
        try await Task.sleep(nanoseconds: 50_000_000)
        player.setGroupGain(0.35, for: setup.voz, persist: false)
        XCTAssertEqual(try XCTUnwrap(volume(for: track2, in: setup.loaded.item.audioMix)), 0.35, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(StemsMixStore.load(for: track.id).groupGains[setup.voz.nome]), 0.8, accuracy: 0.001)

        // Ir para segundo plano (UIApplication.willResignActiveNotification) comita a mistura pendente.
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        let resignedCommitted = await waitUntil(timeout: 1.0, pollIntervalNanoseconds: 5_000_000) {
            guard let saved = StemsMixStore.load(for: track.id).groupGains[setup.voz.nome] else { return false }
            return abs(saved - 0.35) < 0.001
        }
        XCTAssertTrue(resignedCommitted, "willResignActiveNotification deveria gravar a mistura pendente no StemsMixStore")
    }

    // MARK: - Fila, skip(by:), RemoteCommandTarget e rota de áudio

    func testQueueNavigationBoundariesSkipAndEndOfQueueStop() async {
        resetNowPlayingOnTeardown()
        let trackA = makeTrack(title: "Faixa A")
        let trackB = makeTrack(title: "Faixa B")
        let queue = [trackA, trackB]
        let loadedA = makeLoadedStems(for: trackA, groupNames: ["Voz"], duration: 180)
        let loadedB = makeLoadedStems(for: trackB, groupNames: ["Bateria"], duration: 150)

        let mainPlayer = AudioPlayerManager()
        let player = StemsPlayer { t in
            t.id == trackA.id ? loadedA : loadedB
        }
        player.mainPlayer = mainPlayer
        defer { player.forgetAll() }

        var seeks: [RecordedSeek] = []
        var simulatedTime: Double = 0
        player.seekHandlerForTesting = { target, before, after, completion in
            seeks.append(RecordedSeek(target: target, toleranceBefore: before, toleranceAfter: after, completion: completion))
        }
        player.currentTimeForTesting = { simulatedTime }

        // Começa em Faixa A (index == 0).
        player.play(trackA, in: queue)
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackA.id)

        // previous() em index == 0 reinicia para 0 sem trocar de faixa.
        simulatedTime = 1.5
        player.previous()
        XCTAssertEqual(player.current?.id, trackA.id)
        XCTAssertEqual(seeks.count, 1)
        XCTAssertEqual(seeks.last?.target.seconds ?? -1, 0, accuracy: 0.01)
        simulatedTime = 0
        seeks[0].completion(true)
        await yieldToMainActor()

        // skip(by:) positivo, negativo e clamp nos limites [0, duration].
        seeks.removeAll()
        simulatedTime = 40
        player.skip(by: 15)
        XCTAssertEqual(seeks.last?.target.seconds ?? -1, 55, accuracy: 0.01)
        XCTAssertEqual(player.clock.time, 55, accuracy: 0.01)
        simulatedTime = 55
        seeks.last?.completion(true)
        await yieldToMainActor()

        player.skip(by: -20)
        XCTAssertEqual(seeks.last?.target.seconds ?? -1, 35, accuracy: 0.01)
        simulatedTime = 35
        seeks.last?.completion(true)
        await yieldToMainActor()

        simulatedTime = 175
        player.skip(by: 30)
        XCTAssertEqual(seeks.last?.target.seconds ?? -1, 180, accuracy: 0.01)
        simulatedTime = 180
        seeks.last?.completion(true)
        await yieldToMainActor()

        simulatedTime = 5
        player.skip(by: -20)
        XCTAssertEqual(seeks.last?.target.seconds ?? -1, 0, accuracy: 0.01)
        simulatedTime = 0
        seeks.last?.completion(true)
        await yieldToMainActor()

        // Avança para a última faixa (Faixa B).
        player.next()
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertTrue(player.isPlaying)

        // previous() com position > 3 apenas reinicia para 0 sem voltar para Faixa A.
        seeks.removeAll()
        simulatedTime = 12
        player.previous()
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertTrue(player.isReady)
        XCTAssertEqual(seeks.count, 1)
        XCTAssertEqual(seeks[0].target.seconds, 0, accuracy: 0.01)
        simulatedTime = 0
        seeks[0].completion(true)
        await yieldToMainActor()

        // next() na última faixa pausa e faz seek para 0.
        seeks.removeAll()
        simulatedTime = 50
        player.next()
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(seeks.count, 1)
        XCTAssertEqual(seeks[0].target.seconds, 0, accuracy: 0.01)
        XCTAssertEqual(player.clock.time, 0, accuracy: 0.01)
        simulatedTime = 0
        seeks[0].completion(true)
        await yieldToMainActor()

        // Fim da fila em trackFinished para reprodução e atualiza clock para duration.
        player.resume()
        XCTAssertTrue(player.isPlaying)
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: loadedB.item)
        await yieldToMainActor()

        XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertEqual(player.clock.time, 150, accuracy: 0.01)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
    }

    func testRemoteCommandTargetMethodsInReadyState() async {
        let trackA = makeTrack(title: "Remoto A")
        let trackB = makeTrack(title: "Remoto B")
        let queue = [trackA, trackB]
        let loadedA = makeLoadedStems(for: trackA, groupNames: ["Voz"], duration: 180)
        let loadedB = makeLoadedStems(for: trackB, groupNames: ["Bateria"], duration: 180)

        let player = StemsPlayer { t in
            t.id == trackA.id ? loadedA : loadedB
        }
        defer { player.forgetAll() }

        var seeks: [RecordedSeek] = []
        var playCalls = 0
        var simulatedTime: Double = 0
        player.seekHandlerForTesting = { target, before, after, completion in
            seeks.append(RecordedSeek(target: target, toleranceBefore: before, toleranceAfter: after, completion: completion))
        }
        player.onPlayForTesting = { playCalls += 1 }
        player.currentTimeForTesting = { simulatedTime }

        player.play(trackA, in: queue)
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)
        XCTAssertTrue(player.isPlaying)
        let playsAfterStart = playCalls

        // 1. remotePlay() quando já está tocando é no-op.
        player.remotePlay()
        XCTAssertEqual(playCalls, playsAfterStart)
        XCTAssertTrue(player.isPlaying)

        // 2. remotePause() pausa; chamar de novo quando já pausado mantém pausado.
        player.remotePause()
        XCTAssertFalse(player.isPlaying)
        player.remotePause()
        XCTAssertFalse(player.isPlaying)

        // 3. remotePlay() quando pausado retoma reprodução.
        player.remotePlay()
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(playCalls, playsAfterStart + 1)

        // 4. remoteToggle() alterna pausa e retomada.
        player.remoteToggle()
        XCTAssertFalse(player.isPlaying)
        player.remoteToggle()
        XCTAssertTrue(player.isPlaying)

        // 5. remoteSeek(to:) encaminha para seek(to:).
        seeks.removeAll()
        player.remoteSeek(to: 75)
        XCTAssertEqual(seeks.count, 1)
        XCTAssertEqual(seeks[0].target.seconds, 75, accuracy: 0.01)
        XCTAssertEqual(player.clock.time, 75, accuracy: 0.01)
        simulatedTime = 75
        seeks[0].completion(true)
        await yieldToMainActor()

        // 6. remoteNext() avança para Faixa B e remotePrevious() (com position <= 3) volta para Faixa A.
        player.remoteNext()
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertTrue(player.isPlaying)

        simulatedTime = 1.0
        player.remotePrevious()
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackA.id)
        XCTAssertTrue(player.isPlaying)
    }

    func testAudioSessionRouteChangePausesOnlyOnOldDeviceUnavailable() async throws {
        let track = makeTrack(title: "Faixa Fone")
        let loaded = makeLoadedStems(for: track, groupNames: ["Voz", "Bateria"], duration: 180)
        let group = loaded.manifest.grupos[0]

        let player = StemsPlayer { _ in loaded }
        defer { player.forgetAll() }

        player.play(track, in: [track])
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)
        XCTAssertTrue(player.isPlaying)

        // Edição pendente deve ser comitada ao pausar na desconexão do fone.
        player.setGroupGain(0.55, for: group, persist: false)
        XCTAssertNil(StemsMixStore.load(for: track.id).groupGains[group.nome])

        // Outras razões ou nil não pausam.
        player.audioSessionRouteDidChange(reason: .newDeviceAvailable)
        XCTAssertTrue(player.isPlaying)
        player.audioSessionRouteDidChange(reason: nil)
        XCTAssertTrue(player.isPlaying)

        // Fone desconectado (.oldDeviceUnavailable) pausa e comita a mistura.
        player.audioSessionRouteDidChange(reason: .oldDeviceUnavailable)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(try XCTUnwrap(StemsMixStore.load(for: track.id).groupGains[group.nome]), 0.55, accuracy: 0.001)

        // Já pausado: chamar novamente permanece pausado sem erro.
        player.audioSessionRouteDidChange(reason: .oldDeviceUnavailable)
        XCTAssertFalse(player.isPlaying)
    }
}
