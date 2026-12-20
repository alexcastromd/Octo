import MediaPlayer
import UIKit
import XCTest
@testable import Drive71Player

@MainActor
private final class SpyNowPlayingOwner: RemoteCommandTarget {
    func remotePlay() {}
    func remotePause() {}
    func remoteToggle() {}
    func remoteNext() {}
    func remotePrevious() {}
    func remoteSeek(to seconds: Double) {}
}

@MainActor
final class NowPlayingCenterHelperTests: XCTestCase {
    override func tearDown() {
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        super.tearDown()
    }

    private func makeImage(size: CGSize = CGSize(width: 64, height: 64)) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    func testMakeInfoIncludesAllFieldsWhenDurationAndArtworkProvided() {
        let image = makeImage(size: CGSize(width: 80, height: 80))

        let info = NowPlayingCenterHelper.makeInfo(
            title: "Faixa Teste",
            artist: "Artista Teste",
            album: "Álbum Teste",
            elapsed: 42.5,
            duration: 210.0,
            isPlaying: true,
            artwork: image
        )

        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Faixa Teste")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "Artista Teste")
        XCTAssertEqual(info[MPMediaItemPropertyAlbumTitle] as? String, "Álbum Teste")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 42.5)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1.0)
        XCTAssertEqual(info[MPMediaItemPropertyPlaybackDuration] as? Double, 210.0)
        let artwork = info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork
        XCTAssertNotNil(artwork)
        XCTAssertEqual(artwork?.bounds.size, image.size)
    }

    func testMakeInfoOmitsDurationWhenNilAndSetsPausedRate() {
        let info = NowPlayingCenterHelper.makeInfo(
            title: "Sem Duração",
            artist: "Artista",
            album: "Álbum",
            elapsed: 10.0,
            duration: nil,
            isPlaying: false,
            artwork: nil
        )

        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Sem Duração")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0.0)
        XCTAssertNil(info[MPMediaItemPropertyPlaybackDuration])
        XCTAssertNil(info[MPMediaItemPropertyArtwork])
    }

    func testMakeInfoIncludesZeroDurationWhenExplicitlyProvided() {
        let info = NowPlayingCenterHelper.makeInfo(
            title: "Stems",
            artist: "Artista",
            album: "Stems",
            elapsed: 0,
            duration: 0,
            isPlaying: false,
            artwork: nil
        )

        XCTAssertEqual(info[MPMediaItemPropertyPlaybackDuration] as? Double, 0)
    }

    func testPublishUpdatesNowPlayingCenterInfoAndPlaybackState() {
        let center = MPNowPlayingInfoCenter.default()

        NowPlayingCenterHelper.publish(
            title: "Música 1",
            artist: "Banda",
            album: "Disco",
            elapsed: 12.0,
            duration: 180.0,
            isPlaying: true,
            artwork: nil,
            center: center
        )

        XCTAssertEqual(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Música 1")
        XCTAssertEqual(center.nowPlayingInfo?[MPMediaItemPropertyPlaybackDuration] as? Double, 180.0)
        XCTAssertEqual(center.playbackState, .playing)

        NowPlayingCenterHelper.publish(
            title: "Música 1",
            artist: "Banda",
            album: "Disco",
            elapsed: 15.0,
            duration: nil,
            isPlaying: false,
            artwork: nil,
            center: center
        )

        XCTAssertNil(center.nowPlayingInfo?[MPMediaItemPropertyPlaybackDuration])
        XCTAssertEqual(center.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0.0)
        XCTAssertEqual(center.playbackState, .paused)
    }

    func testClearIfOwnedClearsCenterAndReleasesRemoteOverrideOnlyForOwner() {
        let mainPlayer = AudioPlayerManager()
        let owner = SpyNowPlayingOwner()
        let other = SpyNowPlayingOwner()
        let center = MPNowPlayingInfoCenter.default()

        mainPlayer.remoteOverride = owner
        NowPlayingCenterHelper.publish(
            title: "Ativa",
            artist: "Artista",
            album: "Stems",
            elapsed: 5,
            duration: 120,
            isPlaying: true,
            artwork: nil,
            center: center
        )

        // Outro alvo não deve limpar o centro nem roubar/soltar remoteOverride.
        NowPlayingCenterHelper.clearIfOwned(by: other, mainPlayer: mainPlayer, center: center)
        XCTAssertTrue(mainPlayer.remoteOverride === owner)
        XCTAssertNotNil(center.nowPlayingInfo)
        XCTAssertEqual(center.playbackState, .playing)

        // O dono atual limpa o centro e devolve remoteOverride.
        NowPlayingCenterHelper.clearIfOwned(by: owner, mainPlayer: mainPlayer, center: center)
        XCTAssertNil(mainPlayer.remoteOverride)
        XCTAssertNil(center.nowPlayingInfo)
        XCTAssertEqual(center.playbackState, .stopped)
    }

    func testMakeArtworkWorksOffMainActor() async {
        let image = makeImage(size: CGSize(width: 48, height: 48))

        let (boundsSize, hasRenderedImage) = await Task.detached {
            let artwork = NowPlayingCenterHelper.makeArtwork(image)
            let rendered = artwork.image(at: image.size)
            return (artwork.bounds.size, rendered != nil)
        }.value

        XCTAssertEqual(boundsSize, image.size)
        XCTAssertTrue(hasRenderedImage)
    }
}
