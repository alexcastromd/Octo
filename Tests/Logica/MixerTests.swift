import XCTest
@testable import Octo

/// Mixer por canal: regras (mudo, solo, lembrar) e a conta aplicada nas amostras.
final class MixerTests: XCTestCase {
    private let surround51 = ["L", "R", "C", "LFE", "Ls", "Rs"]

    // MARK: - Regras

    func testSoloIsolatesChannelAndSecondSoloUndoes() {
        var mix = ChannelMix()
        XCTAssertTrue(mix.solo(2, totalChannels: 6))
        XCTAssertEqual(mix.muted, [0, 1, 3, 4, 5])
        XCTAssertTrue(mix.solo(2, totalChannels: 6))
        XCTAssertEqual(mix, ChannelMix())
        XCTAssertFalse(mix.solo(0, totalChannels: 1), "solo em mono não faz nada")
    }

    func testGainIsClampedAndFullVolumeIsNotStored() {
        var mix = ChannelMix()
        XCTAssertEqual(mix.setGain(-1, channel: 1), 0)
        XCTAssertEqual(mix.setGain(1.5, channel: 1), 1)
        XCTAssertEqual(mix.gains, [:])
    }

    func testRememberedMixFollowsChannelNameNotPosition() {
        var mix = ChannelMix()
        mix.toggleMute(2) // C em L R C LFE Ls Rs
        mix.remember(labels: surround51)
        mix.clearForNewTrack(keepingPreset: true)
        // E-AC-3: L C R Ls Rs LFE, o C agora é o canal 1.
        XCTAssertTrue(mix.applyRemembered(to: ["L", "C", "R", "Ls", "Rs", "LFE"]))
        XCTAssertEqual(mix.muted, [1])
    }

    func testRememberedSoloSurvivesTrackWithoutThatChannel() {
        var mix = ChannelMix()
        mix.solo(3, totalChannels: 6) // LFE
        mix.remember(labels: surround51)
        mix.clearForNewTrack(keepingPreset: true)
        XCTAssertFalse(mix.applyRemembered(to: ["L", "R"]))
        XCTAssertTrue(mix.muted.isEmpty, "a faixa estéreo não pode ficar muda")
        XCTAssertTrue(mix.applyRemembered(to: surround51))
        XCTAssertEqual(mix.soloChannel, 3)
    }

    // MARK: - Amostras

    private static let rampFrames = 576 // 12 ms a 48 kHz

    /// Aplica o ganho em blocos seguidos, como o iOS chama o tap, e devolve todas as amostras.
    private func process(
        from initial: Float,
        targets: [Float],
        input: Float = 1,
        block: Int = 64,
        stride: Int = 1,
        channel: Int = 0,
        limit: Bool = false
    ) -> [Float] {
        let n = ChannelMuteState.maxChannels
        let applied = UnsafeMutablePointer<Float>.allocate(capacity: n)
        let remaining = UnsafeMutablePointer<Int>.allocate(capacity: n)
        let rampTarget = UnsafeMutablePointer<Float>.allocate(capacity: n)
        applied.initialize(repeating: initial, count: n)
        remaining.initialize(repeating: 0, count: n)
        rampTarget.initialize(repeating: initial, count: n)
        defer { applied.deallocate(); remaining.deallocate(); rampTarget.deallocate() }

        var output: [Float] = []
        for target in targets {
            var samples = [Float](repeating: input, count: block * stride)
            samples.withUnsafeMutableBufferPointer { buf in
                let base = buf.baseAddress! + channel
                let needsLimit = limit && ChannelMuteState.shouldSoftLimit(applied: applied[channel], target: target)
                ChannelMuteState.applyGain(
                    applied: applied, rampRemaining: remaining, rampTarget: rampTarget,
                    rampFrames: Self.rampFrames, channel: channel, target: target,
                    samples: base, stride: stride, frames: block
                )
                if needsLimit { ChannelMuteState.softLimit(base, stride: stride, frames: block) }
            }
            output += samples
        }
        return output
    }

