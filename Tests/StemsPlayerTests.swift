import AVFoundation
import MediaPlayer
import Observation
import os
import XCTest
@testable import Octo

@MainActor
final class StemsPlayerTests: XCTestCase {

    // MARK: - Helpers

    private func makeTrack(id: String = UUID().uuidString, title: String) -> StemsTrack {
        addTeardownBlock {
            await MainActor.run {
                StemsMixStore.save(StemsMix(), for: id)
            }
        }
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

        init(asset: AVAsset = AVMutableComposition(), status: AVPlayerItem.Status = .unknown, error: Error? = nil) {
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

    private func yieldToMainActor() async {
        await Task.yield()
        await Task.yield()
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
        pending[trackA.id]?.finish(with: makeLoadedStems(for: trackA, groupNames: ["Voz"], duration: 180))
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
        pending[trackB.id]?.finish(with: makeLoadedStems(for: trackB, groupNames: ["Bateria"], duration: 180))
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

    // MARK: - Live slider previews

    func testPreviewGainsUpdateAudioMixWithoutMutatingMixOrPersisting() async throws {
        let track = makeTrack(title: "Faixa Prévia")
        let loaded = makeLoadedStems(for: track, groupNames: ["Voz principal", "Bateria"])
        let voz = loaded.manifest.grupos[0]
        let vozStem = voz.stems[0]
        let vozTrack = try XCTUnwrap(loaded.compositionTracks[0])
        let bateriaTrack = try XCTUnwrap(loaded.compositionTracks[1])

        let player = StemsPlayer { _ in loaded }
        player.play(track, in: [track])
        await yieldToMainActor()

        let mixInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = player.mix
        } onChange: {
            mixInvalidated.withLock { $0 = true }
        }

        player.previewGroupGain(0.5, for: voz)
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertFalse(mixInvalidated.withLock { $0 })
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertFalse(player.hasEdits)
        XCTAssertEqual(player.groupGain(voz), 1.0, accuracy: 0.001)
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 0.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: bateriaTrack, in: loaded.item.audioMix)), 1.0, accuracy: 0.001)

