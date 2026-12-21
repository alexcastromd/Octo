import Foundation
import UIKit

/// Busca de capas na internet, sem conta nem chave: catálogo do iTunes (Apple) e do Deezer.
/// Só roda quando a pessoa pede (botão "Internet" na edição), com o texto que ela vê e pode mudar.
enum ArtworkSearch {
    struct Result: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let artist: String
        let source: String
        /// Miniatura para a grade (~300 px).
        let thumbURL: URL
        /// Capa grande para gravar (1200 px no iTunes, 1000 px no Deezer).
        let fullURL: URL
    }

    enum SearchError: LocalizedError, Equatable {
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

    private enum ProviderOutcome: Sendable {
        case success([Result])
        case failure(Error)
    }

    /// Busca nos dois catálogos ao mesmo tempo; iTunes primeiro (capas maiores), sem repetidas.
    /// Inspeciona os erros retornados pelos provedores em vez de disparar um `HEAD` extra.
    static func search(_ query: String, session: URLSession = .shared) async throws -> [Result] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        async let appleOutcome = runProvider { try await itunes(term, session: session) }
        async let deezerOutcome = runProvider { try await deezer(term, session: session) }
        let (apple, deezer) = await (appleOutcome, deezerOutcome)

        switch (apple, deezer) {
        case (.failure(let appleError), .failure(let deezerError)):
            if isConnectivityError(appleError) && isConnectivityError(deezerError) {
                throw SearchError.offline
            }
            return []
        default:
            var merged: [Result] = []
            if case .success(let items) = apple { merged.append(contentsOf: items) }
            if case .success(let items) = deezer { merged.append(contentsOf: items) }
            var seen = Set<String>()
            return merged.filter { seen.insert($0.fullURL.absoluteString).inserted }
        }
    }

    private static func runProvider(_ work: () async throws -> [Result]) async -> ProviderOutcome {
        do {
            return .success(try await work())
        } catch {
            return .failure(error)
        }
    }

    static func isConnectivityError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet,
             .networkConnectionLost,
             .timedOut,
             .cannotFindHost,
             .cannotConnectToHost,
             .dnsLookupFailed,
             .dataNotAllowed:
            return true
        default:
            return false
        }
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

    private static func itunes(_ term: String, session: URLSession) async throws -> [Result] {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "limit", value: "15"),
            URLQueryItem(name: "country", value: "BR")
        ]
        guard let url = components.url else { return [] }
        let (data, _) = try await session.data(from: url)
        let response = try JSONDecoder().decode(ITunesResponse.self, from: data)
        return response.results.compactMap { item in
            guard let art = item.artworkUrl100,
                  let thumb = URL(string: art.replacingOccurrences(of: "100x100bb", with: "300x300bb")),
                  let full = URL(string: art.replacingOccurrences(of: "100x100bb", with: "1200x1200bb")) else { return nil }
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

    private static func deezer(_ term: String, session: URLSession) async throws -> [Result] {
        var components = URLComponents(string: "https://api.deezer.com/search/album")!
        components.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "limit", value: "15")
        ]
        guard let url = components.url else { return [] }
        let (data, _) = try await session.data(from: url)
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
}