    private func largestJump(_ samples: [Float]) -> Float {
        zip(samples, samples.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }

    func testRampDurationIgnoresInvalidSampleRate() {
        XCTAssertEqual(ChannelMuteState.rampFrames(sampleRate: 48_000), Self.rampFrames)
        XCTAssertEqual(ChannelMuteState.rampFrames(sampleRate: 0), Self.rampFrames)
        XCTAssertEqual(ChannelMuteState.rampFrames(sampleRate: .nan), Self.rampFrames)
    }

    /// Um salto entre amostras vira estalo no fone, inclusive ao inverter no meio da rampa.
    func testUnmuteAndMidRampReversalHaveNoClicks() {
        let step = 1 / Float(Self.rampFrames)
        let unmute = process(from: 0, targets: Array(repeating: 1, count: 10))
        XCTAssertEqual(unmute.first ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(unmute.last ?? -1, 1, accuracy: 0.001)
        XCTAssertLessThanOrEqual(largestJump(unmute), step * 1.1)

        let reversal = process(from: 0, targets: [1, 1] + Array(repeating: 0, count: 10))
        XCTAssertEqual(reversal.last ?? -1, 0, accuracy: 0.001)
        XCTAssertLessThanOrEqual(largestJump(reversal), step * 1.1)
    }

    func testLongBufferReachesTargetAfterRamp() {
        for target: Float in [0, 0.5, 1] {
            let out = process(from: target == 1 ? 0 : 1, targets: [target], block: 4096)
            XCTAssertEqual(out[Self.rampFrames], target, accuracy: 0.001)
            XCTAssertEqual(out[4095], target, accuracy: 0.001)
        }
    }

    func testInterleavedGainOnlyTouchesItsChannel() {
        let out = process(from: 1, targets: [0], block: 1024, stride: 2, channel: 1)
        XCTAssertEqual(out[1023 * 2], 1)
        XCTAssertEqual(out[1023 * 2 + 1], 0, accuracy: 0.001)
    }

    func testTurningBoostOffNeverClips() {
        let blocks = [Float](repeating: 1, count: 10)
        let raw = process(from: 2, targets: blocks, input: 0.9)
        XCTAssertGreaterThan(raw.max() ?? 0, 1, "sem o limitador, a descida estouraria")
        let limited = process(from: 2, targets: blocks, input: 0.9, limit: true)
        XCTAssertLessThanOrEqual(limited.map(abs).max() ?? 2, 1)
    }

    func testSoftLimitMatchesTanhCurveAndBoundsAcrossStrides() {
        let values: [Float] = [0, 0.5, -0.5, 0.8, -0.8, 0.85, -0.85, 1.0, -1.0, 1.2, -1.2, 1.5, -1.5, 2.0, -2.0, 4.0, -4.0, 10.0, -10.0]
        // Comprimentos não múltiplos de 4 exercitam tanto o laço SIMD4 quanto a cauda escalar.
        for length in [13, 515] {
            var samples = (0..<length).map { values[$0 % values.count] }
            let original = samples
            samples.withUnsafeMutableBufferPointer { buf in
                ChannelMuteState.softLimit(buf.baseAddress!, stride: 1, frames: length)
            }
            for i in 0..<length {
                let x = original[i]
                let a = abs(x)
                let expected: Float = a <= 0.8 ? x : (x < 0 ? -1 : 1) * (0.8 + 0.2 * tanh((a - 0.8) / 0.2))
                XCTAssertEqual(samples[i], expected, accuracy: 0.0001, "divergência em i=\(i), x=\(x)")
                XCTAssertLessThanOrEqual(abs(samples[i]), 1.0)
            }
        }

        // Monotonicidade em rampa crescente de 0 até 4.
        var ramp = (0...400).map { Float($0) * 0.01 }
        ramp.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.softLimit(buf.baseAddress!, stride: 1, frames: buf.count)
        }
        for i in 1..<ramp.count {
            XCTAssertGreaterThanOrEqual(ramp[i], ramp[i - 1])
            XCTAssertLessThanOrEqual(ramp[i], 1.0)
        }

        // Intercalado (stride = 4): só altera o canal selecionado.
        let frames = 9
        var interleaved = [Float](repeating: 1.5, count: frames * 4)
        interleaved.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.softLimit(buf.baseAddress! + 1, stride: 4, frames: frames)
        }
        let expectedLimited: Float = 0.8 + 0.2 * tanh((1.5 - 0.8) / 0.2)
        for f in 0..<frames {
            XCTAssertEqual(interleaved[f * 4 + 0], 1.5)
            XCTAssertEqual(interleaved[f * 4 + 1], expectedLimited, accuracy: 0.0001)
            XCTAssertEqual(interleaved[f * 4 + 2], 1.5)
            XCTAssertEqual(interleaved[f * 4 + 3], 1.5)
        }
    }

    // MARK: - Stems

    func testStemsManifestWithRepeatedTrackFallsBack() throws {
        func group(_ name: String, _ track: Int) -> StemsManifest.Group {
            .init(nome: name, stems: [.init(id: name, nome: name, faixa: track, db: nil)])
        }
        let good = StemsManifest(versao: 1, grupos: [group("Voz", 1), group("Baixo", 0)], descartados: nil)
        let bad = StemsManifest(versao: 1, grupos: [group("Voz", 0), group("Bateria", 0)], descartados: nil)
        func text(_ manifest: StemsManifest) throws -> String {
            StemsManifest.prefix + String(decoding: try JSONEncoder().encode(manifest), as: UTF8.self)
        }
        XCTAssertEqual(StemsManifest.load(fromMetadataTexts: [try text(good)], audioTrackCount: 2), good)
        XCTAssertEqual(
            StemsManifest.load(fromMetadataTexts: [try text(bad)], audioTrackCount: 2),
            StemsManifest.fallback(audioTrackCount: 2)
        )
    }

