import AVFoundation
import XCTest
@testable import Octo

/// Player da biblioteca: retomar a sessão, mixer entre faixas, token vencido e interrupções.
@MainActor
final class MainPlayerTests: PlayerTestCase {

    /// Play pela tela bloqueada ou Siri com o app fechado: volta à mesma faixa e toca.
    func testExternalPlayAfterRelaunchResumesSavedSession() async throws {
        let tracks = [try makeTrack("a"), try makeTrack("b")]
        let player = makePlayer()
        await player.play(track: tracks[1], in: tracks)
        player.togglePlayPause() // pausar salva a sessão

        let relaunched = makePlayer()
        XCTAssertNil(relaunched.currentTrack)
        await relaunched.handleExternalTogglePlayPause()
        defer { if relaunched.isPlaying { relaunched.togglePlayPause() } }

        XCTAssertEqual(relaunched.currentTrack?.id, "b")
        XCTAssertEqual(relaunched.queue.map(\.id), ["a", "b"])
        XCTAssertTrue(relaunched.isPlaying)
    }

    func testMixerIsKeptOnNextTrackBeforeItStarts() async throws {
        let saved = UserDefaults.standard.object(forKey: "keepMixerBetweenTracks")
        defer { UserDefaults.standard.set(saved, forKey: "keepMixerBetweenTracks") }
        let tracks = [try makeTrack("a"), try makeTrack("b")]
        let player = makePlayer()
        player.keepMixerBetweenTracks = true
        await player.playInOrder(list: tracks)
        defer { if player.isPlaying { player.togglePlayPause() } }
        await wait("nomes dos canais") { !player.channelLabels.isEmpty }

        player.toggleMute(channel: 0)
        await player.nextTrack()

        XCTAssertEqual(player.currentTrack?.id, "b")
        XCTAssertEqual(player.mutedChannels, [0])
        XCTAssertTrue(player.hasInstalledAudioMixForTesting)
    }

    /// Trocar rápido de faixa: o carregamento antigo não pode tomar o lugar da nova.
    func testStaleLoadDoesNotReplaceNewTrack() async throws {
        let tracks = [try makeTrack("a"), try makeTrack("b")]
        let player = makePlayer()
        await player.playInOrder(list: tracks)
        defer { if player.isPlaying { player.togglePlayPause() } }
        let staleGeneration = player.currentLoadGenerationForTesting
        await player.nextTrack()

        let started = await player.invokeStartupPhaseForTesting(
            asset: AVURLAsset(url: dir.appendingPathComponent("a.wav")),
            trackID: "a",
            generation: staleGeneration
        )
        XCTAssertFalse(started)
        XCTAssertEqual(player.currentTrack?.id, "b")
    }

    func testExpiredDriveTokenReloadsStreamBeforePlaying() async throws {
        let player = makePlayer()
        await player.playInOrder(list: [try makeTrack("a")])
        player.togglePlayPause()

        var reloads = 0
        var reloadWorks = true
        player.reloadStreamOverrideForTesting = { _, _, _ in
            reloads += 1
            return reloadWorks
        }

        player.setStreamTokenExpiryForTesting(Date().addingTimeInterval(-60))
        await player.handleExternalTogglePlayPause()
        XCTAssertEqual(reloads, 1)
        XCTAssertTrue(player.isPlaying)

        player.togglePlayPause()
        reloadWorks = false
        player.setStreamTokenExpiryForTesting(Date().addingTimeInterval(-60))
        await player.handleExternalTogglePlayPause()
        XCTAssertFalse(player.isPlaying, "sem conseguir renovar, não pode fingir que toca")
        XCTAssertNotNil(player.errorMessage)
    }

    /// Queda de rede no streaming: tenta retomar uma vez no mesmo ponto e depois desiste (sem laço infinito).
    func testStreamFailureRetriesOnceThenStops() async throws {
        let track = try makeTrack("a")
        // Em segundo plano não há relógio periódico mexendo na posição durante o teste.
        let lifecycle = PlaybackLifecycleCoordinator(isForeground: false, notificationCenter: NotificationCenter())
        let player = AudioPlayerManager(sessionCoordinator: coordinator, lifecycle: lifecycle)
        let avPlayer = AVQueuePlayer(items: [AVPlayerItem(url: dir.appendingPathComponent(track.name))])
        player.attachPlayerForTesting(avPlayer, track: track, duration: 5)
        player.setIsPlayingForTesting(true)
        player.setStreamTokenExpiryForTesting(Date().addingTimeInterval(1800))
        _ = await avPlayer.seek(to: CMTime(seconds: 2, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)

        var resumePoints: [Double] = []
        player.reloadStreamOverrideForTesting = { resumeAt, _, _ in
            resumePoints.append(resumeAt)
            return true
        }
        await player.triggerPlaybackFailureForTesting("Erro 1")
        await player.triggerPlaybackFailureForTesting("Erro 2")

        XCTAssertEqual(resumePoints.count, 1)
        XCTAssertEqual(resumePoints.first ?? -1, 2, accuracy: 0.2)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.errorMessage, "Erro 2")
    }

    func testPhoneCallPausesAndOnlyResumesWhenSystemAllows() async throws {
        let player = makePlayer()
        await player.playInOrder(list: [try makeTrack("a")])

        postInterruption(.began)
        XCTAssertFalse(player.isPlaying)
        postInterruption(.ended)
        XCTAssertFalse(player.isPlaying)

        player.togglePlayPause()
        postInterruption(.began)
        postInterruption(.ended, shouldResume: true)
        XCTAssertTrue(player.isPlaying)
        player.togglePlayPause()
    }

    /// O iOS às vezes reinicia o serviço de áudio: o player precisa ser refeito do zero.
    func testMediaServicesResetRebuildsPlayerOnNextPlay() async throws {
        let player = makePlayer()
        await player.playInOrder(list: [try makeTrack("a")])
        let oldPlayer = try XCTUnwrap(player.activePlayerObjectIDForTesting)
        let categoryChanges = session.categoryChanges

        notifications.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.hasActivePlayerForTesting)

        await player.handleExternalTogglePlayPause()
        XCTAssertTrue(player.isPlaying)
        XCTAssertNotEqual(player.activePlayerObjectIDForTesting, oldPlayer)
        XCTAssertGreaterThan(session.categoryChanges, categoryChanges, "a sessão precisa ser configurada de novo")
        player.togglePlayPause()
    }
}
