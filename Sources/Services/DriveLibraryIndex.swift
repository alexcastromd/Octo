import CryptoKit
import Foundation

/// O que a biblioteca sabe de um arquivo do Drive.
enum DriveTrackStatus: Equatable {
    case onPhone
    /// Baixada, mas o arquivo no Drive mudou depois.
    case outdated
    /// Há uma música com o mesmo nome de arquivo, sem certeza de que é a mesma.
    case maybe(DriveItem)
    case missing

    var isOnPhone: Bool { self == .onPhone || self == .outdated }
}

/// Totais de uma pasta do Drive.
struct DriveDownloadSummary {
    var total = 0
    var onPhone = 0
    var outdated = 0
    var maybe = 0
    var missing: [DriveItem] = []
    var missingBytes: Int64 = 0
    /// Atalhos do Drive vêm sem tamanho: o total é só um mínimo.
    var hasUnknownSize = false
}

/// Compara o Drive com a biblioteca. Antes só contava como baixada a música que o próprio app
/// tinha baixado daquele arquivo: a que entrou por Wi-Fi, AirDrop ou iCloud parecia faltar.
struct DriveLibraryIndex {
    private var byDriveID: [String: DriveItem] = [:]
    private var byName: [String: DriveItem] = [:]
    private let names: DriveNameKeys

    init(tracks: [DriveItem], names: DriveNameKeys = DriveNameKeys()) {
        self.names = names
        for track in tracks {
            for id in track.linkedDriveIDs ?? [] { byDriveID[id] = track }
            if let key = names.key(for: track), byName[key] == nil { byName[key] = track }
        }
        // Por último: o arquivo baixado do Drive vale mais que um vínculo.
        for track in tracks { byDriveID[track.id] = track }
    }

    func status(of item: DriveItem) -> DriveTrackStatus {
        if let track = byDriveID[item.id] {
            guard Self.contentDiffers(track, item) else { return .onPhone }
            // Vínculo com outro arquivo que mudou no Drive: já não é a mesma música com certeza.
            return track.id == item.id ? .outdated : .maybe(track)
        }
        if let key = names.key(for: item), let track = byName[key] { return .maybe(track) }
        return .missing
    }

    /// Música da biblioteca que corresponde a este arquivo do Drive (com certeza ou "talvez").
    func track(for item: DriveItem) -> DriveItem? {
        byDriveID[item.id] ?? names.key(for: item).flatMap { byName[$0] }
    }

    func summary(of items: [DriveItem]) -> DriveDownloadSummary {
        var result = DriveDownloadSummary()
        for item in items {
            result.total += 1
            switch status(of: item) {
            case .onPhone: result.onPhone += 1
            case .outdated:
                result.onPhone += 1
                result.outdated += 1
            case .maybe: result.maybe += 1
            case .missing:
                result.missing.append(item)
                result.missingBytes += item.size ?? 0
                if (item.size ?? 0) <= 0 { result.hasUnknownSize = true }
            }
        }
        return result
    }

    /// Pelo conteúdo (MD5) quando os dois lados têm; senão, pelo tamanho. Sem dados, não acusa.
    static func contentDiffers(_ track: DriveItem, _ item: DriveItem) -> Bool {
        if let a = track.contentMD5, let b = item.contentMD5 { return a != b }
        guard let a = track.size, let b = item.size, a > 0, b > 0 else { return false }
        return a != b
    }

