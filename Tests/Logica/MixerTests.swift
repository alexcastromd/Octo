import Foundation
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

    func testSoftLimitPreservesKneeApproximatesTanhAndBoundsExtremes() {
        // Todos <= 0.8: saída rápida via vDSP_maxmgv preserva exatamente as amostras.
        var belowKnee: [Float] = [-0.8, -0.5, -0.1, 0.0, 0.25, 0.7999, 0.8]
        let belowExpected = belowKnee
        belowKnee.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.softLimit(buf.baseAddress!, stride: 1, frames: buf.count)
        }
        XCTAssertEqual(belowKnee, belowExpected)

        // Contíguo com amostras abaixo, dentro do joelho e extremas.
        var contiguous: [Float] = [
            -0.8, 0.0, 0.75, 0.8,
            0.85, 0.95, 1.0, 1.2, -1.1, 1.4, 5.0, -5.0,
            Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude,
            .infinity, -.infinity
        ]
        let original = contiguous
        contiguous.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.softLimit(buf.baseAddress!, stride: 1, frames: buf.count)
        }

        // Abaixo/no joelho: inalterado.
        for i in 0..<4 {
            XCTAssertEqual(contiguous[i], original[i])
        }
        // Acima do joelho: próximo de knee + room * tanh((|x| - knee) / room) e limitado a 1.0.
        let knee: Float = 0.8
        let room: Float = 1 - knee
        for i in 4..<12 {
            let x = original[i]
            let ref = (x < 0 ? -1 : 1) * (knee + room * tanh((abs(x) - knee) / room))
            XCTAssertEqual(contiguous[i], ref, accuracy: 0.006, "Aproximação divergente para x=\(x)")
            XCTAssertLessThanOrEqual(abs(contiguous[i]), 1.0)
        }
        // Extremos positivos/negativos e infinito: sem NaN e exatamente em +-1.0.
        XCTAssertEqual(contiguous[12], 1.0)
        XCTAssertEqual(contiguous[13], -1.0)
        XCTAssertEqual(contiguous[14], 1.0)
        XCTAssertEqual(contiguous[15], -1.0)
        for sample in contiguous {
            XCTAssertFalse(sample.isNaN)
            XCTAssertTrue(sample.isFinite)
            XCTAssertLessThanOrEqual(abs(sample), 1.0)
        }

        // Intercalado (stride: 2): canal 0 <= 0.8 não é alterado mesmo com canal 1 > 0.8;
        // limitar canal 1 não afeta o canal 0.
        var interleaved: [Float] = [0.6, 1.5, -0.8, -2.0, 0.4, 0.95]
        interleaved.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            ChannelMuteState.softLimit(base, stride: 2, frames: 3)
            XCTAssertEqual(base[0], 0.6)
            XCTAssertEqual(base[2], -0.8)
            XCTAssertEqual(base[4], 0.4)
            XCTAssertEqual(base[1], 1.5)

            ChannelMuteState.softLimit(base + 1, stride: 2, frames: 3)
        }
        XCTAssertEqual(interleaved[0], 0.6)
        XCTAssertEqual(interleaved[2], -0.8)
        XCTAssertEqual(interleaved[4], 0.4)
        XCTAssertLessThanOrEqual(abs(interleaved[1]), 1.0)
        XCTAssertLessThanOrEqual(abs(interleaved[3]), 1.0)
        XCTAssertLessThanOrEqual(abs(interleaved[5]), 1.0)
        XCTAssertGreaterThan(interleaved[5], 0.8)

        // Buffer vazio (frames == 0) não falha.
        var single: [Float] = [2.0]
        single.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.softLimit(buf.baseAddress!, stride: 1, frames: 0)
        }
        XCTAssertEqual(single[0], 2.0)
    }

    func testHasPendingRampBoundedAndTapContextTransitions() {
        let applied = UnsafeMutablePointer<Float>.allocate(capacity: ChannelMuteState.maxChannels)
        applied.initialize(repeating: 1, count: ChannelMuteState.maxChannels)
        defer { applied.deallocate() }

        XCTAssertFalse(ChannelMuteState.hasPendingRamp(applied: applied, count: 6))

        // Canal 5 fora de 1.0 não conta quando apenas 2 canais estão ativos.
        applied[5] = 0
        XCTAssertFalse(ChannelMuteState.hasPendingRamp(applied: applied, count: 0))
        XCTAssertFalse(ChannelMuteState.hasPendingRamp(applied: applied, count: -1))
        XCTAssertFalse(ChannelMuteState.hasPendingRamp(applied: applied, count: 2))
        XCTAssertTrue(ChannelMuteState.hasPendingRamp(applied: applied, count: 6))
        XCTAssertTrue(ChannelMuteState.hasPendingRamp(applied: applied, count: ChannelMuteState.maxChannels + 10))

        // TapContext sem primeOnPrepare inicia sempre em 1.0 sem rampa pendente.
        let state = ChannelMuteState()
        state.mask = UInt32(1) << 1
        let unprimed = ChannelMixerTap.TapContext(state: state, primeOnPrepare: false)
        unprimed.resetAppliedForPrepare(channelCount: 6, sampleRate: 96_000)
        XCTAssertFalse(unprimed.hasPendingRamp)
        XCTAssertEqual(unprimed.applied[1], 1.0)
        XCTAssertEqual(unprimed.rampTarget[1], 1.0)
        XCTAssertEqual(unprimed.rampRemaining[1], 0)
        XCTAssertEqual(unprimed.rampFrames, 1152)

        // TapContext com primeOnPrepare = true marca rampa pendente se canal ativo estiver mudo.
        let primed = ChannelMixerTap.TapContext(state: state, primeOnPrepare: true)
        primed.resetAppliedForPrepare(channelCount: 6)
        XCTAssertTrue(primed.hasPendingRamp)
        XCTAssertEqual(primed.applied[1], 0.0)
        XCTAssertEqual(primed.rampTarget[1], 0.0)
        XCTAssertEqual(primed.rampRemaining[1], 0)

        // Com channelCount == 0, não marca rampa pendente mesmo com primeOnPrepare = true.
        primed.resetAppliedForPrepare(channelCount: 0)
        XCTAssertFalse(primed.hasPendingRamp)

        // Quando canal mudo está fora dos canais ativos (ch 5 em estéreo), não marca rampa pendente.
        state.mask = UInt32(1) << 5
        primed.resetAppliedForPrepare(channelCount: 2)
        XCTAssertFalse(primed.hasPendingRamp)

        // Ao desmutar e concluir a rampa de volta para 1.0, hasPendingRamp volta para false.
        state.mask = UInt32(1) << 1
        primed.resetAppliedForPrepare(channelCount: 4)
        XCTAssertTrue(primed.hasPendingRamp)
        var samples = [Float](repeating: 0.5, count: 16)
        samples.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.applyGain(
                applied: primed.applied,
                rampRemaining: primed.rampRemaining,
                rampTarget: primed.rampTarget,
                rampFrames: buf.count,
                channel: 1,
                target: 1.0,
                samples: buf.baseAddress!,
                stride: 1,
                frames: buf.count
            )
        }
        primed.refreshPendingRamp()
        XCTAssertFalse(primed.hasPendingRamp)
        XCTAssertEqual(primed.rampRemaining[1], 0)
        XCTAssertEqual(primed.rampTarget[1], 1.0)
    }

    func testReadLevelsFillsCallerBufferAndClampsCount() {
        let state = ChannelMuteState()
        let firstBatch: [Float] = [0.1, 0.25, 0.5, 0.75]
        firstBatch.withUnsafeBufferPointer { buf in
            state.tryPublishLevels(buf.baseAddress!, count: buf.count)
        }

        var scratch: [Float] = []
        state.readLevels(into: &scratch, count: 4)
        XCTAssertEqual(scratch, firstBatch)
        XCTAssertEqual(state.readLevels(count: 4), firstBatch)

        // Reutiliza o mesmo buffer scratch numa nova leitura.
        let secondBatch: [Float] = [0.9, 0.4, 0.2, 0.05]
        secondBatch.withUnsafeBufferPointer { buf in
            state.tryPublishLevels(buf.baseAddress!, count: buf.count)
        }
        state.readLevels(into: &scratch, count: 4)
        XCTAssertEqual(scratch, secondBatch)

        // Limites: count <= 0 esvazia; count > maxChannels limita a maxChannels.
        state.readLevels(into: &scratch, count: 0)
        XCTAssertTrue(scratch.isEmpty)
        state.readLevels(into: &scratch, count: -5)
        XCTAssertTrue(scratch.isEmpty)
        XCTAssertTrue(state.readLevels(count: 0).isEmpty)

        state.readLevels(into: &scratch, count: ChannelMuteState.maxChannels + 12)
        XCTAssertEqual(scratch.count, ChannelMuteState.maxChannels)
        XCTAssertEqual(scratch[0], 0.9, accuracy: 0.0001)
        XCTAssertEqual(scratch[ChannelMuteState.maxChannels - 1], 0.0, accuracy: 0.0001)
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
}
