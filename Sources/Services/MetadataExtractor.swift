import AVFoundation
import CoreMedia
import Foundation
import UIKit

struct ExtractedTrackMetadata: Sendable {
    var title: String?
    var artist: String?
    var album: String?
    /// Artista do álbum (M4A aART, MP3 TPE2, FLAC ALBUMARTIST): base do agrupamento,
    /// para faixas "feat." / "A & B" não virarem álbuns separados.
    var albumArtist: String?
    var trackNumber: Int?
    var discNumber: Int?
    var durationSeconds: Double?
    var artworkData: Data?
    var channelCount: Int?
    /// E-AC-3 + JOC (Dolby Atmos). nil = não é E-AC-3 ou não deu para ler.
    var isAtmos: Bool?
}

enum MetadataExtractor {
    static func extract(from url: URL) async -> ExtractedTrackMetadata {
        let asset = AVURLAsset(url: url)
        var result = ExtractedTrackMetadata()

        // Carrega canais/Atmos e duração em paralelo com a leitura das tags.
        async let formatTask = formatSummary(of: asset)
        async let durationTask = try? asset.load(.duration)

        // FLAC: o AVFoundation não lê as tags; lê os Vorbis comments direto do arquivo
        // antes de carregar commonMetadata/availableMetadataFormats à toa.
        let isFLAC = url.pathExtension.lowercased() == "flac"
        if isFLAC, let flac = await Task.detached(priority: .userInitiated, operation: {
            FLACTagReader.read(url: url)
        }).value {
            result.title = flac.title
            result.artist = flac.artist
            result.album = flac.album
            result.albumArtist = flac.albumArtist
            result.trackNumber = flac.trackNumber
            result.discNumber = flac.discNumber
            result.artworkData = flac.picture
        } else {
            async let commonTask = try? asset.load(.commonMetadata)
            async let formatsTask = try? asset.load(.availableMetadataFormats)

            if let common = await commonTask {
                for item in common {
                    if result.title != nil,
                       result.artist != nil,
                       result.album != nil,
                       result.artworkData != nil {
                        break
                    }
                    guard let key = item.commonKey else { continue }
                    switch key {
                    case .commonKeyTitle:
                        if result.title == nil, let val = try? await item.load(.stringValue), !val.isEmpty {
                            result.title = val
                        }
                    case .commonKeyArtist, .commonKeyCreator, .commonKeyAuthor:
                        if result.artist == nil, let val = try? await item.load(.stringValue), !val.isEmpty {
                            result.artist = val
                        }
                    case .commonKeyAlbumName:
                        if result.album == nil, let val = try? await item.load(.stringValue), !val.isEmpty {
                            result.album = val
                        }
                    case .commonKeyArtwork:
                        if result.artworkData == nil, let data = try? await item.load(.dataValue), !data.isEmpty {
                            result.artworkData = data
                        }
                    default:
                        break
                    }
                }
            }

            // Try reading track number from extended metadata (iTunes/ID3/Vorbis)
            if let formats = await formatsTask {
                for format in formats {
                    if result.albumArtist != nil,
                       result.discNumber != nil,
                       result.trackNumber != nil,
                       result.artworkData != nil {
                        break
                    }
                    guard let items = try? await asset.loadMetadata(for: format) else { continue }
                    for item in items {
                        if result.albumArtist != nil,
                           result.discNumber != nil,
                           result.trackNumber != nil,
                           result.artworkData != nil {
                            break
                        }
                        if let id = item.identifier {
                            let rawId = id.rawValue.lowercased()
                            if result.albumArtist == nil,
                               rawId.hasSuffix("/aart") || rawId.contains("tpe2") || rawId.contains("albumartist") || rawId.contains("album artist"),
                               let val = try? await item.load(.stringValue) {
                                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !trimmed.isEmpty { result.albumArtist = trimmed }
                            }
                            if result.discNumber == nil,
                               rawId.hasSuffix("/disk") || rawId.contains("tpos") || rawId.contains("discnumber") {
                                if let num = try? await item.load(.numberValue), num.intValue > 0 {
                                    result.discNumber = num.intValue
                                } else if let str = try? await item.load(.stringValue) {
                                    result.discNumber = FLACTagReader.leadingNumber(str)
                                } else if let data = try? await item.load(.dataValue) {
                                    result.discNumber = Self.mp4IndexValue(data)
                                }
                            }
                            if result.trackNumber == nil,
                               rawId.contains("trkn") || rawId.contains("trck") || rawId.contains("tracknumber") {
                                if let num = try? await item.load(.numberValue), num.intValue > 0 {
                                    result.trackNumber = num.intValue
                                } else if let str = try? await item.load(.stringValue) {
                                    let firstPart = str.split(separator: "/").first.map(String.init) ?? str
                                    result.trackNumber = Int(firstPart.trimmingCharacters(in: .whitespaces))
                                } else if let data = try? await item.load(.dataValue) {
                                    // M4A (trkn): o AVFoundation só entrega os bytes, sem número nem
                                    // texto. Antes ficava sem número e caía no nome do arquivo:
                                    // "1-05 Faixa.m4a" virava faixa 1 (o disco) em todo o disco 1.
                                    result.trackNumber = Self.mp4IndexValue(data)
                                }
                            }
                        }
                        if result.artworkData == nil, item.commonKey == .commonKeyArtwork,
                           let data = try? await item.load(.dataValue), !data.isEmpty {
                            result.artworkData = data
                        }
                    }
                }
            }
        }

        let format = await formatTask
        result.channelCount = format.channels
        result.isAtmos = format.isAtmos

        if let duration = await durationTask {
            let secs = CMTimeGetSeconds(duration)
            if secs.isFinite && secs > 0 {
                result.durationSeconds = secs
            }
        }

        // Sem tag: número pelo nome do arquivo ("01 Abertura.flac" ou "1-05 Faixa.m4a" = disco 1, faixa 5).
        if result.trackNumber == nil {
            let parsed = Self.numbersFromFilename(url.deletingPathExtension().lastPathComponent)
            result.trackNumber = parsed.track
            if result.discNumber == nil { result.discNumber = parsed.disc }
        }

        return result
    }

