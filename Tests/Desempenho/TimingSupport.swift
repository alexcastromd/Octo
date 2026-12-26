import AVFoundation
import Foundation
import XCTest
@testable import Octo

/// Utilitários de medição compartilhados entre os testes de desempenho em Release.
///
/// Só medem tempos (sem reprovar por lentidão), imprimindo no formato `TEMPO|nome|mediana|pior|`
/// que o workflow `tests.yml` lê para montar a tabela no resumo da execução.
enum TimingBench {
    static func milliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    static func report(_ name: String, _ times: [Double]) {
        precondition(!times.isEmpty, "É preciso ao menos uma medição para \(name)")
        precondition(!name.contains("|"), "O nome da medida não pode conter '|': \(name)")
        let sorted = times.sorted()
        print(String(format: "\nTEMPO|%@|%.2f|%.2f|\n", name, sorted[sorted.count / 2], sorted[sorted.count - 1]))
        fflush(stdout)
    }

    static func measure(
        _ name: String,
        repetitions: Int = 15,
        warmup: Int = 1,
        _ work: () throws -> Void
    ) rethrows {
        for _ in 0..<max(0, warmup) {
            try autoreleasepool { try work() }
        }
        var times: [Double] = []
        times.reserveCapacity(repetitions)
        for _ in 0..<repetitions {
            let start = DispatchTime.now().uptimeNanoseconds
            try autoreleasepool { try work() }
            times.append(milliseconds(since: start))
        }
        report(name, times)
    }

    /// Versão assíncrona sem `autoreleasepool` envolvendo `await` (o pool precisa ser síncrono).
    @MainActor
    static func measureAsync(
        _ name: String,
        repetitions: Int = 7,
        warmup: Int = 1,
        _ work: () async throws -> Void
    ) async rethrows {
        for _ in 0..<max(0, warmup) {
            try await work()
        }
        var times: [Double] = []
        times.reserveCapacity(repetitions)
        for _ in 0..<repetitions {
            let start = DispatchTime.now().uptimeNanoseconds
            try await work()
            times.append(milliseconds(since: start))
        }
        report(name, times)
    }

    /// Espera uma condição sem `sleep` fixo; falha com o arquivo e a linha de quem chamou.
    @MainActor
    @discardableResult
    static func wait(
        _ what: String,
        timeout: Double = 10,
        file: StaticString = #filePath,
        line: UInt = #line,
        until condition: () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Tempo esgotado: \(what)", file: file, line: line)
                return false
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }
}

/// Sessão de áudio falsa para não tocar na `AVAudioSession` real (que bloqueia a thread
/// principal no simulador e distorce as medições).
@MainActor
final class SilentAudioSession: AudioSessionControlling {
    var category: AVAudioSession.Category = .ambient
    var mode: AVAudioSession.Mode = .default
    var routeSharingPolicy: AVAudioSession.RouteSharingPolicy = .default
    var supportsMultichannelContent = false

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        policy: AVAudioSession.RouteSharingPolicy
    ) throws {
        self.category = category
        self.mode = mode
        routeSharingPolicy = policy
    }

    func setSupportsMultichannelContent(_ inValue: Bool) throws {
        supportsMultichannelContent = inValue
    }

    func setActive(_ active: Bool) throws {}
}

/// Geração determinística de arquivos de áudio reais e buffers sintéticos para testes pesados.
enum SyntheticAudio {
    /// Preenche um buffer de áudio com harmônicos distintos por canal (amplitude 0,72 por padrão,
    /// para gerar RMS real e cruzar o joelho 0,8 do limitador suave quando o reforço liga).
    static func fillSignal(
        _ pointer: UnsafeMutablePointer<Float>,
        channels: Int,
        frames: Int,
        interleaved: Bool,
        amplitude: Float = 0.72
    ) {
        guard channels > 0, frames > 0 else { return }
        let twoPi = Float.pi * 2
        if interleaved {
            for frame in 0..<frames {
                let phaseBase = Float(frame) / 48_000
                let row = frame * channels
                for ch in 0..<channels {
                    let freq = 110 + Float(ch) * 53
                    let fundamental = sin(twoPi * freq * phaseBase)
                    let harmonic = 0.35 * sin(twoPi * freq * 2.5 * phaseBase)
                    pointer[row + ch] = amplitude * 0.74 * (fundamental + harmonic)
                }
            }
        } else {
            for ch in 0..<channels {
                let freq = 110 + Float(ch) * 53
                let dst = pointer + ch * frames
                for frame in 0..<frames {
                    let t = Float(frame) / 48_000
                    let fundamental = sin(twoPi * freq * t)
                    let harmonic = 0.35 * sin(twoPi * freq * 2.5 * t)
                    dst[frame] = amplitude * 0.74 * (fundamental + harmonic)
                }
            }
        }
    }

