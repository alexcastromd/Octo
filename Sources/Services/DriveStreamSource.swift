import AVFoundation
import Foundation

/// Como uma faixa do Google Drive vira algo que o AVFoundation toca: streaming com o token
/// no cabeçalho ou, para AC-3/E-AC-3 (que o AVPlayer não toca por streaming), uma cópia
/// temporária em Caches. Saiu do `AudioPlayerManager` para ficar separado da reprodução e
/// testável sozinho (`TrackCancellationTests`).
///
/// Sem `@MainActor`: tudo aqui pode rodar fora da main thread (I/O de `FileManager` e rede).
enum DriveStreamSource {
    /// Asset de streaming do Drive com o token no cabeçalho.
    static func streamingAsset(url: URL, token: String, track: DriveItem) -> AVURLAsset {
        var options: [String: Any] = [
            "AVURLAssetHTTPHeaderFieldsKey": ["Authorization": "Bearer \(token)"]
        ]
        if let mime = track.streamingMIMEType {
            options[AVURLAssetOverrideMIMETypeKey] = mime
        }
        return AVURLAsset(url: url, options: options)
    }

    /// Cópia temporária de um AC-3/E-AC-3 do Drive (Caches/DolbyStream). Mantém só os
    /// últimos arquivos tocados, para não encher o armazenamento.
    static func cachedDolbyFile(
        for track: DriveItem,
        from url: URL,
        token: String,
        session: URLSession = .shared,
        cacheDirectory: URL? = nil
    ) async throws -> URL {
        try Task.checkCancellation()
        let fm = FileManager.default
        let dir = cacheDirectory ?? fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DolbyStream", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeID = track.id.replacingOccurrences(of: "/", with: "_")
        let dest = dir.appendingPathComponent("\(safeID).\(track.fileExtension)")
        if fm.fileExists(atPath: dest.path) {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
            return dest
        }

        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (temp, response) = try await session.download(for: request)
        if Task.isCancelled {
            try? fm.removeItem(at: temp)
            throw CancellationError()
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            try? fm.removeItem(at: temp)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "DolbyStream", code: code, userInfo: [
                NSLocalizedDescriptionKey: "Erro HTTP \(code) ao carregar \(track.name)"
            ])
        }
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: temp, to: dest)

        // Limpa: fica com os 5 mais recentes.
        if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let sorted = files.sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }
            for old in sorted.dropFirst(5) { try? fm.removeItem(at: old) }
        }
        return dest
    }

    static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }
}
