import Foundation
import UIKit

/// Busca de capas na internet, sem conta nem chave: catálogo do iTunes (Apple) e do Deezer.
/// Só roda quando a pessoa pede (botão "Internet" na edição), com o texto que ela vê e pode mudar.
enum ArtworkSearch {
    struct Result: Identifiable, Hashable {
        let id: String
        let title: String
        let artist: String
        let source: String
        /// Miniatura para a grade (~300 px).
        let thumbURL: URL
        /// Capa grande para gravar (até 1400 px no iTunes, 1000 px no Deezer).
        let fullURL: URL
    }

    enum SearchError: LocalizedError {
        case offline
        var errorDescription: String? { "Sem conexão com a internet." }
    }

    /// Texto inicial da busca: artista e álbum. Os textos de exemplo da tela ("Artista
    /// Desconhecido", "Sem Álbum", "Vários artistas") e o nome da música atrapalhavam a busca
    /// por álbum, que voltava vazia. Sem álbum, usa o nome da música (capa do single).
    static func query(artist: String, album: String, title: String = "") -> String {
        let placeholders: Set<String> = ["Artista Desconhecido", "Vários artistas", DriveItem.noAlbumTitle]
        func clean(_ text: String) -> String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return placeholders.contains(trimmed) ? "" : trimmed
        }
        let cleanAlbum = clean(album)
        let main = cleanAlbum.isEmpty ? clean(title) : cleanAlbum
        return [clean(artist), main].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Busca nos dois catálogos ao mesmo tempo; iTunes primeiro (capas maiores), sem repetidas.
    static func search(_ query: String) async throws -> [Result] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        async let apple = (try? await itunes(term)) ?? []
        async let deezer = (try? await deezer(term)) ?? []
        let merged = await apple + deezer
        if merged.isEmpty, !(await isOnline()) { throw SearchError.offline }
        var seen = Set<String>()
        return merged.filter { seen.insert($0.fullURL.absoluteString).inserted }
    }

    /// Baixa a capa escolhida em tamanho grande.
    static func download(_ result: Result) async throws -> UIImage {
        let (data, _) = try await URLSession.shared.data(from: result.fullURL)
        if let image = UIImage(data: data) { return image }
        // Algumas capas não existem no tamanho grande: tenta a miniatura.
        let (thumb, _) = try await URLSession.shared.data(from: result.thumbURL)
        guard let image = UIImage(data: thumb) else { throw URLError(.cannotDecodeContentData) }
        return image
    }

    // MARK: - iTunes

    private struct ITunesResponse: Decodable {
        struct Item: Decodable {
            let collectionId: Int?
            let collectionName: String?
            let artistName: String?
            let artworkUrl100: String?
        }
        let results: [Item]
    }

    private static func itunes(_ term: String) async throws -> [Result] {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "limit", value: "15"),
            URLQueryItem(name: "country", value: "BR")
        ]
        guard let url = components.url else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let response = try JSONDecoder().decode(ITunesResponse.self, from: data)
        return response.results.compactMap { item in
            guard let art = item.artworkUrl100,
                  let thumb = URL(string: art.replacingOccurrences(of: "100x100bb", with: "300x300bb")),
                  let full = URL(string: art.replacingOccurrences(of: "100x100bb", with: "1400x1400bb")) else { return nil }
            return Result(
                id: "itunes-\(item.collectionId ?? art.hashValue)",
                title: item.collectionName ?? "",
                artist: item.artistName ?? "",
                source: "Apple",
                thumbURL: thumb,
                fullURL: full
            )
        }
    }

    // MARK: - Deezer

    private struct DeezerResponse: Decodable {
        struct Item: Decodable {
            struct Artist: Decodable { let name: String? }
            let id: Int
            let title: String?
            let artist: Artist?
            let cover_medium: String?
            let cover_xl: String?
        }
        let data: [Item]
    }

    private static func deezer(_ term: String) async throws -> [Result] {
        var components = URLComponents(string: "https://api.deezer.com/search/album")!
        components.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "limit", value: "15")
        ]
        guard let url = components.url else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let response = try JSONDecoder().decode(DeezerResponse.self, from: data)
        return response.data.compactMap { item in
            guard let thumbString = item.cover_medium, let thumb = URL(string: thumbString),
                  let fullString = item.cover_xl, let full = URL(string: fullString) else { return nil }
            return Result(
                id: "deezer-\(item.id)",
                title: item.title ?? "",
                artist: item.artist?.name ?? "",
                source: "Deezer",
                thumbURL: thumb,
                fullURL: full
            )
        }
    }

    private static func isOnline() async -> Bool {
        guard let url = URL(string: "https://itunes.apple.com") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 5
        return (try? await URLSession.shared.data(for: request)) != nil
    }
}