    /// Grava um arquivo CAF Float32 real com layout explícito e retorna o tamanho final em bytes.
    /// Reutiliza um único bloco de até 32.768 quadros para gerar arquivos grandes rapidamente.
    static func writeCAF(
        to url: URL,
        layoutTag: AudioChannelLayoutTag,
        sampleRate: Double,
        seconds: Double,
        amplitude: Float = 0.72
    ) throws -> Int64 {
        guard let layout = AVAudioChannelLayout(layoutTag: layoutTag) else {
            throw NSError(domain: "OctoDesempenho", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Layout de áudio indisponível: \(layoutTag)"
            ])
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
        let totalFrames = max(1, Int((sampleRate * seconds).rounded()))
        let chunkFrames = min(totalFrames, 32_768)

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames)),
              let channelsData = buffer.floatChannelData else {
            throw NSError(domain: "OctoDesempenho", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Não foi possível alocar buffer sintético."
            ])
        }
        let channelCount = Int(format.channelCount)
        let twoPi = Float.pi * 2
        for ch in 0..<channelCount {
            let freq = Float(110 + ch * 53)
            let dst = channelsData[ch]
            for frame in 0..<chunkFrames {
                let t = Float(frame) / Float(sampleRate)
                dst[frame] = amplitude * 0.74 * (sin(twoPi * freq * t) + 0.35 * sin(twoPi * freq * 2.5 * t))
            }
        }

        // Escopo interno para fechar e finalizar o cabeçalho do CAF antes de medir o tamanho em disco.
        do {
            let file = try AVAudioFile(
                forWriting: url,
                settings: format.settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            var remaining = totalFrames
            while remaining > 0 {
                let count = min(remaining, chunkFrames)
                buffer.frameLength = AVAudioFrameCount(count)
                try file.write(from: buffer)
                remaining -= count
            }
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.size] as? NSNumber)?.int64Value ?? 0
    }

    @MainActor
    static func makeTrack(
        id: String,
        filename: String,
        size: Int64,
        seconds: Double,
        channels: Int,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        trackNumber: Int? = nil
    ) -> DriveItem {
        var item = DriveItem(id: id, name: filename, mimeType: "audio/x-caf", size: size, folderName: nil)
        item.localRelativePath = filename
        item.isLocalImport = true
        item.durationSeconds = seconds
        item.channelCount = channels
        item.metadataVersion = OfflineManager.currentMetadataVersion
        item.metaTitle = title
        item.metaArtist = artist
        item.metaAlbum = album
        item.trackNumber = trackNumber
        return item
    }

    /// Grava um FLAC grande com STREAMINFO, capa frontal em `PICTURE` e Vorbis comments completos
    /// (incluindo `WAVEFORMATEXTENSIBLE_CHANNEL_MASK=0x063F` e ~40 tags extras). O corpo de áudio é
    /// estendido com `truncate` para simular arquivos de dezenas de MB sem lentidão na preparação.
    static func writeHeavyFLAC(to url: URL, coverBytes: Int, audioPayloadBytes: Int) throws {
        func be24(_ v: Int) -> [UInt8] { [UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func be32(_ v: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8((v >> $0) & 0xFF) } }
        func le32(_ v: Int) -> [UInt8] { [0, 8, 16, 24].map { UInt8((v >> $0) & 0xFF) } }
        func block(_ type: UInt8, last: Bool = false, _ body: [UInt8]) -> [UInt8] {
            [(last ? 0x80 : 0) | (type & 0x7F)] + be24(body.count) + body
        }

        // Bloco STREAMINFO (34 bytes) com metadados básicos.
        let streamInfo = [UInt8](repeating: 0, count: 34)

        // Bloco PICTURE (tipo 6, capa frontal = 3, JPEG sintético determinístico).
        precondition(coverBytes > 0 && coverBytes < 16 * 1024 * 1024, "Tamanho de capa fora do limite do FLACTagReader")
        let mime = Array("image/jpeg".utf8)
        var cover = [UInt8](repeating: 0xAB, count: coverBytes)
        if cover.count >= 4 {
            cover[0] = 0xFF; cover[1] = 0xD8; cover[cover.count - 2] = 0xFF; cover[cover.count - 1] = 0xD9
        }
        let pictureBody = be32(3) + be32(mime.count) + mime + be32(0) + [UInt8](repeating: 0, count: 16) + be32(cover.count) + cover

        // Bloco VORBIS_COMMENT (tipo 4, marcado como último metadado).
        var entries = [
            "TITLE=Faixa Pesada 7.1.4",
            "ARTIST=Octo Lab",
            "ALBUM=Referência Hi-Res",
            "ALBUMARTIST=Octo Lab",
            "TRACKNUMBER=1/12",
            "DISCNUMBER=1/1",
            "WAVEFORMATEXTENSIBLE_CHANNEL_MASK=0x063F"
        ]
        for i in 1...40 {
            entries.append("CUSTOM_TAG_\(i)=Valor de metadado extra para simular arquivo completo \(i)")
        }
        let vendor = Array("OctoBench".utf8)
        var vorbis = le32(vendor.count) + vendor + le32(entries.count)
        for entry in entries {
            let utf8 = Array(entry.utf8)
            vorbis += le32(utf8.count) + utf8
        }

        var data = Data("fLaC".utf8)
        data.append(contentsOf: block(0, streamInfo))
        data.append(contentsOf: block(6, pictureBody))
        data.append(contentsOf: block(4, last: true, vorbis))
        try data.write(to: url, options: .atomic)

        if audioPayloadBytes > 0 {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            try handle.truncate(atOffset: end + UInt64(audioPayloadBytes))
        }
    }

    /// Grava um contêiner M4A/MP4 grande com `mdat` estendido e `moov` no final (pior caso sem
    /// faststart), incluindo `udta` simulando capa/tags e a caixa `dec3` com Atmos/JOC.
    static func writeHeavyAtmosMP4(to url: URL, mdatPayloadBytes: Int, coverPaddingBytes: Int) throws {
        func be32(_ v: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8((v >> $0) & 0xFF) } }
        func be64(_ v: UInt64) -> [UInt8] { (0..<8).reversed().map { UInt8((v >> ($0 * 8)) & 0xFF) } }
        func box(_ type: String, _ body: [UInt8]) -> [UInt8] { be32(body.count + 8) + Array(type.utf8) + body }

        let ftyp = box("ftyp", Array("M4A ".utf8))
        let mdatTotalSize = UInt64(16 + max(0, mdatPayloadBytes))
        var mdatHeader = Data()
        mdatHeader.append(contentsOf: be32(1)) // tamanho estendido de 64 bits
        mdatHeader.append(contentsOf: Array("mdat".utf8))
        mdatHeader.append(contentsOf: be64(mdatTotalSize))

        let dec3Payload: [UInt8] = [0, 0, 0, 0, 0, 1, 16]
        let ec3Entry = box("ec-3", [UInt8](repeating: 0, count: 28) + box("dec3", dec3Payload))
        let stsd = box("stsd", [0, 0, 0, 0, 0, 0, 0, 1] + ec3Entry)
        let trak = box("trak", box("mdia", box("minf", box("stbl", stsd))))
        let udta = box("udta", [UInt8](repeating: 0x33, count: max(0, coverPaddingBytes)))
        let moov = box("moov", udta + trak)

        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.write(contentsOf: Data(ftyp))
        try handle.write(contentsOf: mdatHeader)
        let afterMdat = UInt64(ftyp.count) + mdatTotalSize
        try handle.truncate(atOffset: afterMdat)
        try handle.seek(toOffset: afterMdat)
        try handle.write(contentsOf: Data(moov))
    }
}

