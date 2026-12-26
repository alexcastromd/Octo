import AVFoundation
import XCTest
@testable import Octo

/// Cronometra a função principal de reprodução: transição gapless vs normal, zapping rápido,
/// controles e persistência de sessão com fila de 2.000 faixas, operações de fila e comparação A/B.
///
/// Só mede, sem reprovar por lentidão.
@MainActor
final class PlaybackTimingTests: PlaybackTimingTestCase {

    func testGaplessVsStandardNextTrack() async throws {
        var tracks: [DriveItem] = []
        for idx in 0..<3 {
            let name = "gapless-\(idx).caf"
            let size = try SyntheticAudio.writeCAF(
                to: dir.appendingPathComponent(name),
                layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C,
                sampleRate: 48_000,
                seconds: 6
            )
            tracks.append(SyntheticAudio.makeTrack(id: "g-\(idx)", filename: name, size: size, seconds: 6, channels: 8))
        }

        let player = makePlayer()
        player.keepMixerBetweenTracks = false
        player.setRepeatMode(.all)
        defer { stopPlayer(player) }

        // Com gapless pronto: a próxima já está inserida no AVQueuePlayer.
        player.gaplessEnabled = true
        await player.playInOrder(list: tracks)
        let primedFirst = await TimingBench.wait("preparação gapless inicial") { player.hasGaplessNextForTesting }
        XCTAssertTrue(primedFirst)

        var gaplessTimes: [Double] = []
        gaplessTimes.reserveCapacity(7)
        for rep in 0..<8 {
            if rep > 0 {
                let primed = await TimingBench.wait("preparação gapless #\(rep)") { player.hasGaplessNextForTesting }
                XCTAssertTrue(primed)
            }
            let prevID = player.currentTrack?.id
            let start = DispatchTime.now().uptimeNanoseconds
            await player.nextTrack()
            let elapsed = TimingBench.milliseconds(since: start)
            XCTAssertNotEqual(player.currentTrack?.id, prevID)
            if rep > 0 { gaplessTimes.append(elapsed) }
        }
        TimingBench.report("Reprodução · avançar faixa sem pausa (gapless pronto)", gaplessTimes)

        // Sem gapless: cada avanço recria o player e reabre a faixa do disco.
        player.gaplessEnabled = false
        await player.playInOrder(list: tracks)
        var standardTimes: [Double] = []
        standardTimes.reserveCapacity(7)
        for rep in 0..<8 {
            let ready = await TimingBench.wait("inspeção sem gapless #\(rep)") { player.streamInfo.isInspected }
            XCTAssertTrue(ready)
            let prevID = player.currentTrack?.id
            let start = DispatchTime.now().uptimeNanoseconds
            await player.nextTrack()
            let elapsed = TimingBench.milliseconds(since: start)
            XCTAssertNotEqual(player.currentTrack?.id, prevID)
            if rep > 0 { standardTimes.append(elapsed) }
        }
        TimingBench.report("Reprodução · avançar faixa sem gapless (carga normal)", standardTimes)
    }

    func testRapidTrackZapping() async throws {
        let layouts: [(AudioChannelLayoutTag, Int)] = [
            (kAudioChannelLayoutTag_Stereo, 2),
            (kAudioChannelLayoutTag_MPEG_5_1_A, 6),
            (kAudioChannelLayoutTag_MPEG_7_1_C, 8),
            (kAudioChannelLayoutTag_Stereo, 2),
            (kAudioChannelLayoutTag_MPEG_5_1_A, 6),
            (kAudioChannelLayoutTag_MPEG_7_1_C, 8)
        ]
        var tracks: [DriveItem] = []
        for (idx, spec) in layouts.enumerated() {
            let name = "zap-\(idx).caf"
            let size = try SyntheticAudio.writeCAF(
                to: dir.appendingPathComponent(name),
                layoutTag: spec.0,
                sampleRate: 48_000,
                seconds: 4
            )
            tracks.append(SyntheticAudio.makeTrack(id: "z-\(idx)", filename: name, size: size, seconds: 4, channels: spec.1))
        }

        let player = makePlayer()
        player.gaplessEnabled = false
        player.keepMixerBetweenTracks = false
        player.setRepeatMode(.all)
        defer { stopPlayer(player) }

        await player.playInOrder(list: tracks)
        await TimingBench.measureAsync("Reprodução · pular 5 faixas seguidas (zapping)", repetitions: 7) {
            let startID = player.currentTrack?.id
            for _ in 0..<5 {
                await player.nextTrack()
            }
            XCTAssertNotEqual(player.currentTrack?.id, startID)
            XCTAssertTrue(player.isPlaying)
        }
    }