    func testLeavingStemSoloKeepsGroupsThatWereOff() {
        var mix = StemsMix(muted: ["Bateria", "Baixo"], solo: "Voz principal")
        mix.toggle("Guitarras")
        XCTAssertNil(mix.solo)
        XCTAssertEqual(mix.muted, ["Bateria", "Baixo"])
        mix.toggle("Bateria")
        XCTAssertEqual(mix.muted, ["Baixo"])
    }

    func testStemTogglesAndSummary() {
        func stem(_ name: String, _ track: Int) -> StemsManifest.Stem {
            .init(id: name, nome: name, faixa: track, db: nil)
        }
        let drums = StemsManifest.Group(nome: "Bateria", stems: [stem("Bumbo", 0), stem("Caixa", 1), stem("Tons", 2)])
        var mix = StemsMix()
        XCTAssertNil(mix.summary(for: drums))

        mix.toggleStem(drums.stems[0], in: drums)
        XCTAssertFalse(mix.isStemOn(drums.stems[0], in: drums))
        XCTAssertEqual(mix.summary(for: drums), "Sem Bumbo")
        mix.toggleStem(drums.stems[1], in: drums)
        mix.groupGains = ["Bateria": 0.5]
        XCTAssertEqual(mix.summary(for: drums), "50% · 1 de 3 ligados")
        mix.groupGains = [:]

        mix.solo = "Bateria"
        mix.toggleStem(drums.stems[2], in: drums)
        XCTAssertEqual(mix, StemsMix(muted: ["Bateria"]), "sem nenhum stem, o grupo fica desligado")

        mix.toggleStem(drums.stems[1], in: drums)
        XCTAssertEqual(drums.stems.map { mix.isStemOn($0, in: drums) }, [false, true, false], "volta só o que foi ligado")
        mix.toggleStem(drums.stems[0], in: drums)
        mix.toggleStem(drums.stems[2], in: drums)
        XCTAssertEqual(mix, StemsMix(), "tudo ligado = como veio")

        mix.stemGains = ["Bumbo": 0.18]
        XCTAssertEqual(mix.summary(for: drums), "Bumbo 18%")
        mix.setStemGain(0.5, for: drums.stems[1], in: drums)
        XCTAssertEqual(mix.summary(for: drums), "Volume alterado")

        mix = StemsMix(muted: ["Bateria"])
        mix.setStemGain(0.5, for: drums.stems[1], in: drums)
        XCTAssertEqual(drums.stems.map { mix.isStemOn($0, in: drums) }, [false, true, false], "escolher volume liga o stem")
        XCTAssertEqual(mix.summary(for: drums), "1 de 3 ligados · Caixa 50%")
        mix.toggleStem(drums.stems[0], in: drums)
        mix.toggleStem(drums.stems[1], in: drums)
        XCTAssertFalse(mix.isStemOn(drums.stems[1], in: drums))
        mix.toggleStem(drums.stems[1], in: drums)
        XCTAssertEqual(mix.stemGains["Caixa"], 0.5, "religar volta no volume que tinha")
        mix.setStemGain(0, for: drums.stems[1], in: drums)
        XCTAssertFalse(mix.isStemOn(drums.stems[1], in: drums), "volume zero = desligado")
        mix.setStemGain(0, for: drums.stems[0], in: drums)
        XCTAssertEqual(mix, StemsMix(muted: ["Bateria"]), "o último em zero desliga o grupo")
        mix.toggleStem(drums.stems[0], in: drums)
        mix.setStemGain(0.3, for: drums.stems[2], in: drums)
        mix.toggleStem(drums.stems[2], in: drums)
        mix.toggleStem(drums.stems[2], in: drums)
        XCTAssertEqual(mix.level(of: drums.stems[2], in: drums), 0.3)

        let voice = StemsManifest.Group(nome: "Voz", stems: [stem("Voz", 3)])
        mix = StemsMix(solo: "Voz", groupGains: ["Voz": 0.5], stemGains: ["Voz": 0.5])
        XCTAssertEqual(mix.volume(of: voice.stems[0], in: voice), 0.25)
        XCTAssertEqual(mix.volume(of: drums.stems[0], in: drums), 0, "em solo, os outros grupos ficam mudos")
        mix.groupGains = [:]
        XCTAssertEqual(mix.summary(for: voice), "50%", "grupo de um stem só não repete o nome")

        mix = StemsMix(solo: "Bateria", groupGains: ["Voz": 0.5], stemGains: ["Voz": 0.5])
        XCTAssertEqual(mix.level(of: voice.stems[0], in: voice), 0.25, "volume antigo do grupo aparece na linha")
        mix.setStemGain(0.8, for: voice.stems[0], in: voice)
        XCTAssertEqual(mix, StemsMix(stemGains: ["Voz": 0.8]), "dar volume a um grupo mudo sai do 'só ele'")

        let old = Data(#"{"muted":["Baixo"],"groupGains":{},"stemGains":{"Bumbo":0.5}}"#.utf8)
        XCTAssertEqual(try? JSONDecoder().decode(StemsMix.self, from: old),
                       StemsMix(muted: ["Baixo"], stemGains: ["Bumbo": 0.5]), "mistura de versão anterior continua abrindo")
    }
}
