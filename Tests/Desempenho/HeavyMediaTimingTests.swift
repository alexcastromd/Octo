import AVFoundation
import XCTest
@testable import Octo

/// Cronometra abertura, seek, leitura em blocos e extração de metadados em músicas pesadas
/// (Hi-Res 96 kHz, 192 kHz, par 7.1.4 de ~92 MB, FLAC com capa de 4 MB e M4A Atmos sem faststart).
///
/// Só mede, sem reprovar por lentidão. Os arquivos pesados são gerados em lotes para manter o pico
/// de disco baixo no simulador do GitHub Actions.
@MainActor
final class HeavyMediaTimingTests: PlaybackTimingTestCase {

    func testPlaybackStartupByTrackWeight() async throws {
        struct WeightCase {
            let id: String
            let label: String
            let layoutTag: AudioChannelLayoutTag
            let sampleRate: Double
            let seconds: Double
            let channels: Int
            let measureFullInspection: Bool
            let fullInspectionLabel: String?
        }

        let cases = [
            WeightCase(
                id: "stereo-48k",
                label: "Pesada · iniciar reprodução estéreo 48 kHz (~4 MB)",
                layoutTag: kAudioChannelLayoutTag_Stereo,
                sampleRate: 48_000, seconds: 10, channels: 2,
                measureFullInspection: false, fullInspectionLabel: nil
            ),
            WeightCase(
                id: "s51-48k",
                label: "Pesada · iniciar reprodução 5.1 48 kHz (~23 MB)",
                layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A,
                sampleRate: 48_000, seconds: 20, channels: 6,
                measureFullInspection: false, fullInspectionLabel: nil
            ),
            WeightCase(
                id: "s71-96k",
                label: "Pesada · iniciar reprodução 7.1 96 kHz (~77 MB)",
                layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C,
                sampleRate: 96_000, seconds: 25, channels: 8,
                measureFullInspection: true,
                fullInspectionLabel: "Pesada · partida + inspeção completa 7.1 96 kHz"
            ),
            WeightCase(
                id: "s71-192k",
                label: "Pesada · iniciar reprodução 7.1 192 kHz (~74 MB)",
                layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C,
                sampleRate: 192_000, seconds: 12, channels: 8,
                measureFullInspection: true,
                fullInspectionLabel: "Pesada · partida + inspeção completa 7.1 192 kHz"
            )
        ]

        let player = makePlayer()
        player.gaplessEnabled = false
        player.keepMixerBetweenTracks = false
        player.setRepeatMode(.all)
        defer { stopPlayer(player) }

        for weight in cases {
            let nameA = "\(weight.id)-a.caf"
            let nameB = "\(weight.id)-b.caf"
            let urlA = dir.appendingPathComponent(nameA)
            let urlB = dir.appendingPathComponent(nameB)
            defer {
                try? FileManager.default.removeItem(at: urlA)
                try? FileManager.default.removeItem(at: urlB)
            }

            let sizeA = try SyntheticAudio.writeCAF(
                to: urlA, layoutTag: weight.layoutTag, sampleRate: weight.sampleRate, seconds: weight.seconds
            )
            let sizeB = try SyntheticAudio.writeCAF(
                to: urlB, layoutTag: weight.layoutTag, sampleRate: weight.sampleRate, seconds: weight.seconds
            )
            let tracks = [
                SyntheticAudio.makeTrack(id: "\(weight.id)-a", filename: nameA, size: sizeA, seconds: weight.seconds, channels: weight.channels),
                SyntheticAudio.makeTrack(id: "\(weight.id)-b", filename: nameB, size: sizeB, seconds: weight.seconds, channels: weight.channels)
            ]

            await player.playInOrder(list: tracks)
            await TimingBench.measureAsync(weight.label, repetitions: 7) {
                await player.nextTrack()
                XCTAssertTrue(player.isPlaying)
            }

            if weight.measureFullInspection, let fullLabel = weight.fullInspectionLabel {
                await TimingBench.measureAsync(fullLabel, repetitions: 7) {
                    await player.nextTrack()
                    let inspected = await TimingBench.wait("inspeção \(weight.id)") {
                        player.streamInfo.isInspected && player.channelLabels.count == weight.channels
                    }
                    XCTAssertTrue(inspected)
                    XCTAssertEqual(player.streamInfo.sourceChannels, weight.channels)
                    XCTAssertEqual(player.streamInfo.sampleRate, weight.sampleRate, accuracy: 1)
                }
            } else {
                let inspected = await TimingBench.wait("inspeção \(weight.id)") {
                    player.streamInfo.isInspected && player.channelLabels.count == weight.channels
                }
                XCTAssertTrue(inspected)
                XCTAssertEqual(player.streamInfo.sourceChannels, weight.channels)
                XCTAssertEqual(player.streamInfo.sampleRate, weight.sampleRate, accuracy: 1)
            }
            stopPlayer(player)
        }
    }