    func testPlayPauseAndSeekWithHugeQueue() async throws {
        // Dois arquivos físicos reais reaproveitados por 2.000 itens com IDs distintos,
        // evitando ocupar gigabytes no simulador enquanto exercitamos fila, sessão e troca.
        let fileA = "huge-a.caf"
        let fileB = "huge-b.caf"
        let sizeA = try SyntheticAudio.writeCAF(
            to: dir.appendingPathComponent(fileA),
            layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C,
            sampleRate: 48_000,
            seconds: 4
        )
        let sizeB = try SyntheticAudio.writeCAF(
            to: dir.appendingPathComponent(fileB),
            layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C,
            sampleRate: 48_000,
            seconds: 4
        )
        let tracks = (0..<2000).map { i in
            SyntheticAudio.makeTrack(
                id: "t-\(i)",
                filename: i.isMultiple(of: 2) ? fileA : fileB,
                size: i.isMultiple(of: 2) ? sizeA : sizeB,
                seconds: 4,
                channels: 8,
                title: "Faixa \(i)",
                artist: "Artista \(i % 80)",
                album: "Álbum \(i / 12)",
                trackNumber: (i % 12) + 1
            )
        }

        let player = makePlayer()
        player.gaplessEnabled = false
        player.keepMixerBetweenTracks = false
        player.setRepeatMode(.all)
        defer { stopPlayer(player) }

        await player.play(track: tracks[1000], in: tracks)
        let ready = await TimingBench.wait("faixa 1000 pronta") { player.streamInfo.isInspected }
        XCTAssertTrue(ready)

        TimingBench.measure("Reprodução · pausar e retomar com fila de 2000 faixas", repetitions: 15) {
            player.togglePlayPause()
            XCTAssertFalse(player.isPlaying)
            player.togglePlayPause()
            XCTAssertTrue(player.isPlaying)
        }

        TimingBench.measure("Reprodução · seek único com fila de 2000 faixas", repetitions: 15) {
            player.seek(to: 2.0)
        }

        await TimingBench.measureAsync("Reprodução · avançar faixa com fila de 2000 faixas", repetitions: 7) {
            let prevID = player.currentTrack?.id
            await player.nextTrack()
            XCTAssertNotEqual(player.currentTrack?.id, prevID)
            XCTAssertTrue(player.isPlaying)
        }
    }

    func testSessionSaveAndColdRestoreWithHugeQueue() throws {
        let suiteName = "OctoDesempenho-Session-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let sessionDir = dir.appendingPathComponent("session-store", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: sessionDir)
        }

        let items = (0..<2000).map { i in
            SyntheticAudio.makeTrack(
                id: "s-\(i)",
                filename: "faixa-\(i).flac",
                size: 50_000_000,
                seconds: 240,
                channels: 8,
                title: "Faixa Completa \(i)",
                artist: "Artista \(i % 100)",
                album: "Álbum \(i / 10)",
                trackNumber: (i % 10) + 1
            )
        }
        var queue = PlaybackQueue()
        queue.restore(items: items, original: items, index: 1000, isShuffled: false)

        let warmStore = PlaybackSessionStore(defaults: defaults, directory: sessionDir)
        warmStore.save(queue, current: items[1000], time: 42.5)
        warmStore.flush()

        TimingBench.measure("Sessão · salvar posição na thread da tela (fila inalterada, 2000 faixas)", repetitions: 15) {
            warmStore.save(queue, current: items[1000], time: 43.0)
        }

