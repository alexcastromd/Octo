import Foundation
import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "Automático (Sistema)"
        case .light: return "Claro"
        case .dark: return "Escuro"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct DriveItem: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let mimeType: String
    var size: Int64?
    let folderName: String?

    // Real embedded metadata (populated for local / downloaded files)
    var metaTitle: String? = nil
    var metaArtist: String? = nil
    var metaAlbum: String? = nil
    /// Artista do álbum lido das tags (aART / TPE2 / ALBUMARTIST).
    var metaAlbumArtist: String? = nil
    var trackNumber: Int? = nil
    var discNumber: Int? = nil
    /// Versão do extrator que leu as tags; faixas antigas são relidas uma vez
    /// quando o extrator passa a ler mais campos.
    var metadataVersion: Int? = nil
    var durationSeconds: Double? = nil
    var artworkFilename: String? = nil
    var localRelativePath: String? = nil
    var isLocalImport: Bool = false
    /// Canais do arquivo (lido do cabeçalho ao baixar/importar). nil = ainda não lido.
    var channelCount: Int? = nil
    /// E-AC-3 com JOC (Dolby Atmos), lido da caixa dec3. nil = não lido / não se aplica.
    var isAtmos: Bool? = nil
    /// Quando a faixa entrou no app (para "Adicionados recentemente"). Faixas antigas recebem
    /// a data de criação do arquivo na próxima varredura.
    var addedAt: Date? = nil
    /// Edições feitas no app (nome, álbum, capa...). Ficam por cima das tags do arquivo e
    /// sobrevivem a uma nova leitura das tags; o arquivo de música não é alterado.
    var userEdits: TrackEdits? = nil
    /// MD5 do conteúdo: na lista do Drive vem do Google; na biblioteca é lido do arquivo do
    /// iPhone. Iguais = mesma música, mesmo que tenha entrado por Wi-Fi ou AirDrop.
    var contentMD5: String? = nil
    /// Arquivos do Drive com o mesmo conteúdo desta faixa, que entrou por outro caminho.
    var linkedDriveIDs: [String]? = nil
    /// Quando o arquivo (ou a pasta) entrou no Google Drive. Só nas listas do Drive.
    var driveCreatedAt: Date? = nil

    /// Reaplica as edições do usuário sobre os campos lidos do arquivo.
    mutating func applyUserEdits() {
        guard let e = userEdits else { return }
        if let v = e.title { metaTitle = v }
        if let v = e.artist { metaArtist = v }
        if let v = e.album { metaAlbum = v }
        if let v = e.albumArtist { metaAlbumArtist = v }
        // 0 = número tirado ("Tirar do álbum"): fica sem número, não "0".
        if let v = e.trackNumber { trackNumber = v == TrackEdits.noNumber ? nil : v }
        if let v = e.discNumber { discNumber = v }
        if let v = e.artworkFilename { artworkFilename = v }
    }

    /// Contêiner MP4 (.m4a/.mp4): dá para ler a caixa dec3 direto do arquivo.
    var isMP4Container: Bool {
        ["m4a", "mp4", "m4v", "mov"].contains(fileExtension)
    }

    var isMultichannel: Bool {
        (channelCount ?? 0) > 2
    }

    /// Selo curto de canais: "Atmos", "7.1", "5.1", "4.0" ou "N ch". nil para estéreo/mono/desconhecido.
    var channelBadge: String? {
        if isAtmos == true { return "Atmos" }
        guard let n = channelCount, n > 2 else { return nil }
        return AudioStreamInfo.layoutName(channels: n)
    }

    /// AC-3/E-AC-3 "crus" (sem contêiner MP4): o AVFoundation só abre como arquivo local,
    /// nunca por streaming HTTP (testado: nenhum MIME nem resource loader funciona).
    var isRawDolbyStream: Bool {
        ["ac3", "ec3", "eac3"].contains(fileExtension)
    }

    var isFolder: Bool {
        mimeType == "application/vnd.google-apps.folder"
    }

    var fileExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    var displayTitle: String {
        if let metaTitle, !metaTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return metaTitle
        }
        if isFolder { return name }
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty else { return name }
        return String(name.dropLast(ext.count + 1))
    }

    var displayArtist: String {
        if let metaArtist, !metaArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return metaArtist
        }
        return "Artista Desconhecido"
    }

    var displayAlbum: String {
        if let metaAlbum, !metaAlbum.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return metaAlbum
        }
        // Tirada do álbum no app: fica sem álbum (não cai de volta no nome da pasta).
        if userEdits?.album == TrackEdits.noAlbum { return Self.noAlbumTitle }
        if let folderName, !folderName.isEmpty, folderName != "Meu Drive", folderName != "My Drive", folderName != "Documents" {
            return folderName
        }
        return Self.noAlbumTitle
    }

    static let noAlbumTitle = "Sem Álbum"

    var formatBadge: String {
        switch fileExtension {
        case "flac": return "FLAC"
        case "m4a", "alac": return "M4A"
        case "wav": return "WAV"
        case "aif", "aiff": return "AIFF"
        case "caf": return "CAF"
        case "mp3": return "MP3"
        case "ec3", "eac3": return "E-AC-3"
        case "ac3": return "AC-3"
        case "mp4": return "MP4"
        default: return fileExtension.uppercased()
        }
    }

    /// MIME para o streaming (a URL do Drive não tem extensão). Só tipos que o AVFoundation
    /// aceita: "audio/eac3"/"audio/ac3" NÃO existem para ele (a faixa não abria), e ".alac"
    /// é um contêiner MP4 (antes era forçado como FLAC). nil = não forçar.
    var streamingMIMEType: String? {
        switch fileExtension {
        case "flac": return "audio/flac"
        case "m4a", "mp4", "alac": return "audio/mp4"
        case "wav": return "audio/wav"
        case "aif", "aiff": return "audio/aiff"
        case "caf": return "audio/x-caf"
        case "mp3": return "audio/mpeg"
        default:
            let known = ["audio/flac", "audio/mp4", "audio/x-m4a", "audio/wav", "audio/x-wav",
                         "audio/aiff", "audio/x-aiff", "audio/x-caf", "audio/mpeg"]
            return known.contains(mimeType) ? mimeType : nil
        }
    }

    var formattedSize: String? {
        guard let size, size > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    static let supportedAudioExtensions: Set<String> = [
        // "eac3" é a extensão que o ffmpeg e a maioria das ferramentas usa para E-AC-3;
        // sem ela esses arquivos nem apareciam no Drive/biblioteca.
        "flac", "m4a", "wav", "aif", "aiff", "caf", "mp3", "alac", "mp4", "ec3", "eac3", "ac3"
    ]

    var isSupportedAudio: Bool {
        if isFolder { return false }
        if Self.supportedAudioExtensions.contains(fileExtension) { return true }
        return mimeType.hasPrefix("audio/")
    }
}

