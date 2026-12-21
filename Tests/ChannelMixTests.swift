import XCTest
@testable import Octo

/// Regras do mixer por canal, sem player nem áudio.
final class ChannelMixTests: XCTestCase {
    private let stereo = ["L", "R"]
    private let surround51 = ["L", "R", "C", "LFE", "Ls", "Rs"]

    func testToggleMuteFlipsChannelAndLeavesPresetAndSolo() {
        var mix = ChannelMix()
        mix.activePreset = ChannelPreset(id: "p", name: "P")
        mix.soloChannel = 2
        mix.toggleMute(3)
        XCTAssertEqual(mix.muted, [3])
        XCTAssertNil(mix.activePreset)
        XCTAssertNil(mix.soloChannel)
        mix.toggleMute(3)
        XCTAssertEqual(mix.muted, [])
    }

    func testSoloIsolatesChannelAndSecondSoloUndoes() {
        var mix = ChannelMix()
        XCTAssertTrue(mix.solo(2, totalChannels: 6))
        XCTAssertEqual(mix.muted, [0, 1, 3, 4, 5])
        XCTAssertEqual(mix.soloChannel, 2)
        XCTAssertTrue(mix.solo(2, totalChannels: 6))
        XCTAssertEqual(mix.muted, [])
        XCTAssertNil(mix.soloChannel)
    }

    func testSoloOnSingleChannelDoesNothing() {
        var mix = ChannelMix()
        XCTAssertFalse(mix.solo(0, totalChannels: 1))
        XCTAssertEqual(mix.muted, [])
    }

    func testSetGainClampsAndTreatsFullVolumeAsNoAdjustment() {
        var mix = ChannelMix()
        XCTAssertEqual(mix.setGain(1.5, channel: 0), 1)
        XCTAssertEqual(mix.gains, [:])
        XCTAssertEqual(mix.setGain(-1, channel: 1), 0)
        XCTAssertEqual(mix.gains, [1: 0])
        mix.setGain(0.5, channel: 2)
        XCTAssertEqual(mix.gains[2], 0.5)
        mix.setGain(1, channel: 2)
        XCTAssertNil(mix.gains[2])
    }

    func testResetClearsEverythingIncludingRemembered() {
        var mix = ChannelMix()
        mix.toggleMute(0)
        mix.setGain(0.3, channel: 1)
        mix.remember(labels: stereo)
        mix.activePreset = ChannelPreset(id: "p", name: "P")
        mix.reset()
        XCTAssertEqual(mix, ChannelMix())
        XCTAssertTrue(mix.isNeutral)
    }

    func testApplyPresetUsesChannelNames() {
        var mix = ChannelMix()
        var preset = ChannelPreset(id: "p", name: "Sem centro")
        preset.muted = ["C"]
        mix.apply(preset, to: surround51)
        XCTAssertEqual(mix.muted, [2])
        XCTAssertNil(mix.activePreset, "quem chama marca a predefinição como ativa")
    }

    func testRememberAndReapplyByNameOnDifferentChannelOrder() {
        var mix = ChannelMix()
        mix.toggleMute(2) // C em L R C LFE Ls Rs
        mix.remember(labels: surround51)

        mix.clearForNewTrack(keepingPreset: true)
        XCTAssertEqual(mix.muted, [])
        // E-AC-3: L C R Ls Rs LFE — o C agora é o canal 1.
        XCTAssertTrue(mix.applyRemembered(to: ["L", "C", "R", "Ls", "Rs", "LFE"]))
        XCTAssertEqual(mix.muted, [1])
    }

    func testRememberedSoloSurvivesTrackWithoutThatChannel() {
        var mix = ChannelMix()
        mix.solo(3, totalChannels: 6) // LFE
        mix.remember(labels: surround51)
        mix.clearForNewTrack(keepingPreset: true)

        // Faixa estéreo: sem LFE, nada a aplicar, e o solo segue guardado.
        XCTAssertFalse(mix.applyRemembered(to: stereo))
        XCTAssertFalse(mix.remembered.isEmpty)

        XCTAssertTrue(mix.applyRemembered(to: surround51))
        XCTAssertEqual(mix.muted, [0, 1, 2, 4, 5])
        XCTAssertEqual(mix.soloChannel, 3)
    }

    func testRememberIgnoresTrackWithoutChannels() {
        var mix = ChannelMix()
        mix.toggleMute(0)
        mix.remember(labels: [])
        XCTAssertTrue(mix.remembered.isEmpty)
    }

    func testClearForNewTrackKeepsPresetOnlyWhenAsked() {
        var mix = ChannelMix()
        let preset = ChannelPreset(id: "p", name: "P")
        mix.activePreset = preset
        mix.toggleMute(0)
        mix.activePreset = preset
        mix.setGain(0.5, channel: 1)
        mix.activePreset = preset

        var kept = mix
        kept.clearForNewTrack(keepingPreset: true)
        XCTAssertEqual(kept.activePreset, preset)
        XCTAssertTrue(kept.muted.isEmpty && kept.gains.isEmpty)

        mix.clearForNewTrack(keepingPreset: false)
        XCTAssertNil(mix.activePreset)
    }
}
