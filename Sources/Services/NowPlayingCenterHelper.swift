import MediaPlayer
import UIKit

/// Utilitário compartilhado para publicar e limpar metadados da tela bloqueada (`MPNowPlayingInfoCenter`).
@MainActor
enum NowPlayingCenterHelper {
    /// O MediaPlayer chama o bloco da capa fora da main thread; criá-lo num contexto
    /// `nonisolated` evita que ele herde o isolamento do `@MainActor`.
    nonisolated static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// Monta o dicionário de metadados para o `MPNowPlayingInfoCenter`.
    /// Quando `duration` é `nil`, `MPMediaItemPropertyPlaybackDuration` é omitido.
    static func makeInfo(
        title: String,
        artist: String,
        album: String,
        elapsed: Double,
        duration: Double?,
        isPlaying: Bool,
        artwork: UIImage?,
        queueIndex: Int? = nil,
        queueCount: Int? = nil
    ) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyAlbumTitle: album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            // Sem isto o sistema não sabe se é música ou vídeo, nem a velocidade "normal".
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]
        // "Faixa 3 de 12" no CarPlay e em alguns acessórios.
        if let queueIndex, let queueCount, queueCount > 0 {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = queueIndex
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queueCount
        }
        if let duration {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = makeArtwork(artwork)
        }
        return info
    }

    /// Publica os metadados e o estado de reprodução no `MPNowPlayingInfoCenter`.
    static func publish(
        title: String,
        artist: String,
        album: String,
        elapsed: Double,
        duration: Double?,
        isPlaying: Bool,
        artwork: UIImage?,
        queueIndex: Int? = nil,
        queueCount: Int? = nil,
        center: MPNowPlayingInfoCenter = .default()
    ) {
        center.nowPlayingInfo = makeInfo(
            title: title,
            artist: artist,
            album: album,
            elapsed: elapsed,
            duration: duration,
            isPlaying: isPlaying,
            artwork: artwork,
            queueIndex: queueIndex,
            queueCount: queueCount
        )
        center.playbackState = isPlaying ? .playing : .paused
        WidgetBridge.shared.update(title: title, artist: artist, artwork: artwork)
    }

    /// Limpa o `MPNowPlayingInfoCenter` e devolve `remoteOverride` quando `owner` ainda comanda a tela bloqueada.
    static func clearIfOwned(
        by owner: any PlaybackEngine,
        mainPlayer: AudioPlayerManager?,
        center: MPNowPlayingInfoCenter = .default()
    ) {
        guard mainPlayer?.remoteOverride === owner else { return }
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        mainPlayer?.remoteOverride = nil
    }
}