    /// Faixas cujo MD5 precisa ser calculado para comparar com o que veio do Drive.
    /// - Parameter includingCopies: confere também contra arquivos que já têm dono na biblioteca
    ///   (uma segunda cópia da mesma música no iPhone também está guardada no Drive).
    static func needingMD5(tracks: [DriveItem], driveItems: [DriveItem], includingCopies: Bool = false) -> [DriveItem] {
        let known = Set(tracks.flatMap { [$0.id] + ($0.linkedDriveIDs ?? []) })
        let checkable = driveItems.filter { $0.contentMD5 != nil && ($0.size ?? 0) > 0 }
        let newSizes = Set(checkable.filter { includingCopies || !known.contains($0.id) }.compactMap(\.size))
        let sizeByID = Dictionary(checkable.map { ($0.id, $0.size) }, uniquingKeysWith: { a, _ in a })
        // Sem compressão, uma mixagem nova da mesma duração tem o mesmo tamanho da antiga.
        let uncompressed: Set<String> = ["wav", "aif", "aiff", "caf"]
        return tracks.filter { track in
            guard track.contentMD5 == nil, let size = track.size, size > 0 else { return false }
            // Já reconhecida pelo arquivo do Drive: não precisa ser lida de novo.
            let isMatched = ([track.id] + (track.linkedDriveIDs ?? [])).contains { sizeByID[$0] == size }
            if newSizes.contains(size), !(includingCopies && isMatched) { return true }
            return uncompressed.contains(track.fileExtension) && sizeByID[track.id] == size
        }
    }

    /// Faixas do iPhone sem cópia no Drive. `driveItems` é a lista do Drive inteiro.
    static func notInDrive(tracks: [DriveItem], driveItems: [DriveItem]) -> [DriveItem] {
        let byID = Dictionary(driveItems.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let contents = Set(driveItems.compactMap(\.contentMD5))
        return tracks.filter { track in
            if let md5 = track.contentMD5, contents.contains(md5) { return false }
            return !([track.id] + (track.linkedDriveIDs ?? [])).contains { id in
                byID[id].map { !contentDiffers(track, $0) } ?? false
            }
        }
    }

    /// Refaz os vínculos (id da faixa → arquivos do Drive com o mesmo conteúdo).
    /// Só devolve as faixas cujo vínculo mudou.
    static func links(tracks: [DriveItem], driveItems: [DriveItem]) -> [String: [String]] {
        let ownIDs = Set(tracks.map(\.id))
        let driveMD5 = Dictionary(
            driveItems.compactMap { item in item.contentMD5.map { (item.id, $0) } },
            uniquingKeysWith: { a, _ in a }
        )
        let idsByMD5 = Dictionary(grouping: driveMD5.keys.filter { !ownIDs.contains($0) }) { driveMD5[$0]! }
        var claimed = Set<String>()
        var changes: [String: [String]] = [:]
        for track in tracks {
            let old = track.linkedDriveIDs ?? []
            // Sai o vínculo com um arquivo que mudou no Drive.
            var new = old.filter { id in driveMD5[id].map { $0 == track.contentMD5 } ?? true }
            if let md5 = track.contentMD5 {
                new += (idsByMD5[md5] ?? []).sorted().filter { !new.contains($0) }
            }
            // Cópias repetidas na biblioteca: o arquivo do Drive fica com a primeira.
            new = new.filter { claimed.insert($0).inserted }
            if new != old { changes[track.id] = new }
        }
        return changes
    }

    /// MD5 do arquivo, lido aos poucos (faixas 7.1 passam de centenas de MB).
    static func md5(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        while true {
            let step: Bool? = autoreleasepool {
                do {
                    guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                    hasher.update(data: chunk)
                    return true
                } catch {
                    return nil
                }
            }
            guard let step else { return nil }
            if !step { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Nomes de arquivo já normalizados. Guardados porque a comparação é refeita a cada download.
final class DriveNameKeys {
    private var cache: [String: String] = [:]

    /// nil para nomes que não identificam a música ("01", "Track 03", "Faixa 2").
    func key(for item: DriveItem) -> String? {
        let key: String
        if let known = cache[item.name] {
            key = known
        } else {
            key = Self.isGeneric(DuplicateFinder.fileKey(item)) ? "" : DuplicateFinder.fileKey(item)
            cache[item.name] = key
        }
        return key.isEmpty ? nil : key
    }

    private static func isGeneric(_ key: String) -> Bool {
        let generic: Set<String> = ["track", "faixa", "audio", "audiotrack", "untitled", "musica"]
        return key.split(separator: " ").allSatisfy { word in
            word.allSatisfy(\.isNumber) || generic.contains(String(word))
        }
    }
}
