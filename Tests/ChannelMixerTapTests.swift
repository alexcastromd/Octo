import Foundation
import XCTest
@testable import Octo

final class ChannelMixerTapTests: XCTestCase {
    private var savedKeepMixer: Any?
    private var savedGapless: Any?
    private var savedBoost: Any?

    override func setUp() {
        super.setUp()
        savedKeepMixer = UserDefaults.standard.object(forKey: "keepMixerBetweenTracks")
        savedGapless = UserDefaults.standard.object(forKey: AudioPlayerManager.gaplessKey)
        savedBoost = UserDefaults.standard.object(forKey: "volumeBoostDB")
    }

    override func tearDown() {
        if let savedKeepMixer {
            UserDefaults.standard.set(savedKeepMixer, forKey: "keepMixerBetweenTracks")
        } else {
            UserDefaults.standard.removeObject(forKey: "keepMixerBetweenTracks")
        }
        if let savedGapless {
            UserDefaults.standard.set(savedGapless, forKey: AudioPlayerManager.gaplessKey)
        } else {
            UserDefaults.standard.removeObject(forKey: AudioPlayerManager.gaplessKey)
        }
        if let savedBoost {
            UserDefaults.standard.set(savedBoost, forKey: "volumeBoostDB")
        } else {
            UserDefaults.standard.removeObject(forKey: "volumeBoostDB")
        }
        super.tearDown()
    }

    // MARK: - Ramp-aware soft limiting

    func testShouldSoftLimitChecksAppliedAndTarget() {
        XCTAssertTrue(ChannelMuteState.shouldSoftLimit(applied: 2.0, target: 1.0))
        XCTAssertTrue(ChannelMuteState.shouldSoftLimit(applied: 1.0, target: 2.0))
        XCTAssertTrue(ChannelMuteState.shouldSoftLimit(applied: 2.0, target: 0.0))
        XCTAssertFalse(ChannelMuteState.shouldSoftLimit(applied: 1.0, target: 1.0))
        XCTAssertFalse(ChannelMuteState.shouldSoftLimit(applied: 0.5, target: 1.0))
        XCTAssertFalse(ChannelMuteState.shouldSoftLimit(applied: 1.001, target: 1.001))
    }

    private func makeRampState(initialApplied: Float = 1) -> (
        applied: UnsafeMutablePointer<Float>,
        rampRemaining: UnsafeMutablePointer<Int>,
        rampTarget: UnsafeMutablePointer<Float>
    ) {
        let n = ChannelMuteState.maxChannels
        let applied = UnsafeMutablePointer<Float>.allocate(capacity: n)
        applied.initialize(repeating: initialApplied, count: n)
        let rampRemaining = UnsafeMutablePointer<Int>.allocate(capacity: n)
        rampRemaining.initialize(repeating: 0, count: n)
        let rampTarget = UnsafeMutablePointer<Float>.allocate(capacity: n)
        rampTarget.initialize(repeating: initialApplied, count: n)
        return (applied, rampRemaining, rampTarget)
    }

    private func deallocateRampState(
        _ state: (
            applied: UnsafeMutablePointer<Float>,
            rampRemaining: UnsafeMutablePointer<Int>,
            rampTarget: UnsafeMutablePointer<Float>
        )
    ) {
        state.applied.deallocate()
        state.rampRemaining.deallocate()
        state.rampTarget.deallocate()
    }

    func testBoostRampDownLimitsNonInterleavedBufferWithoutClipping() {
        let rampState = makeRampState()
        defer { deallocateRampState(rampState) }

        rampState.applied[0] = 2.0 // +6 dB boost ativo antes de desligar
        rampState.rampTarget[0] = 2.0
        let target: Float = 1.0
        var samples = [Float](repeating: 0.9, count: 64)

        let needsLimit = ChannelMuteState.shouldSoftLimit(applied: rampState.applied[0], target: target)
        XCTAssertTrue(needsLimit)

        samples.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.applyGain(
                applied: rampState.applied,
                rampRemaining: rampState.rampRemaining,
                rampTarget: rampState.rampTarget,
                rampFrames: buf.count,
                channel: 0,
                target: target,
                samples: buf.baseAddress!,
                stride: 1,
                frames: buf.count
            )
            XCTAssertGreaterThan(buf[0], 1.0, "Sem limitador o início da rampa de descida cliparia acima de 1.0")
            if needsLimit {
                ChannelMuteState.softLimit(buf.baseAddress!, stride: 1, frames: buf.count)
            }
        }

