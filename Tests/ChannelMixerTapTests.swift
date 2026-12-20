import Foundation
import XCTest
@testable import Drive71Player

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

    func testBoostRampDownLimitsNonInterleavedBufferWithoutClipping() {
        let applied = UnsafeMutablePointer<Float>.allocate(capacity: ChannelMuteState.maxChannels)
        applied.initialize(repeating: 1, count: ChannelMuteState.maxChannels)
        defer { applied.deallocate() }

        applied[0] = 2.0 // +6 dB boost ativo antes de desligar
        let target: Float = 1.0
        var samples = [Float](repeating: 0.9, count: 64)

        let needsLimit = ChannelMuteState.shouldSoftLimit(applied: applied[0], target: target)
        XCTAssertTrue(needsLimit)

        samples.withUnsafeMutableBufferPointer { buf in
            ChannelMuteState.applyGain(
                applied: applied,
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

        XCTAssertEqual(applied[0], 1.0, accuracy: 0.0001)
        for sample in samples {
            XCTAssertLessThanOrEqual(abs(sample), 1.0)
        }
    }

    func testBoostRampDownLimitsInterleavedPerChannel() {
        let applied = UnsafeMutablePointer<Float>.allocate(capacity: ChannelMuteState.maxChannels)
        applied.initialize(repeating: 1, count: ChannelMuteState.maxChannels)
        defer { applied.deallocate() }

        // Canal 0: rampa de descida de +6 dB (2.0 -> 1.0); Canal 1: ganho estável em 0.5.
        applied[0] = 2.0
        applied[1] = 0.5
        let targets: [Float] = [1.0, 0.5]
        let frames = 32
        let chCount = 2
        var interleaved = [Float](repeating: 0.9, count: frames * chCount)

        interleaved.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            for ch in 0..<chCount {
                let target = targets[ch]
                let needsLimit = ChannelMuteState.shouldSoftLimit(applied: applied[ch], target: target)
                XCTAssertEqual(needsLimit, ch == 0)
                ChannelMuteState.applyGain(
                    applied: applied,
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