    func testHeavyTrackSeekingAndScrubbing() async throws {
        let name96 = "seek-71-96k.caf"
        let name192 = "seek-71-192k.caf"
        let size96 = try SyntheticAudio.writeCAF(
            to: dir.appendingPathComponent(name96),
            layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C,
            sampleRate: 96_000,
            seconds: 25
        )
        let size192 = try SyntheticAudio.writeCAF(
            to: dir.appendingPathComponent(name192),
            layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C,
            sampleRate: 192_000,
            seconds: 12
        )
        let track96 = SyntheticAudio.makeTrack(id: "seek-96", filename: name96, size: size96, seconds: 25, channels: 8)
        let track192 = SyntheticAudio.makeTrack(id: "seek-192", filename: name192, size: size192, seconds: 12, channels: 8)

        let player = makePlayer()
        player.gaplessEnabled = false
        defer { stopPlayer(player) }

        await player.playInOrder(list: [track96])
        let ready96 = await TimingBench.wait("7.1 96 kHz pronta para seek") {
            player.streamInfo.isInspected && player.channelLabels.count == 8
        }
        XCTAssertTrue(ready96)

        TimingBench.measure("Pesada · seek início, meio e fim em 7.1 96 kHz", repetitions: 15) {
            player.seek(to: 0.5)
            player.seek(to: 12.5)
            player.seek(to: 24.0)
        }

        TimingBench.measure("Pesada · arrasto de 20 seeks em 7.1 96 kHz", repetitions: 15) {
            for step in 0..<20 {
                player.seek(to: Double(step) * 1.1)
            }
        }

        await player.playInOrder(list: [track192])
        let ready192 = await TimingBench.wait("7.1 192 kHz pronta para seek") {
            player.streamInfo.isInspected && player.channelLabels.count == 8
        }
        XCTAssertTrue(ready192)

        TimingBench.measure("Pesada · arrasto de 20 seeks em 7.1 192 kHz", repetitions: 15) {
            for step in 0..<20 {
                player.seek(to: Double(step) * 0.55)
            }
        }
    }

    func testHeavy714PairReadAndSeekThroughput() throws {
        let baseURL = dir.appendingPathComponent("heavy-base-96k.caf")
        let heightsURL = dir.appendingPathComponent("heavy-alturas-96k.caf")
        _ = try SyntheticAudio.writeCAF(
            to: baseURL,
            layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 8,
            sampleRate: 96_000,
            seconds: 20
        )
        _ = try SyntheticAudio.writeCAF(
            to: heightsURL,
            layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4,
            sampleRate: 96_000,
            seconds: 20
        )

        try TimingBench.measure("Pesada 7.1.4 · abrir par 96 kHz (~92 MB)", repetitions: 15) {
            let reader = try Merged714Reader(base: baseURL, heights: heightsURL, chunk: Surround714Decoder.chunk)
            XCTAssertEqual(reader.sampleRate, 96_000, accuracy: 1)
        }

        let reader = try Merged714Reader(base: baseURL, heights: heightsURL, chunk: Surround714Decoder.chunk)
        let chunk = Int(Surround714Decoder.chunk)
        let blocksFor5Seconds = Int((96_000.0 * 5.0 / Double(chunk)).rounded(.up))
        var channels = Array(repeating: [Float](repeating: 0, count: chunk), count: 12)

        try TimingBench.measure("Pesada 7.1.4 · ler 5 s em blocos de 2048 quadros (96 kHz)", repetitions: 7) {
            reader.seek(to: 0)
            var totalRead = 0
            for _ in 0..<blocksFor5Seconds {
                let n = try reader.read(into: &channels)
                if n <= 0 { break }
                totalRead += n
            }
            XCTAssertEqual(totalRead, blocksFor5Seconds * chunk)
        }

        try TimingBench.measure("Pesada 7.1.4 · 20 seeks + leitura do 1º bloco (96 kHz)", repetitions: 15) {
            for step in 0..<20 {
                let frame = AVAudioFramePosition(Double(step) * 0.95 * 96_000)
                reader.seek(to: frame)
                XCTAssertGreaterThan(try reader.read(into: &channels), 0)
            }
        }
    }

