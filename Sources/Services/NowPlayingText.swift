import Foundation

/// Textos da tela do sistema (carro, tela bloqueada, Apple Watch). Ela só aceita título, artista e
/// álbum, então o formato e a playlist vão dentro deles.
enum NowPlayingText {
    /// "Jão · Atmos". Estéreo não tem selo e fica só o artista.
    static func artist(_ artist: String?, format: String?) -> String {
        let name = artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return [name, format ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func artist(of track: DriveItem) -> String {
        // Sem artista e com formato: "Atmos" diz mais que "Artista Desconhecido".
        let hasArtist = track.metaArtist?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        return artist(hasArtist || track.channelBadge == nil ? track.displayArtist : nil, format: track.channelBadge)
    }

    /// "Playlist: Treino" no lugar do álbum, enquanto a música for dela.
    static func album(of track: DriveItem, playlist: PlayingPlaylist?) -> String {
        guard let playlist, playlist.trackIDs.contains(track.id) else { return track.displayAlbum }
        return "Playlist: \(playlist.name)"
    }
}

/// Playlist que está tocando no player principal. Guarda as músicas porque a fila pode receber
/// outras ("Tocar a seguir"), que não são dela.
struct PlayingPlaylist: Codable, Equatable {
    let name: String
    let trackIDs: Set<String>

    private static let key = "player.playingPlaylist"

    /// Salva junto com a fila: ao reabrir o app, o nome continua na tela.
    static func save(_ playlist: PlayingPlaylist?, in defaults: UserDefaults = .standard) {
        defaults.set(playlist.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }

    static func load(from defaults: UserDefaults = .standard) -> PlayingPlaylist? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PlayingPlaylist.self, from: $0) }
    }
}