    /// trkn/disk do MP4: 8 bytes, [0, 0, número (2 bytes), total (2 bytes), 0, 0].
    static func mp4IndexValue(_ data: Data) -> Int? {
        let b = [UInt8](data)
        guard b.count >= 4 else { return nil }
        let value = Int(b[2]) << 8 | Int(b[3])
        return value > 0 ? value : nil
    }

    /// "05 Nome" → (nil, 5); "1-05 Nome" / "2.03 Nome" → (1, 5) / (2, 3).
    static func numbersFromFilename(_ base: String) -> (disc: Int?, track: Int?) {
        let digits = base.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, digits.count <= 3, let first = Int(digits), first > 0 else { return (nil, nil) }
        let rest = base.dropFirst(digits.count)
        // Número só se vier separado do resto ("05 Nome", "05. Nome", "05-Nome", "05_Nome"):
        // "3am" ou "100%" não são número de faixa.
        if let next = rest.first, ![" ", ".", "-", "_"].contains(next) { return (nil, nil) }
        if let sep = rest.first, sep == "-" || sep == ".", digits.count == 1 {
            let second = rest.dropFirst().prefix(while: { $0.isNumber })
            if (1...3).contains(second.count), let track = Int(second) {
                return (first, track)
            }
        }
        return (nil, first)
    }

    /// Lê só o número de canais do cabeçalho (rápido; usado também para atualizar a biblioteca antiga).
    static func formatSummary(
        for url: URL,
        dec3Reader: (URL) async -> [UInt8]? = { await MP4Dec3Reader.readLocal(url: $0) }
    ) async -> (channels: Int?, isAtmos: Bool?) {
        await formatSummary(of: AVURLAsset(url: url), dec3Reader: dec3Reader)
    }

    private static func formatSummary(
        of asset: AVURLAsset,
        dec3Reader: (URL) async -> [UInt8]? = { await MP4Dec3Reader.readLocal(url: $0) }
    ) async -> (channels: Int?, isAtmos: Bool?) {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let desc = try? await track.load(.formatDescriptions).first,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else {
            return (nil, nil)
        }
        let n = Int(asbd.mChannelsPerFrame)
        var atmos: Bool?
        if AudioFormatInspector.isEAC3(asbd.mFormatID) {
            atmos = AudioFormatInspector.detectJOC(in: desc)?.isJOC
            // M4A/MP4 E-AC-3: confirma pela caixa dec3 do próprio arquivo (o iOS pode não expô-la).
            // AAC/ALAC não têm dec3: pular evita abrir o arquivo e percorrer caixas MP4 à toa.
            if atmos != true, ["m4a", "mp4"].contains(asset.url.pathExtension.lowercased()), asset.url.isFileURL,
               let payload = await dec3Reader(asset.url),
               let joc = AudioFormatInspector.parseDec3(payload) {
                atmos = joc.isJOC
            }
        } else {
            atmos = false
        }
        return (n > 0 ? n : nil, atmos)
    }

    static func compressArtwork(_ data: Data) -> Data {
        guard let image = UIImage(data: data) else { return data }
        let maxSide: CGFloat = 600
        let size = image.size
        let scale = min(maxSide / max(size.width, 1), maxSide / max(size.height, 1), 1.0)
        if scale < 1.0 {
            let newSize = CGSize(width: size.width * scale, height: size.height * scale)
            // Sem scale = 1 o renderer usa a escala da tela e a "capa de 600" sai com 1800 px.
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
            let resized = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: newSize))
            }
            return resized.jpegData(compressionQuality: 0.85) ?? data
        }
        return image.jpegData(compressionQuality: 0.88) ?? data
    }
}
