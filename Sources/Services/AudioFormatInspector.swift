import AudioToolbox
import CoreMedia
import Foundation

/// Leitura do formato real do áudio (codec, canais, layout, Dolby Atmos/JOC).
/// Fica fora do AudioPlayerManager (que é @MainActor) para poder ser usada também
/// ao indexar a biblioteca, em segundo plano.
enum AudioFormatInspector {
    /// 'ec+3': identificador usado para E-AC-3 com JOC (Atmos) em alguns caminhos do CoreAudio/HLS.
    static let formatEAC3JOC: AudioFormatID = 0x6563_2B33

    /// Código de 4 letras do formato (ex.: "ec-3"), para diagnóstico.
    static func fourCC(_ formatID: AudioFormatID) -> String {
        let chars = [24, 16, 8, 0].map { UInt8((formatID >> UInt32($0)) & 0xFF) }
        return String(bytes: chars, encoding: .ascii) ?? String(formatID)
    }

    /// Tamanho do magic cookie que o sistema expôs (diagnóstico).
    static func cookieSize(of desc: CMAudioFormatDescription) -> Int {
        var size = 0
        _ = CMAudioFormatDescriptionGetMagicCookie(desc, sizeOut: &size)
        return size
    }

    static func isEAC3(_ formatID: AudioFormatID) -> Bool {
        formatID == kAudioFormatEnhancedAC3 || formatID == formatEAC3JOC
    }

    /// Detecta E-AC-3 + JOC (Dolby Atmos) pela caixa `dec3`: `flag_ec3_extension_type_a`
    /// + `complexity_index_type_a` (ETSI TS 103 420). Funciona para .m4a/.mp4 e também para
    /// .ec3/.eac3 crus (o CoreAudio monta a dec3 a partir do bitstream).
    /// `nil` = não dá para saber (sem dec3 legível); `false` = E-AC-3 sem JOC.
    static func detectJOC(in desc: CMAudioFormatDescription) -> (isJOC: Bool, complexity: Int)? {
        guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
              isEAC3(asbd.mFormatID) else { return (false, 0) }
        guard let payload = dec3Payload(of: desc) else {
            return asbd.mFormatID == formatEAC3JOC ? (true, 0) : nil
        }
        if let parsed = parseDec3(payload) { return parsed }
        return asbd.mFormatID == formatEAC3JOC ? (true, 0) : nil
    }