/// Base para os testes de desempenho de reprodução e mixer: pasta temporária isolada, sessão de
/// áudio silenciosa e restauração das chaves de `UserDefaults` tocadas durante a execução.
@MainActor
class PlaybackTimingTestCase: XCTestCase {
    private static let persistedKeys = [
        "keepMixerBetweenTracks",
        "volumeBoostDB",
        "soloMakeupEnabled",
        AudioPlayerManager.gaplessKey,
        PlaybackSessionStore.key,
        "s714.mode",
        "s714.connecting3D"
    ]

    private var savedDefaults: [String: Any?] = [:]
    private(set) var dir: URL!
    private(set) var offline: OfflineManager!
    private(set) var session: SilentAudioSession!
    private(set) var notifications: NotificationCenter!
    private(set) var coordinator: AudioSessionCoordinator!
    private(set) var lifecycle: PlaybackLifecycleCoordinator!

    override func setUp() async throws {
        try await super.setUp()
        savedDefaults.removeAll()
        for key in Self.persistedKeys {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
        }
        UserDefaults.standard.removeObject(forKey: PlaybackSessionStore.key)
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OctoTempoAudio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        offline = makeOffline()
        session = SilentAudioSession()
        notifications = NotificationCenter()
        coordinator = AudioSessionCoordinator(session: session, notificationCenter: notifications)
        lifecycle = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
    }

    override func tearDown() async throws {
        offline?.flushIndex()
        offline = nil
        coordinator = nil
        lifecycle = nil
        session = nil
        notifications = nil
        for key in Self.persistedKeys {
            if let value = savedDefaults[key] ?? nil {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        savedDefaults.removeAll()
        if let dir {
            try? FileManager.default.removeItem(at: dir)
        }
        try await super.tearDown()
    }

    func makeOffline() -> OfflineManager {
        OfflineManager(
            documentsDir: dir,
            appSupportDir: dir,
            scanOnInit: false,
            accessTokenProvider: { "token" },
            shortcutUpdater: {}
        )
    }

    func makePlayer() -> AudioPlayerManager {
        let player = AudioPlayerManager(sessionCoordinator: coordinator, lifecycle: lifecycle)
        player.bind(auth: GoogleAuthService(), offline: offline)
        return player
    }

    func stopPlayer(_ player: AudioPlayerManager) {
        player.yieldPlayback()
        player.flushSession()
    }
}