        TimingBench.measure("Sessão · gravar fila alterada em disco (janela de 1000 faixas)", repetitions: 10) {
            let store = PlaybackSessionStore(defaults: defaults, directory: sessionDir)
            store.save(queue, current: items[1000], time: 44.0)
            store.flush()
        }

        TimingBench.measure("Sessão · restaurar sessão a frio (1000 faixas do disco)", repetitions: 15) {
            let store = PlaybackSessionStore(defaults: defaults, directory: sessionDir)
            let restored = store.load()
            XCTAssertEqual(restored?.queue.count, PlaybackQueue.sessionLimit)
            XCTAssertEqual(restored?.currentTrack?.id, "s-1000")
        }
    }

    func testQueueOperationsAtLibraryScale() {
        let items = (0..<2000).map { i in
            SyntheticAudio.makeTrack(
                id: "q-\(i)",
                filename: "faixa-\(i).flac",
                size: 40_000_000,
                seconds: 200,
                channels: 6,
                title: "Música \(i)",
                artist: "Artista \(i % 50)",
                album: "Álbum \(i / 12)",
                trackNumber: (i % 12) + 1
            )
        }

        TimingBench.measure("Fila 2000 faixas · iniciar e alternar aleatório", repetitions: 15) {
            var q = PlaybackQueue()
            q.start(items[500], in: items)
            q.toggleShuffle(current: items[500])
            q.toggleShuffle(current: items[500])
            XCTAssertEqual(q.items.count, 2000)
            XCTAssertEqual(q.currentIndex, 500)
        }

        var baseQueue = PlaybackQueue()
        baseQueue.start(items[500], in: items)
        TimingBench.measure("Fila 2000 faixas · editar A seguir (inserir, fim, mover, remover)", repetitions: 15) {
            var q = baseQueue
            q.insertNext(items[1800], currentID: "q-500")
            q.append(items[10], currentID: "q-500")
            q.moveUpNext(fromOffsets: IndexSet([0]), toOffset: 50)
            q.removeUpNext(atOffsets: IndexSet([0, 5, 10]), currentID: "q-500")
            XCTAssertEqual(q.items[q.currentIndex].id, "q-500")
        }

        let deletedIDs = Set((0..<200).map { "q-\($0)" })
        var updates: [String: DriveItem] = [:]
        for i in 1000..<1200 {
            var updated = items[i]
            updated.metaTitle = "Editada \(i)"
            updates[updated.id] = updated
        }
        TimingBench.measure("Fila 2000 faixas · remover 200 apagadas e atualizar metadados", repetitions: 15) {
            var q = baseQueue
            q.removeDeleted(localImportIDs: deletedIDs, currentID: "q-500")
            q.replaceTracks(updates)
            XCTAssertEqual(q.items.count, 1800)
        }
    }

    func testComparePlayerLoadSwitchAndSeek() async throws {
        let urlA = dir.appendingPathComponent("compare-71-96k.caf")
        let urlB = dir.appendingPathComponent("compare-71-48k.caf")
        _ = try SyntheticAudio.writeCAF(
            to: urlA, layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C, sampleRate: 96_000, seconds: 10
        )
        _ = try SyntheticAudio.writeCAF(
            to: urlB, layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C, sampleRate: 48_000, seconds: 10
        )

        let compare = ComparePlayer(sessionCoordinator: coordinator, lifecycle: lifecycle)
        defer { compare.stop() }

        await TimingBench.measureAsync("Comparar A/B · carregar duas versões 7.1", repetitions: 7) {
            await compare.load(urls: [urlA, urlB])
            XCTAssertNil(compare.errorMessage)
            XCTAssertGreaterThan(compare.duration, 9)
        }

        compare.togglePlay()
        XCTAssertTrue(compare.isPlaying)

        TimingBench.measure("Comparar A/B · 20 trocas A ⇄ B tocando", repetitions: 15) {
            for _ in 0..<20 {
                compare.toggleSide()
            }
        }

        TimingBench.measure("Comparar A/B · seek sincronizado nos dois players", repetitions: 15) {
            compare.seek(to: 5.0)
        }
    }
}