        player.previewStemGain(0.4, for: vozStem)
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertFalse(mixInvalidated.withLock { $0 })
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertFalse(player.hasEdits)
        XCTAssertEqual(player.stemGain(vozStem), 1.0, accuracy: 0.001)
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 0.2, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: bateriaTrack, in: loaded.item.audioMix)), 1.0, accuracy: 0.001)
    }

    func testCommitMixFoldsLiveOverridesIntoMixAndPersists() async throws {
        let track = makeTrack(title: "Faixa Commit Prévia")
        let loaded = makeLoadedStems(for: track, groupNames: ["Voz principal", "Bateria"])
        let voz = loaded.manifest.grupos[0]
        let vozStem = voz.stems[0]
        let vozTrack = try XCTUnwrap(loaded.compositionTracks[0])

        let player = StemsPlayer { _ in loaded }
        player.play(track, in: [track])
        await yieldToMainActor()

        player.previewGroupGain(0.6, for: voz)
        player.previewStemGain(0.5, for: vozStem)
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())

        // Mesmo sem esperar o timer de 30 Hz, commitMix() incorpora as prévias e grava no disco.
        player.commitMix()

        XCTAssertEqual(player.mix.groupGains[voz.nome] ?? -1, 0.6, accuracy: 0.001)
        XCTAssertEqual(player.mix.stemGains[vozStem.id] ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(StemsMixStore.load(for: track.id), player.mix)
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 0.3, accuracy: 0.001)

        // Confirma que os overrides transitórios foram limpos após o commit.
        player.setGroupGain(1.0, for: voz)
        XCTAssertNil(player.mix.groupGains[voz.nome])
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 0.5, accuracy: 0.001)
    }

    func testSetGainReturningToBaselineClearsLiveOverrideAndRestoresAudioMix() async throws {
        let track = makeTrack(title: "Faixa Volta Baseline")
        let loaded = makeLoadedStems(for: track, groupNames: ["Voz principal"])
        let voz = loaded.manifest.grupos[0]
        let vozStem = voz.stems[0]
        let vozTrack = try XCTUnwrap(loaded.compositionTracks[0])

        let player = StemsPlayer { _ in loaded }
        player.play(track, in: [track])
        await yieldToMainActor()

        player.previewGroupGain(0.4, for: voz)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 0.4, accuracy: 0.001)

        player.setGroupGain(1.0, for: voz)
        XCTAssertNil(player.mix.groupGains[voz.nome])
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 1.0, accuracy: 0.001)

        player.previewStemGain(0.3, for: vozStem)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 0.3, accuracy: 0.001)

        player.setStemGain(1.0, for: vozStem)
        XCTAssertNil(player.mix.stemGains[vozStem.id])
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 1.0, accuracy: 0.001)
    }

    func testResetLevelsAndResetMixClearLiveOverrides() async throws {
        let track = makeTrack(title: "Faixa Reset Prévia")
        let loaded = makeLoadedStems(for: track, groupNames: ["Voz principal", "Bateria"])
        let voz = loaded.manifest.grupos[0]
        let bateria = loaded.manifest.grupos[1]
        let vozStem = voz.stems[0]
        let vozTrack = try XCTUnwrap(loaded.compositionTracks[0])
        let bateriaTrack = try XCTUnwrap(loaded.compositionTracks[1])

        let player = StemsPlayer { _ in loaded }
        player.play(track, in: [track])
        await yieldToMainActor()

        player.previewGroupGain(0.3, for: voz)
        player.previewStemGain(0.5, for: vozStem)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 0.15, accuracy: 0.001)

        player.resetLevels(of: voz)
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 1.0, accuracy: 0.001)

        player.previewGroupGain(0.25, for: voz)
        player.previewGroupGain(0.5, for: bateria)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 0.25, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: bateriaTrack, in: loaded.item.audioMix)), 0.5, accuracy: 0.001)

        player.resetMix()
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertEqual(StemsMixStore.load(for: track.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: vozTrack, in: loaded.item.audioMix)), 1.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(volume(for: bateriaTrack, in: loaded.item.audioMix)), 1.0, accuracy: 0.001)
    }

    func testTrackSwitchCommitsAndClearsLiveOverridesBeforeLoadingNextTrack() async throws {
        let trackA = makeTrack(title: "Faixa A Prévia")
        let trackB = makeTrack(title: "Faixa B Prévia")
        let loadedA = makeLoadedStems(for: trackA, groupNames: ["Voz principal"])
        let loadedB = makeLoadedStems(for: trackB, groupNames: ["Voz principal"])
        let vozA = loadedA.manifest.grupos[0]
        let stemA = vozA.stems[0]
        let trackBComp = try XCTUnwrap(loadedB.compositionTracks[0])

        let player = StemsPlayer { t in
            t.id == trackA.id ? loadedA : loadedB
        }

        player.play(trackA, in: [trackA, trackB])
        await yieldToMainActor()
        XCTAssertTrue(player.isReady)

        player.previewGroupGain(0.4, for: vozA)
        player.previewStemGain(0.5, for: stemA)

        // Trocar de faixa no meio do arrasto grava a prévia da Faixa A e não vaza para a Faixa B.
        player.play(trackB, in: [trackA, trackB])
        await yieldToMainActor()

        let savedA = StemsMixStore.load(for: trackA.id)
        XCTAssertEqual(savedA.groupGains[vozA.nome] ?? -1, 0.4, accuracy: 0.001)
        XCTAssertEqual(savedA.stemGains[stemA.id] ?? -1, 0.5, accuracy: 0.001)

        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.current?.id, trackB.id)
        XCTAssertEqual(player.mix, StemsMix())
        XCTAssertEqual(StemsMixStore.load(for: trackB.id), StemsMix())
        XCTAssertEqual(try XCTUnwrap(volume(for: trackBComp, in: loadedB.item.audioMix)), 1.0, accuracy: 0.001)
    }
}
