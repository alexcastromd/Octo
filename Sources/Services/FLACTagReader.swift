import Foundation

/// Lê as tags de um FLAC (Vorbis comments + capa) direto do arquivo.
///
/// O AVFoundation não expõe nenhuma tag de FLAC (testado: nem título nem artista),
/// então sem isto os FLAC apareciam com o nome do arquivo e "Artista Desconhecido".
struct FLACTags {
    var title: String?
    var artist: String?
    var album: String?
    var albumArtist: String?
    var trackNumber: Int?
    var discNumber: Int?
    var picture: Data?
}

enum FLACTagReader {
    /// Lê só os blocos de metadados do início do arquivo (para antes do áudio).
    static func read(url: URL) -> FLACTags? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic == Data("fLaC".utf8) else { return nil }

        var tags = FLACTags()
        var frontCover: Data?
        var anyPicture: Data?
        var isLast = false
        var blocks = 0
        while !isLast && blocks < 128 {
            blocks += 1
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { break }
            let h = [UInt8](header)
            isLast = (h[0] & 0x80) != 0
            let type = h[0] & 0x7F
            let length = Int(h[1]) << 16 | Int(h[2]) << 8 | Int(h[3])
            switch type {
            case 4: // VORBIS_COMMENT
                guard let body = try? handle.read(upToCount: length), body.count == length else { return tags }
                parseVorbisComments([UInt8](body), into: &tags)
            case 6 where frontCover == nil && length <= 16 * 1024 * 1024: // PICTURE
                guard let body = try? handle.read(upToCount: length), body.count == length else { return tags }
                if let (pictureType, data) = parsePicture([UInt8](body)) {
                    if pictureType == 3 { frontCover = data } else { anyPicture = anyPicture ?? data }
                }
            default:
                guard let offset = try? handle.offset() else { return tags }
                try? handle.seek(toOffset: offset + UInt64(length))
            }
        }
        tags.picture = frontCover ?? anyPicture
        return tags
    }

    /// Lê só a tag WAVEFORMATEXTENSIBLE_CHANNEL_MASK (ex.: "0x063F"), que o ffmpeg grava
    /// quando o layout não é o padrão do FLAC para aquele número de canais (ex.: 7.1.4).
    /// Pula a capa, para ser rápido.
    static func readChannelMask(url: URL) -> UInt32? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic == Data("fLaC".utf8) else { return nil }
        var isLast = false
        var blocks = 0
        while !isLast && blocks < 128 {
            blocks += 1
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { return nil }
            let h = [UInt8](header)
            isLast = (h[0] & 0x80) != 0
            let type = h[0] & 0x7F
            let length = Int(h[1]) << 16 | Int(h[2]) << 8 | Int(h[3])
            if type == 4 {
                guard let body = try? handle.read(upToCount: length), body.count == length else { return nil }
                return channelMask(inVorbisComments: [UInt8](body))
            }
            guard let offset = try? handle.offset() else { return nil }
            try? handle.seek(toOffset: offset + UInt64(length))
        }
        return nil
    }

    /// Todas as tags (Vorbis comments) de um FLAC, na ordem do arquivo. Pula a capa.
    static func allComments(url: URL) -> [(key: String, value: String)] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic == Data("fLaC".utf8) else { return [] }
        var isLast = false
        var blocks = 0
        while !isLast && blocks < 128 {
            blocks += 1
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { return [] }
            let h = [UInt8](header)
            isLast = (h[0] & 0x80) != 0
            let type = h[0] & 0x7F
            let length = Int(h[1]) << 16 | Int(h[2]) << 8 | Int(h[3])
            if type == 4 {
                guard let body = try? handle.read(upToCount: length), body.count == length else { return [] }
                return comments(in: [UInt8](body))
            }
            guard let offset = try? handle.offset() else { return [] }
            try? handle.seek(toOffset: offset + UInt64(length))
        }
        return []
    }

    private static func comments(in b: [UInt8]) -> [(key: String, value: String)] {
        guard let vendorLen = le32(b, 0) else { return [] }
        var result: [(key: String, value: String)] = []
        if vendorLen > 0, 4 + vendorLen <= b.count {
            result.append((key: "VENDOR", value: String(decoding: b[4..<(4 + vendorLen)], as: UTF8.self)))
        }
        var i = 4 + vendorLen
        guard let count = le32(b, i) else { return result }
        i += 4
        for _ in 0..<min(count, 10_000) {
            guard let len = le32(b, i), len >= 0, i + 4 + len <= b.count else { break }
            let entry = String(decoding: b[(i + 4)..<(i + 4 + len)], as: UTF8.self)
            i += 4 + len
            guard let eq = entry.firstIndex(of: "=") else { continue }
            result.append((key: String(entry[..<eq]).uppercased(), value: String(entry[entry.index(after: eq)...])))
        }
        return result
    }

    static func channelMask(inVorbisComments b: [UInt8]) -> UInt32? {
        guard let vendorLen = le32(b, 0) else { return nil }
        var i = 4 + vendorLen
        guard let count = le32(b, i) else { return nil }
        i += 4
        for _ in 0..<min(count, 10_000) {
            guard let len = le32(b, i), len >= 0, i + 4 + len <= b.count else { return nil }
            let entry = String(decoding: b[(i + 4)..<(i + 4 + len)], as: UTF8.self)
            i += 4 + len
            guard let eq = entry.firstIndex(of: "="),
                  entry[..<eq].uppercased() == "WAVEFORMATEXTENSIBLE_CHANNEL_MASK" else { continue }
            var value = String(entry[entry.index(after: eq)...]).trimmingCharacters(in: .whitespaces).lowercased()
            if value.hasPrefix("0x") {
                value.removeFirst(2)
                return UInt32(value, radix: 16)
            }
            return UInt32(value)
        }
        return nil
    }

    private static func le32(_ b: [UInt8], _ i: Int) -> Int? {
        guard i + 4 <= b.count else { return nil }
        return Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24
    }

    private static func be32(_ b: [UInt8], _ i: Int) -> Int? {
        guard i + 4 <= b.count else { return nil }
        return Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
    }

    /// Número de "3/12" ou "03".
    static func leadingNumber(_ s: String) -> Int? {
        let first = s.split(separator: "/").first.map(String.init) ?? s
        return Int(first.trimmingCharacters(in: .whitespaces))
    }

    static func parseVorbisComments(_ b: [UInt8], into tags: inout FLACTags) {
        guard let vendorLen = le32(b, 0) else { return }
        var i = 4 + vendorLen
        guard let count = le32(b, i) else { return }
        i += 4
        for _ in 0..<min(count, 10_000) {
            guard let len = le32(b, i), len >= 0, i + 4 + len <= b.count else { return }
            let entry = String(decoding: b[(i + 4)..<(i + 4 + len)], as: UTF8.self)
            i += 4 + len
            guard let eq = entry.firstIndex(of: "=") else { continue }
            let key = entry[..<eq].uppercased()
            let value = String(entry[entry.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch key {
            case "TITLE": if tags.title == nil { tags.title = value }
            case "ARTIST": if tags.artist == nil { tags.artist = value }
            case "ALBUM": if tags.album == nil { tags.album = value }
            case "ALBUMARTIST", "ALBUM ARTIST", "ALBUM_ARTIST":
                if tags.albumArtist == nil { tags.albumArtist = value }
            case "TRACKNUMBER": if tags.trackNumber == nil { tags.trackNumber = leadingNumber(value) }
            case "DISCNUMBER": if tags.discNumber == nil { tags.discNumber = leadingNumber(value) }
            default: break
            }
        }
    }

    /// Bloco PICTURE: tipo, MIME, descrição, dimensões e os bytes da imagem (big-endian).
    private static func parsePicture(_ b: [UInt8]) -> (Int, Data)? {
        guard let type = be32(b, 0), let mimeLen = be32(b, 4) else { return nil }
        var i = 8 + mimeLen
        guard let descLen = be32(b, i) else { return nil }
        i += 4 + descLen + 16 // largura, altura, profundidade, cores
        guard let dataLen = be32(b, i), dataLen > 0, i + 4 + dataLen <= b.count else { return nil }
        return (type, Data(b[(i + 4)..<(i + 4 + dataLen)]))
    }
}