        XCTAssertEqual(rampState.applied[0], 1.0, accuracy: 0.0001)
        XCTAssertEqual(rampState.rampRemaining[0], 0)
        for sample in samples {
            XCTAssertLessThanOrEqual(abs(sample), 1.0)
        }
    }

    func testBoostRampDownLimitsInterleavedPerChannel() {
        let rampState = makeRampState()
        defer { deallocateRampState(rampState) }

        // Canal 0: rampa de descida de +6 dB (2.0 -> 1.0); Canal 1: ganho estável em 0.5.
        rampState.applied[0] = 2.0
        rampState.rampTarget[0] = 2.0
        rampState.applied[1] = 0.5
        rampState.rampTarget[1] = 0.5
        let targets: [Float] = [1.0, 0.5]
        let frames = 32
        let chCount = 2
        var interleaved = [Float](repeating: 0.9, count: frames * chCount)

        interleaved.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            for ch in 0..<chCount {
                let target = targets[ch]
                let needsLimit = ChannelMuteState.shouldSoftLimit(applied: rampState.applied[ch], target: target)
                XCTAssertEqual(needsLimit, ch == 0)
                ChannelMuteState.applyGain(
                    applied: rampState.applied,
                    rampRemaining: rampState.rampRemaining,
                    rampTarget: rampState.rampTarget,
                    rampFrames: frames,
                    channel: ch,
                    target: target,
                    samples: base + ch,
                    stride: chCount,
                    frames: frames
                )
                if needsLimit {
                    ChannelMuteState.softLimit(base + ch, stride: chCount, frames: frames)
                }
            }
        }

        for frame in 0..<frames {
            XCTAssertLessThanOrEqual(abs(interleaved[frame * chCount]), 1.0)
            XCTAssertEqual(interleaved[frame * chCount + 1], 0.45, accuracy: 0.0001)
        }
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

    // MARK: - Pending ramp tracking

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

    // MARK: - readLevels buffer reuse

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

    // MARK: - Fixed-duration sample gain ramp

    func testRampFramesUses12msAndFallsBackForInvalidSampleRate() {
        XCTAssertEqual(ChannelMuteState.rampFrames(sampleRate: 48_000), 576)
        XCTAssertEqual(ChannelMuteState.rampFrames(sampleRate: 44_100), 529)
        XCTAssertEqual(ChannelMuteState.rampFrames(sampleRate: 96_000), 1152)
        XCTAssertEqual(ChannelMuteState.rampFrames(sampleRate: 1), 1)

        // Fallback para 48 kHz (576 frames) quando a taxa de amostragem é inválida.
        XCTAssertEqual(ChannelMuteState.rampFrames(sampleRate: 0), 576)
        XCTAssertEqual(ChannelMuteState.rampFrames(sampleRate: -48_000), 576)
        XCTAssertEqual(ChannelMuteState.rampFrames(sampleRate: .nan), 576)
        XCTAssertEqual(ChannelMuteState.rampFrames(sampleRate: .infinity), 576)
    }

    func testShortBuffersDistributeRampAcrossMultipleCallbacksAndKeepPendingRamp() {
        let rampState = makeRampState()
        defer { deallocateRampState(rampState) }

        let rampFrames = ChannelMuteState.rampFrames(sampleRate: 48_000) // 576 frames
        let blockSize = 64
        let totalBlocks = rampFrames / blockSize // 9 blocos de 64 frames

        // Canal 0 estava mudo (0.0) e desmuta para 1.0.
        rampState.applied[0] = 0.0
        rampState.rampTarget[0] = 0.0

        var previousLastSample: Float = -1
        for block in 0..<totalBlocks {
            XCTAssertTrue(
                ChannelMuteState.hasPendingRamp(applied: rampState.applied),
                "hasPendingRamp deve continuar verdadeiro enquanto o canal está em ganho intermediário (bloco \(block))"
            )

            var samples = [Float](repeating: 1.0, count: blockSize)
            samples.withUnsafeMutableBufferPointer { buf in
                ChannelMuteState.applyGain(
                    applied: rampState.applied,
                    rampRemaining: rampState.rampRemaining,
                    rampTarget: rampState.rampTarget,
                    rampFrames: rampFrames,
                    channel: 0,
                    target: 1.0,
                    samples: buf.baseAddress!,
                    stride: 1,
                    frames: blockSize
                )
            }

            let expectedStart = Float(block * blockSize) / Float(rampFrames)
            let expectedLast = Float((block + 1) * blockSize - 1) / Float(rampFrames)
            XCTAssertEqual(samples[0], expectedStart, accuracy: 0.0002)
            XCTAssertEqual(samples[blockSize - 1], expectedLast, accuracy: 0.0002)

            if block > 0 {
                let expectedStep = 1.0 / Float(rampFrames)
                XCTAssertEqual(samples[0] - previousLastSample, expectedStep, accuracy: 0.0002)
            }
            previousLastSample = samples[blockSize - 1]

            let expectedRemaining = rampFrames - (block + 1) * blockSize
            XCTAssertEqual(rampState.rampRemaining[0], expectedRemaining)
            let expectedApplied = expectedRemaining == 0 ? 1.0 : Float((block + 1) * blockSize) / Float(rampFrames)
            XCTAssertEqual(rampState.applied[0], expectedApplied, accuracy: 0.0002)
        }

        XCTAssertEqual(rampState.applied[0], 1.0)
        XCTAssertEqual(rampState.rampRemaining[0], 0)
        XCTAssertFalse(ChannelMuteState.hasPendingRamp(applied: rampState.applied))

        // Callback seguinte já aplica ganho estável (1.0).
        var steady = [Float](repeating: 0.75, count: blockSize)
        steady.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.applyGain(
                applied: rampState.applied,
                rampRemaining: rampState.rampRemaining,
                rampTarget: rampState.rampTarget,
                rampFrames: rampFrames,
                channel: 0,
                target: 1.0,
                samples: buf.baseAddress!,
                stride: 1,
                frames: blockSize
            )
        }
        XCTAssertEqual(steady[0], 0.75, accuracy: 0.0001)
        XCTAssertEqual(steady[blockSize - 1], 0.75, accuracy: 0.0001)
    }

    func testLongBufferCompletesRampAtExactSampleAndAppliesSteadyTail() {
        let rampFrames = ChannelMuteState.rampFrames(sampleRate: 48_000) // 576
        let totalFrames = 4096

        // Testa os 3 caminhos de ganho estável na cauda: target = 1.0 (bypass), 0.0 (vclr) e 0.5 (vsmul).
        for (initial, target) in [(Float(0.0), Float(1.0)), (Float(1.0), Float(0.0)), (Float(1.0), Float(0.5))] {
            let rampState = makeRampState(initialApplied: initial)
            defer { deallocateRampState(rampState) }

            var samples = [Float](repeating: 1.0, count: totalFrames)
            samples.withUnsafeMutableBufferPointer { buf in
                ChannelMuteState.applyGain(
                    applied: rampState.applied,
                    rampRemaining: rampState.rampRemaining,
                    rampTarget: rampState.rampTarget,
                    rampFrames: rampFrames,
                    channel: 0,
                    target: target,
                    samples: buf.baseAddress!,
                    stride: 1,
                    frames: totalFrames
                )
            }

            XCTAssertEqual(rampState.applied[0], target)
            XCTAssertEqual(rampState.rampRemaining[0], 0)

            let step = (target - initial) / Float(rampFrames)
            XCTAssertEqual(samples[0], initial, accuracy: 0.0001)
            XCTAssertEqual(samples[rampFrames - 1], initial + step * Float(rampFrames - 1), accuracy: 0.0005)
            // Cauda [576..<4096] deve estar exatamente no ganho alvo.
            XCTAssertEqual(samples[rampFrames], target, accuracy: 0.0001)
            XCTAssertEqual(samples[totalFrames - 1], target, accuracy: 0.0001)
        }
    }

    func testMidRampTargetReversalContinuesWithoutDiscontinuity() {
        let rampState = makeRampState(initialApplied: 0.0)
        defer { deallocateRampState(rampState) }

        let rampFrames = 576
        let blockSize = 64

        // Bloco 1: inicia rampa de 0.0 para 1.0.
        var firstBlock = [Float](repeating: 1.0, count: blockSize)
        firstBlock.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.applyGain(
                applied: rampState.applied,
                rampRemaining: rampState.rampRemaining,
                rampTarget: rampState.rampTarget,
                rampFrames: rampFrames,
                channel: 0,
                target: 1.0,
                samples: buf.baseAddress!,
                stride: 1,
                frames: blockSize
            )
        }
        let midGain = rampState.applied[0]
        XCTAssertEqual(midGain, Float(blockSize) / Float(rampFrames), accuracy: 0.0002)
        XCTAssertEqual(rampState.rampRemaining[0], rampFrames - blockSize)

        // Bloco 2: inverte o alvo para 0.0 no meio da rampa.
        var secondBlock = [Float](repeating: 1.0, count: blockSize)
        secondBlock.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.applyGain(
                applied: rampState.applied,
                rampRemaining: rampState.rampRemaining,
                rampTarget: rampState.rampTarget,
                rampFrames: rampFrames,
                channel: 0,
                target: 0.0,
                samples: buf.baseAddress!,
                stride: 1,
                frames: blockSize
            )
        }

        // Deve partir exatamente de `midGain` (sem salto) e reiniciar `rampRemaining` com `rampFrames`.
        XCTAssertEqual(secondBlock[0], midGain, accuracy: 0.0002)
        XCTAssertLessThan(secondBlock[blockSize - 1], secondBlock[0])
        XCTAssertEqual(rampState.rampTarget[0], 0.0)
        XCTAssertEqual(rampState.rampRemaining[0], rampFrames - blockSize)

        // Bloco longo conclui a descida até 0.0 e zera a cauda.
        var finishBlock = [Float](repeating: 1.0, count: 1024)
        finishBlock.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.applyGain(
                applied: rampState.applied,
                rampRemaining: rampState.rampRemaining,
                rampTarget: rampState.rampTarget,
                rampFrames: rampFrames,
                channel: 0,
                target: 0.0,
                samples: buf.baseAddress!,
                stride: 1,
                // `buf.count`, não `finishBlock.count`: ler o array dentro do próprio
                // `withUnsafeMutableBufferPointer` viola o acesso exclusivo (não compila).
                frames: buf.count
            )
        }
        XCTAssertEqual(rampState.applied[0], 0.0)
        XCTAssertEqual(rampState.rampRemaining[0], 0)
        XCTAssertEqual(finishBlock[rampFrames - blockSize], 0.0, accuracy: 0.0001)
        XCTAssertEqual(finishBlock[1023], 0.0, accuracy: 0.0001)
    }

    func testInterleavedChannelsRampAndApplySteadyTailIndependently() {
        let rampState = makeRampState(initialApplied: 1.0)
        defer { deallocateRampState(rampState) }

        let rampFrames = 128
        let totalFrames = 512
        let chCount = 3
        // Canal 0: 1.0 -> 0.0 (cauda zerada via vDSP_vfill)
        // Canal 1: 1.0 -> 0.5 (cauda multiplicada via vDSP_vsmul)
        // Canal 2: 0.0 -> 1.0 (cauda inalterada em 1.0)
        rampState.applied[2] = 0.0
        rampState.rampTarget[2] = 0.0
        let targets: [Float] = [0.0, 0.5, 1.0]

        var interleaved = [Float](repeating: 1.0, count: totalFrames * chCount)
        interleaved.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            for ch in 0..<chCount {
                ChannelMuteState.applyGain(
                    applied: rampState.applied,
                    rampRemaining: rampState.rampRemaining,
                    rampTarget: rampState.rampTarget,
                    rampFrames: rampFrames,
                    channel: ch,
                    target: targets[ch],
                    samples: base + ch,
                    stride: chCount,
                    frames: totalFrames
                )
            }
        }

        // Início da rampa por canal
        XCTAssertEqual(interleaved[0], 1.0, accuracy: 0.0001)
        XCTAssertEqual(interleaved[1], 1.0, accuracy: 0.0001)
        XCTAssertEqual(interleaved[2], 0.0, accuracy: 0.0001)

        // Meio da rampa (frame 64)
        XCTAssertEqual(interleaved[64 * chCount + 0], 0.5, accuracy: 0.001)
        XCTAssertEqual(interleaved[64 * chCount + 1], 0.75, accuracy: 0.001)
        XCTAssertEqual(interleaved[64 * chCount + 2], 0.5, accuracy: 0.001)

        // Cauda estável após `rampFrames`
        for frame in [rampFrames, totalFrames - 1] {
            XCTAssertEqual(interleaved[frame * chCount + 0], 0.0, accuracy: 0.0001)
            XCTAssertEqual(interleaved[frame * chCount + 1], 0.5, accuracy: 0.0001)
            XCTAssertEqual(interleaved[frame * chCount + 2], 1.0, accuracy: 0.0001)
        }
    }

    func testBoostRampDownKeepsSoftLimitActiveAcrossMultipleShortBuffers() {
        let rampState = makeRampState(initialApplied: 2.0)
        defer { deallocateRampState(rampState) }

        let rampFrames = ChannelMuteState.rampFrames(sampleRate: 48_000) // 576
        let blockSize = 64
        let totalBlocks = rampFrames / blockSize // 9 blocos

        for block in 0..<totalBlocks {
            let needsLimit = ChannelMuteState.shouldSoftLimit(applied: rampState.applied[0], target: 1.0)
            XCTAssertTrue(needsLimit, "shouldSoftLimit deve permanecer ativo durante toda a descida (bloco \(block))")

            var samples = [Float](repeating: 0.9, count: blockSize)
            samples.withUnsafeMutableBufferPointer { buf in
                ChannelMuteState.applyGain(
                    applied: rampState.applied,
                    rampRemaining: rampState.rampRemaining,
                    rampTarget: rampState.rampTarget,
                    rampFrames: rampFrames,
                    channel: 0,
                    target: 1.0,
                    samples: buf.baseAddress!,
                    stride: 1,
                    frames: blockSize
                )
                if needsLimit {
                    ChannelMuteState.softLimit(buf.baseAddress!, stride: 1, frames: blockSize)
                }
            }

            for sample in samples {
                XCTAssertLessThanOrEqual(abs(sample), 1.0)
            }
        }

        XCTAssertEqual(rampState.applied[0], 1.0)
        XCTAssertFalse(ChannelMuteState.shouldSoftLimit(applied: rampState.applied[0], target: 1.0))
    }

    // MARK: - Per-tap prepareSnapshot (sem flag compartilhada)

    func testPrepareSnapshotIsConsistentAcrossConcurrentTaps() {
        let state = ChannelMuteState()
        state.mask = UInt32(1) << 1
        state.setGain(0.5, channel: 0)
        state.setBoost(2.0)

        let targetsA = UnsafeMutablePointer<Float>.allocate(capacity: ChannelMuteState.maxChannels)
        let targetsB = UnsafeMutablePointer<Float>.allocate(capacity: ChannelMuteState.maxChannels)
        targetsA.initialize(repeating: 1, count: ChannelMuteState.maxChannels)
        targetsB.initialize(repeating: 1, count: ChannelMuteState.maxChannels)
        defer {
            targetsA.deallocate()
            targetsB.deallocate()
        }

        let snapA = state.prepareSnapshot(targets: targetsA)
        let snapB = state.prepareSnapshot(targets: targetsB)

        XCTAssertEqual(snapA.mask, snapB.mask)
        XCTAssertEqual(snapA.customGain, snapB.customGain)
        XCTAssertEqual(snapA.totalBoost, snapB.totalBoost, accuracy: 0.0001)
        XCTAssertEqual(targetsA[0], 1.0, accuracy: 0.0001)
        XCTAssertEqual(targetsB[0], 1.0, accuracy: 0.0001)
        XCTAssertEqual(targetsA[1], 0.0, accuracy: 0.0001)
        XCTAssertEqual(targetsB[1], 0.0, accuracy: 0.0001)
        XCTAssertEqual(targetsA[2], 2.0, accuracy: 0.0001)
        XCTAssertEqual(targetsB[2], 2.0, accuracy: 0.0001)
    }

    // MARK: - ChannelGainThrottle

    func testChannelGainThrottleRespectsIntervalDeltaAndEndpoints() {
        var throttle = ChannelGainThrottle()

        // Movimento menor que 0.01 não dispara
        XCTAssertFalse(throttle.shouldSend(value: 0.995, now: 1.000, baseline: 1.0))

        // Primeiro movimento >= 0.01 dispara imediatamente
        XCTAssertTrue(throttle.shouldSend(value: 0.95, now: 1.008, baseline: 1.0))

        // Dentro de 33 ms é barrado mesmo com delta grande
        XCTAssertFalse(throttle.shouldSend(value: 0.80, now: 1.024, baseline: 1.0))

        // Após >= 33 ms com delta >= 0.01 dispara novamente
        XCTAssertTrue(throttle.shouldSend(value: 0.70, now: 1.042, baseline: 1.0))

        // Sem variação de valor não dispara mesmo após 100 ms
        XCTAssertFalse(throttle.shouldSend(value: 0.70, now: 1.150, baseline: 1.0))

        // Encostar no extremo 0.0 dispara mesmo com delta < 0.01 após 33 ms
        XCTAssertTrue(throttle.shouldSend(value: 0.005, now: 1.200, baseline: 1.0))
        XCTAssertTrue(throttle.shouldSend(value: 0.0, now: 1.240, baseline: 1.0))

        // Reset limpa o histórico
        throttle.reset()
        XCTAssertTrue(throttle.shouldSend(value: 0.50, now: 1.245, baseline: 1.0))
    }

    // MARK: - Spatial reset & live fader persistence

    @MainActor
    func testToggleSpatialABClearsSavedMixAndRestoresGapless() {
        let player = AudioPlayerManager()
        player.keepMixerBetweenTracks = true
        player.gaplessEnabled = true
        player.setChannelLabelsForTesting(["L", "R", "C", "LFE", "Ls", "Rs"])

        player.toggleMute(channel: 2)
        XCTAssertFalse(player.isSavedMixEmptyForTesting)
        XCTAssertFalse(player.isGaplessAllowedForTesting)

        player.setSpatialSuspendedForTesting(true, spatialAllowed: false)
        player.toggleSpatialAB()

        XCTAssertTrue(player.spatialAllowed)
        XCTAssertFalse(player.spatialSuspendedForMixer)
        XCTAssertTrue(player.mutedChannels.isEmpty)
        XCTAssertTrue(player.channelGains.isEmpty)
        XCTAssertTrue(player.isSavedMixEmptyForTesting)
        XCTAssertTrue(player.isGaplessAllowedForTesting)
    }

    @MainActor
    func testSetGainRememberFalseUpdatesLiveWithoutSavingMixUntilCommit() {
        let player = AudioPlayerManager()
        player.keepMixerBetweenTracks = true
        player.setChannelLabelsForTesting(["L", "R"])

        player.setGain(0.5, channel: 0, remember: false)
        XCTAssertEqual(player.channelGains[0] ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertTrue(player.isSavedMixEmptyForTesting)

        player.setGain(0.5, channel: 0)
        XCTAssertEqual(player.channelGains[0] ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertFalse(player.isSavedMixEmptyForTesting)
    }
}