struct AlbumGroup: Identifiable, Hashable {
    /// Metade de um álbum mostrado em dois: as faixas Atmos ou todas as outras (7.1, 5.1, estéreo).
    enum Part: Hashable {
        case atmos, others
    }

    /// Chave normalizada (artista do álbum + título), igual à usada no agrupamento.
    /// A metade Atmos de um álbum separado ganha um sufixo; a outra fica com a chave original.
    let id: String
    let title: String
    let artist: String
    let artworkFilename: String?
    let tracks: [DriveItem]
    /// nil = álbum inteiro. O título é o mesmo nas duas metades (é o que a edição grava nas faixas).
    var part: Part? = nil

    /// Chave do álbum inteiro, igual nas duas metades.
    var baseID: String {
        part == .atmos ? String(id.dropLast(LibraryGrouping.atmosSuffix.count)) : id
    }

    /// Tem Atmos junto com outro formato: dá para separar.
    var mixesAtmos: Bool {
        LibraryGrouping.mixesAtmos(tracks)
    }
}

struct ArtistGroup: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let albums: [AlbumGroup]
    let tracks: [DriveItem]
    let artworkFilename: String?
}

/// Campos editados pelo usuário. nil = usa o que veio do arquivo.
struct TrackEdits: Codable, Hashable {
    var title: String?
    var artist: String?
    var album: String?
    var albumArtist: String?
    var trackNumber: Int?
    var discNumber: Int?
    /// Capa escolhida no app (arquivo na pasta de capas).
    var artworkFilename: String?

    /// Valor de `album` que tira a faixa do álbum ("Tirar do álbum").
    static let noAlbum = ""
    /// Valor de `trackNumber` que tira o número da faixa.
    static let noNumber = 0

    var isEmpty: Bool {
        title == nil && artist == nil && album == nil && albumArtist == nil
            && trackNumber == nil && discNumber == nil && artworkFilename == nil
    }

    /// Junta edições: o que vier preenchido em `other` substitui.
    func merged(with other: TrackEdits) -> TrackEdits {
        TrackEdits(
            title: other.title ?? title,
            artist: other.artist ?? artist,
            album: other.album ?? album,
            albumArtist: other.albumArtist ?? albumArtist,
            trackNumber: other.trackNumber ?? trackNumber,
            discNumber: other.discNumber ?? discNumber,
            artworkFilename: other.artworkFilename ?? artworkFilename
        )
    }
}

struct BreadcrumbFolder: Identifiable, Hashable, Codable {
    let id: String
    let name: String
}