    func testHeavyFileInspectionAndTagReaders() async throws {
        // 1) CAF 7.1 96 kHz (~77 MB)
        let url96 = dir.appendingPathComponent("inspect-71-96k.caf")
        _ = try SyntheticAudio.writeCAF(
            to: url96, layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C, sampleRate: 96_000, seconds: 25
        )
        await TimingBench.measureAsync("Pesada · MetadataExtractor em 7.1 96 kHz (~77 MB)", repetitions: 7) {
            let meta = await MetadataExtractor.extract(from: url96)
            XCTAssertEqual(meta.channelCount, 8)
        }
        try? FileManager.default.removeItem(at: url96)

        // 2) CAF 7.1 192 kHz (~74 MB)
        let url192 = dir.appendingPathComponent("inspect-71-192k.caf")
        _ = try SyntheticAudio.writeCAF(
            to: url192, layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C, sampleRate: 192_000, seconds: 12
        )
        await TimingBench.measureAsync("Pesada · formatSummary em 7.1 192 kHz (~74 MB)", repetitions: 7) {
            let summary = await MetadataExtractor.formatSummary(for: url192)
            XCTAssertEqual(summary.channels, 8)
        }
        try? FileManager.default.removeItem(at: url192)

        // 3) FLAC sintético de ~68 MB com capa frontal embutida de 4 MiB
        let coverBytes = 4 * 1024 * 1024
        let flacURL = dir.appendingPathComponent("heavy-cover.flac")
        try SyntheticAudio.writeHeavyFLAC(to: flacURL, coverBytes: coverBytes, audioPayloadBytes: 64 * 1024 * 1024)
        TimingBench.measure("Pesada · FLACTagReader completo (68 MB com capa de 4 MB)", repetitions: 10) {
            let tags = FLACTagReader.read(url: flacURL)
            XCTAssertEqual(tags?.title, "Faixa Pesada 7.1.4")
            XCTAssertEqual(tags?.picture?.count, coverBytes)
        }
        TimingBench.measure("Pesada · FLACTagReader só máscara de canais (pula capa de 4 MB)", repetitions: 15) {
            XCTAssertEqual(FLACTagReader.readChannelMask(url: flacURL), 0x063F)
        }
        try? FileManager.default.removeItem(at: flacURL)

        // 4) M4A Atmos sintético de ~66 MB com `moov` no fim e `udta` de 2 MiB
        let mp4URL = dir.appendingPathComponent("heavy-atmos.m4a")
        try SyntheticAudio.writeHeavyAtmosMP4(
            to: mp4URL,
            mdatPayloadBytes: 64 * 1024 * 1024,
            coverPaddingBytes: 2 * 1024 * 1024
        )
        await TimingBench.measureAsync("Pesada · MP4Dec3Reader Atmos em M4A 66 MB (moov no final)", repetitions: 15) {
            let payload = await MP4Dec3Reader.readLocal(url: mp4URL)
            let parsed = payload.flatMap(AudioFormatInspector.parseDec3)
            XCTAssertEqual(parsed?.isJOC, true)
            XCTAssertEqual(parsed?.complexity, 16)
        }
        try? FileManager.default.removeItem(at: mp4URL)
    }
}