    /// Conteúdo da caixa dec3 (sem o cabeçalho tamanho+tipo), venha ela do magic cookie
    /// (com ou sem cabeçalho) ou das extensões da sample description.
    private static func dec3Payload(of desc: CMAudioFormatDescription) -> [UInt8]? {
        let tag: [UInt8] = [0x64, 0x65, 0x63, 0x33] // "dec3"
        var size = 0
        if let ptr = CMAudioFormatDescriptionGetMagicCookie(desc, sizeOut: &size), size > 0 {
            let bytes = [UInt8](UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: UInt8.self), count: size))
            if let start = find(tag, in: bytes) { return Array(bytes[(start + 4)...]) }
            if bytes.count >= 5 { return bytes } // cookie = só o payload
        }
        if let atoms = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
           let data = atoms["dec3"] as? Data {
            return [UInt8](data)
        }
        return nil
    }

    static func find(_ needle: [UInt8], in hay: [UInt8]) -> Int? {
        guard !needle.isEmpty, hay.count >= needle.count else { return nil }
        for i in 0...(hay.count - needle.count) where hay[i..<(i + needle.count)].elementsEqual(needle) {
            return i
        }
        return nil
    }

    static func parseDec3(_ p: [UInt8]) -> (isJOC: Bool, complexity: Int)? {
        var bit = 0
        func read(_ n: Int) -> Int? {
            guard bit + n <= p.count * 8 else { return nil }
            var v = 0
            for _ in 0..<n { v = (v << 1) | Int((p[bit >> 3] >> (7 - UInt8(bit & 7))) & 1); bit += 1 }
            return v
        }
        guard read(13) != nil, let numInd = read(3) else { return nil }
        for _ in 0...numInd {
            guard read(2) != nil, read(5) != nil, read(1) != nil, read(1) != nil, read(3) != nil,
                  read(3) != nil, read(1) != nil, read(3) != nil, let numDep = read(4) else { return nil }
            if numDep > 0 { guard read(9) != nil else { return nil } } else { guard read(1) != nil else { return nil } }
        }
        // Sem os bytes da extensão: dec3 completa, E-AC-3 comum (sem JOC).
        guard read(7) != nil, let flag = read(1) else { return (false, 0) }
        guard flag == 1, let complexity = read(8) else { return (false, 0) }
        return (true, complexity)
    }

    static func codecName(for formatID: AudioFormatID) -> String {
        switch formatID {
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatLinearPCM: return "PCM"
        case kAudioFormatMPEG4AAC: return "AAC"
        case kAudioFormatEnhancedAC3, formatEAC3JOC: return "E-AC-3"
        case kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "HE-AAC"
        case kAudioFormatMPEG4AAC_ELD, kAudioFormatMPEG4AAC_LD: return "AAC-LD"
        case kAudioFormatAC3: return "AC-3"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatOpus: return "Opus"
        default:
            let chars: [UInt8] = [
                UInt8((formatID >> 24) & 0xFF),
                UInt8((formatID >> 16) & 0xFF),
                UInt8((formatID >> 8) & 0xFF),
                UInt8(formatID & 0xFF)
            ]
            let s = String(bytes: chars, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
            return s.isEmpty ? "Áudio" : s
        }
    }

    static func resolveBitDepth(asbd: AudioStreamBasicDescription) -> Int {
        if asbd.mBitsPerChannel > 0 {
            return Int(asbd.mBitsPerChannel)
        }
        if asbd.mFormatID == kAudioFormatAppleLossless {
            switch asbd.mFormatFlags {
            case 1: return 16
            case 2: return 20
            case 3: return 24
            case 4: return 32
            default: return 0
            }
        }
        return 0
    }

    static func channelLayoutName(for layout: AudioChannelLayout, labels: [String]) -> String {
        channelLayoutName(tag: layout.mChannelLayoutTag, bitmap: layout.mChannelBitmap, labels: labels)
    }

    static func channelLayoutName(for layoutPtr: UnsafePointer<AudioChannelLayout>, byteSize: Int, labels: [String]) -> String {
        guard let header = readLayoutHeader(from: UnsafeRawPointer(layoutPtr), byteSize: byteSize) else {
            let joined = labels.joined(separator: " ")
            let name = friendlyLayoutName(labels: labels)
            return "\(name) (\(joined))"
        }
        return channelLayoutName(tag: header.tag, bitmap: header.bitmap, labels: labels)
    }

    private static func channelLayoutName(tag: AudioChannelLayoutTag, bitmap: AudioChannelBitmap, labels: [String]) -> String {
        let joined = labels.joined(separator: " ")
        let name = friendlyLayoutName(labels: labels)
        switch tag {
        case kAudioChannelLayoutTag_UseChannelBitmap:
            return "\(name) (\(joined)) · bitmap 0x\(String(bitmap.rawValue, radix: 16))"
        default:
            return "\(name) (\(joined))"
        }
    }

    /// "7.1", "5.1.2", "7.1.4"... contado pelos rótulos reais (base . LFE . altura),
    /// em vez de presumir pelo número de canais (10 canais pode ser 5.1.4 ou 7.1.2).
    static func shortLayoutName(labels: [String]) -> String {
        guard !labels.isEmpty else { return "" }
        if labels.count == 1 { return "1.0" }
        let heights: Set<String> = ["Ltf", "Rtf", "Ctf", "Ltb", "Rtb", "Ctb", "Ltm", "Rtm", "Ts"]
        let lfe = labels.filter { $0 == "LFE" || $0 == "LFE2" }.count
        let h = labels.filter { heights.contains($0) }.count
        let base = labels.count - lfe - h
        return h > 0 ? "\(base).\(lfe).\(h)" : "\(base).\(lfe)"
    }

    /// Nome legível com a variante, quando faz diferença para onde o som vai.
    static func friendlyLayoutName(labels: [String]) -> String {
        let short = shortLayoutName(labels: labels)
        let set = Set(labels)
        if set.isSuperset(of: ["Lc", "Rc"]) && set.isSuperset(of: ["Ls", "Rs"]) {
            return "\(short) frontal (Lc/Rc na frente)"
        }
        if set.isSuperset(of: ["Lw", "Rw"]) { return "\(short) wide" }
        if set.isSuperset(of: ["Rls", "Rrs"]) && set.isSuperset(of: ["Ls", "Rs"]) {
            return "\(short) surround (laterais + traseiras)"
        }
        if labels == ["L", "R"] { return "2.0 estéreo" }
        if labels.count == 4 && set == ["L", "R", "Ls", "Rs"] { return "4.0 quad" }
        return short
    }

    /// Rótulos a partir de uma máscara de canais no padrão WAVE (dwChannelMask),
    /// usada no bitmap do CoreAudio e na tag WAVEFORMATEXTENSIBLE_CHANNEL_MASK do FLAC.
    static func labelsFromWaveMask(_ bits: UInt32) -> [String] {
        // WAVE: BACK_LEFT (bit 4) e SIDE_LEFT (bit 9). Com laterais presentes, as "back" são traseiras.
        let hasSide = (bits & (1 << 9)) != 0 || (bits & (1 << 10)) != 0
        let table: [(Int, String)] = [
            (0, "L"), (1, "R"), (2, "C"), (3, "LFE"),
            (4, hasSide ? "Rls" : "Ls"), (5, hasSide ? "Rrs" : "Rs"),
            (6, "Lc"), (7, "Rc"), (8, "Cs"), (9, "Ls"), (10, "Rs"), (11, "Ts"),
            (12, "Ltf"), (13, "Ctf"), (14, "Rtf"), (15, "Ltb"), (16, "Ctb"), (17, "Rtb")
        ]
        return table.compactMap { bit, name in (bits & (1 << UInt32(bit))) != 0 ? name : nil }
    }

    private struct ChannelLayoutHeader {
        let tag: AudioChannelLayoutTag
        let bitmap: AudioChannelBitmap
        let numberOfDescriptions: UInt32
    }

    static let layoutDescriptionsOffset =
        MemoryLayout<AudioChannelLayout>.offset(of: \AudioChannelLayout.mChannelDescriptions) ?? 12

    /// Lê apenas os 3 campos fixos do cabeçalho (12 bytes) sem acessar além de `byteSize`,
    /// suportando layouts só de tag/bitmap menores que `MemoryLayout<AudioChannelLayout>.size`.
    private static func readLayoutHeader(from raw: UnsafeRawPointer, byteSize: Int) -> ChannelLayoutHeader? {
        let tagOffset = MemoryLayout<AudioChannelLayout>.offset(of: \AudioChannelLayout.mChannelLayoutTag) ?? 0
        let bitmapOffset = MemoryLayout<AudioChannelLayout>.offset(of: \AudioChannelLayout.mChannelBitmap) ?? 4
        let countOffset = MemoryLayout<AudioChannelLayout>.offset(of: \AudioChannelLayout.mNumberChannelDescriptions) ?? 8
        let minHeaderSize = max(
            layoutDescriptionsOffset,
            tagOffset + MemoryLayout<AudioChannelLayoutTag>.size,
            bitmapOffset + MemoryLayout<UInt32>.size,
            countOffset + MemoryLayout<UInt32>.size
        )
        guard byteSize >= minHeaderSize else { return nil }
        let tag = raw.loadUnaligned(fromByteOffset: tagOffset, as: AudioChannelLayoutTag.self)
        let bitmapRaw = raw.loadUnaligned(fromByteOffset: bitmapOffset, as: UInt32.self)
        let count = raw.loadUnaligned(fromByteOffset: countOffset, as: UInt32.self)
        return ChannelLayoutHeader(
            tag: tag,
            bitmap: AudioChannelBitmap(rawValue: bitmapRaw),
            numberOfDescriptions: count
        )
    }

    /// Calcula o tamanho total necessário (cabeçalho + `count` descritores) com proteção contra overflow.
    static func channelDescriptionsByteLength(
        count: Int,
        headerOffset: Int = layoutDescriptionsOffset,
        descriptionStride: Int = MemoryLayout<AudioChannelDescription>.stride
    ) -> Int? {
        guard count >= 0, headerOffset >= 0, descriptionStride > 0 else { return nil }
        let (descriptionsBytes, mulOverflow) = count.multipliedReportingOverflow(by: descriptionStride)
        guard !mulOverflow else { return nil }
        let (requiredBytes, addOverflow) = headerOffset.addingReportingOverflow(descriptionsBytes)
        guard !addOverflow else { return nil }
        return requiredBytes
    }

    /// Lê `mChannelLabel` de todos os descritores somente se todos couberem dentro de `byteSize`.
    private static func readChannelDescriptionLabels(
        from raw: UnsafeRawPointer,
        byteSize: Int,
        numberOfDescriptions: UInt32
    ) -> [AudioChannelLabel]? {
        guard byteSize >= layoutDescriptionsOffset,
              let n = Int(exactly: numberOfDescriptions),
              let requiredBytes = channelDescriptionsByteLength(count: n),
              requiredBytes <= byteSize else { return nil }

        let stride = MemoryLayout<AudioChannelDescription>.stride
        let labelOffset = MemoryLayout<AudioChannelDescription>.offset(of: \AudioChannelDescription.mChannelLabel) ?? 0
        var labels: [AudioChannelLabel] = []
        labels.reserveCapacity(n)
        for i in 0..<n {
            let entryOffset = layoutDescriptionsOffset + i * stride
            let label = raw.loadUnaligned(fromByteOffset: entryOffset + labelOffset, as: AudioChannelLabel.self)
            labels.append(label)
        }
        return labels
    }

    /// Rótulos na ORDEM REAL dos canais do arquivo, lidos do próprio layout
    /// (tag, bitmap ou descritores) — nunca de uma ordem presumida.
    /// Devolve nil se o buffer for truncado/inválido ou se não for possível resolver todos os canais.
    static func channelLabels(for layoutPtr: UnsafePointer<AudioChannelLayout>, byteSize: Int, count: Int) -> [String]? {
        guard count > 0, byteSize > 0 else { return nil }
        let rawLayout = UnsafeRawPointer(layoutPtr)
        guard let header = readLayoutHeader(from: rawLayout, byteSize: byteSize) else { return nil }
        var labelIDs: [AudioChannelLabel] = []

        // Layouts Atmos (tags 192<<16 | n): a API do CoreAudio não os detalha; a ordem é fixa.
        switch header.tag {
        case kAudioChannelLayoutTag_Atmos_5_1_4 where count == 10:
            return ["L", "R", "C", "LFE", "Ls", "Rs", "Ltf", "Rtf", "Ltb", "Rtb"]
        case kAudioChannelLayoutTag_Atmos_7_1_4 where count == 12:
            return ["L", "R", "C", "LFE", "Ls", "Rs", "Rls", "Rrs", "Ltf", "Rtf", "Ltb", "Rtb"]
        default: break
        }

        switch header.tag {
        case kAudioChannelLayoutTag_UseChannelDescriptions:
            guard let parsed = readChannelDescriptionLabels(
                from: rawLayout,
                byteSize: byteSize,
                numberOfDescriptions: header.numberOfDescriptions
            ) else { return nil }
            labelIDs = parsed
        case kAudioChannelLayoutTag_UseChannelBitmap:
            // Ordem WAVE: bits em ordem crescente.
            let names = labelsFromWaveMask(header.bitmap.rawValue)
            return names.count == count ? names : nil
        default:
            var tag = header.tag
            var size: UInt32 = 0
            guard AudioFormatGetPropertyInfo(kAudioFormatProperty_ChannelLayoutForTag,
                                             UInt32(MemoryLayout<AudioChannelLayoutTag>.size),
                                             &tag, &size) == noErr, size > 0 else { return nil }
            let allocatedSize = Int(size)
            let raw = UnsafeMutableRawPointer.allocate(byteCount: allocatedSize,
                                                       alignment: MemoryLayout<AudioChannelLayout>.alignment)
            defer { raw.deallocate() }
            guard AudioFormatGetProperty(kAudioFormatProperty_ChannelLayoutForTag,
                                         UInt32(MemoryLayout<AudioChannelLayoutTag>.size),
                                         &tag, &size, raw) == noErr else { return nil }
            let resolvedSize = min(allocatedSize, Int(size))
            let resolvedRaw = UnsafeRawPointer(raw)
            guard let resolvedHeader = readLayoutHeader(from: resolvedRaw, byteSize: resolvedSize),
                  let resolvedLabels = readChannelDescriptionLabels(
                      from: resolvedRaw,
                      byteSize: resolvedSize,
                      numberOfDescriptions: resolvedHeader.numberOfDescriptions
                  ) else { return nil }
            labelIDs = resolvedLabels
        }

        guard labelIDs.count == count, count > 0 else { return nil }
        let names = labelIDs.map(shortName(for:))
        // Rótulos desconhecidos/duplicados não ajudam: cai no padrão.
        if names.contains(where: { $0.hasPrefix("?") }) || Set(names).count != names.count { return nil }
        return names
    }

    private static func shortName(for label: AudioChannelLabel) -> String {
        switch label {
        case 1: return "L"
        case 2: return "R"
        case 3: return "C"
        case 4: return "LFE"
        case 5: return "Ls"
        case 6: return "Rs"
        case 7: return "Lc"
        case 8: return "Rc"
        case 9: return "Cs"
        case 10: return "Lsd"
        case 11: return "Rsd"
        case 12: return "Ts"
        case 13: return "Ltf"
        case 14: return "Ctf"
        case 15: return "Rtf"
        case 16: return "Ltb"
        case 17: return "Ctb"
        case 18: return "Rtb"
        case 33: return "Rls"
        case 34: return "Rrs"
        case 35: return "Lw"
        case 36: return "Rw"
        case 37: return "LFE2"
        case 42: return "M"
        case kAudioChannelLabel_LeftTopMiddle: return "Ltm"
        case kAudioChannelLabel_RightTopMiddle: return "Rtm"
        case kAudioChannelLabel_LeftTopRear: return "Ltb"
        case kAudioChannelLabel_RightTopRear: return "Rtb"
        case kAudioChannelLabel_CenterTopRear: return "Ctb"
        case kAudioChannelLabel_LeftSideSurround: return "Ls"
        case kAudioChannelLabel_RightSideSurround: return "Rs"
        default: return "?\(label)"
        }
    }

    static func defaultChannelLabels(count: Int) -> [String] {
        switch count {
        case ...0: return []
        case 1: return ["C"]
        case 2: return ["L", "R"]
        // Ordem padrão do FLAC/WAVE para cada número de canais (spec do FLAC, seção "Channels").
        case 3: return ["L", "R", "C"]
        case 4: return ["L", "R", "Ls", "Rs"]
        case 5: return ["L", "R", "C", "Ls", "Rs"]
        case 6: return ["L", "R", "C", "LFE", "Ls", "Rs"]
        case 7: return ["L", "R", "C", "LFE", "Cs", "Ls", "Rs"]
        // Sem layout declarado (ex.: FLAC 7.1 do ffmpeg): ordem WAVE/SMPTE FL FR FC LFE BL BR SL SR (+ TFL TFR TBL TBR).
        case 8: return ["L", "R", "C", "LFE", "Rls", "Rrs", "Ls", "Rs"]
        case 10: return ["L", "R", "C", "LFE", "Ls", "Rs", "Ltf", "Rtf", "Ltb", "Rtb"]
        case 12: return ["L", "R", "C", "LFE", "Rls", "Rrs", "Ls", "Rs", "Ltf", "Rtf", "Ltb", "Rtb"]
        default: return (1...max(count, 1)).map { "Ch \($0)" }
        }
    }
}