/// 100% real CoreAudio + AVAudioSession telemetry — never guessed from filenames.
struct AudioStreamInfo: Equatable {
    var isInspected: Bool = false
    var sourceCodec: String = ""
    var sourceChannels: Int = 0
    var sourceChannelLayout: String = ""
    /// Rótulos na ordem real dos canais e de onde vieram (cabeçalho, máscara do FLAC ou presumidos).
    var layoutLabels: [String] = []
    var layoutSource: String = ""
    var layoutIsGuessed: Bool = false
    /// E-AC-3 com JOC (Dolby Atmos), lido da caixa dec3 do arquivo.
    var isAtmosJOC: Bool = false
    var jocComplexity: Int = 0
    /// E-AC-3 cuja dec3 não pôde ser lida: não dá para afirmar se é Atmos.
    var jocUnknown: Bool = false
    /// Codec é E-AC-3 (inclui a variante 'ec+3'); usado pelo mixer, sem comparar textos.
    var isEAC3: Bool = false
    /// Diagnóstico: formato e cookie como o sistema reportou, e de onde veio a detecção de Atmos.
    var formatFourCC: String = ""
    var cookieBytes: Int = 0
    var jocSource: String = ""
    var sampleRate: Double = 0
    var bitDepth: Int = 0
    var outputChannels: Int = 0
    var maxOutputChannels: Int = 0
    var supportsMultichannel: Bool = false
    var isSpatialAudioEnabled: Bool = false
    /// O app desligou o espacial desta faixa (botão "Estéreo" ou mixer com Atmos/E-AC-3).
    /// isSpatialAudioEnabled só diz se o FONE está com o espacial ligado: sem isto, a pílula
    /// seguia dizendo "Atmos → Áudio Espacial" depois de mutar um canal.
    var appSpatialOff: Bool = false
    /// O arquivo tem mais de 2 canais ou foi confirmado como Dolby Atmos (JOC).
    var isMultichannelOrAtmos: Bool {
        sourceChannels > 2 || isAtmosJOC
    }

    /// Espacial realmente em uso nesta faixa: ligado no fone E permitido pelo app.
    var spatialInUse: Bool { isSpatialAudioEnabled && !appSpatialOff }

    /// App permite Espacial nesta faixa, mas o iOS reporta `isSpatialAudioEnabled == false`
    /// nesta saída (comum nos alto-falantes do iPhone e em alguns fones).
    var spatialAllowedWithoutSystemReport: Bool {
        isMultichannelOrAtmos && outputChannels < max(sourceChannels, 3) && !appSpatialOff && !isSpatialAudioEnabled
    }
    var outputPortName: String = ""
    var outputPortType: String = ""
    var isOffline: Bool = false

    enum VerdictLevel: Equatable {
        case loading
        case trueMultichannel
        case spatialVirtualized
        case downmixed
        case stereo
    }

    var verdictLevel: VerdictLevel {
        guard isInspected, sourceChannels > 0 || isAtmosJOC else { return .loading }
        // > 2 (antes >= 6): 4.0 e outros multicanais eram tratados como "estéreo".
        if isMultichannelOrAtmos {
            if sourceChannels > 2, outputChannels >= sourceChannels {
                return .trueMultichannel
            } else if spatialInUse {
                return .spatialVirtualized
            } else {
                return .downmixed
            }
        }
        return .stereo
    }

    /// Nome do layout pelo número de canais (base do Atmos em 10/12 canais).
    static func layoutName(channels n: Int) -> String {
        switch n {
        case 1: return "1.0"
        case 2: return "2.0"
        case 4: return "4.0"
        case 6: return "5.1"
        case 8: return "7.1"
        case 10: return "5.1.4"
        case 12: return "7.1.4"
        default: return "\(n) ch"
        }
    }

    /// "7.1", "Atmos 5.1": sem o "(8 ch)", como nos selos das listas.
    var compactChannelBadge: String {
        shortChannelBadge.replacingOccurrences(of: #" \(\d+ ch\)$"#, with: "", options: .regularExpression)
    }

    var shortChannelBadge: String {
        guard isInspected, sourceChannels > 0 else { return "Analisando..." }
        // Atmos (JOC): o arquivo traz uma base 5.1/7.1 + objetos.
        if isAtmosJOC { return "Atmos \(Self.layoutName(channels: sourceChannels))" }
        if sourceChannels > 2, layoutLabels.count == sourceChannels {
            return "\(AudioFormatInspector.shortLayoutName(labels: layoutLabels)) (\(sourceChannels) ch)"
        }
        switch sourceChannels {
        case 2: return "2.0 Estéreo"
        case 1: return "1.0 Mono"
        case 4, 6, 8, 10, 12: return "\(Self.layoutName(channels: sourceChannels)) (\(sourceChannels) ch)"
        default: return "\(sourceChannels) canais"
        }
    }

    var sampleRateLabel: String {
        guard sampleRate > 0 else { return "" }
        let khz = sampleRate / 1000.0
        if khz.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(khz)) kHz"
        }
        return String(format: "%.1f kHz", khz)
    }

    var bitDepthLabel: String {
        bitDepth > 0 ? "\(bitDepth)-bit" : ""
    }
}
