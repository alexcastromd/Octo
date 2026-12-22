import AVFoundation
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

    private func makeManifestText(groupNames: [String]) throws -> (StemsManifest, String) {
        let groups = groupNames.enumerated().map { i, name in
            StemsManifest.Group(
                nome: name,
                stems: [StemsManifest.Stem(id: "stem-\(i)", nome: name, faixa: i, db: nil)]
            )
        }
        let manifest = StemsManifest(versao: 1, grupos: groups, descartados: nil)
        let encoded = try JSONEncoder().encode(manifest)
        return (manifest, StemsManifest.prefix + String(decoding: encoded, as: UTF8.self))
    }

    private func makeMetadataItem(
        identifier: AVMetadataIdentifier? = nil,
        keySpace: AVMetadataKeySpace? = nil,
        key: AVMetadataKey? = nil,
        value: String
    ) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        if let identifier {
            item.identifier = identifier
        }
        if let keySpace {
            item.keySpace = keySpace
        }
        if let key {
            item.key = key.rawValue as NSString
        }
        item.value = value as NSString
        return item
    }

    func testManifestLoadPrioritizesDescriptionTagsOverEarlierNonDescriptionTags() async throws {
        let (_, otherText) = try makeManifestText(groupNames: ["Outro A", "Outro B"])
        let (descriptionManifest, descriptionText) = try makeManifestText(groupNames: ["Voz", "Bateria"])

        let nonDescriptionItem = makeMetadataItem(
            identifier: .commonIdentifierTitle,
            value: otherText
        )

        let descriptionCandidates: [AVMetadataItem] = [
            makeMetadataItem(identifier: .iTunesMetadataDescription, value: descriptionText),
            makeMetadataItem(identifier: .commonIdentifierDescription, value: descriptionText),
            makeMetadataItem(identifier: .quickTimeMetadataDescription, value: descriptionText),
            makeMetadataItem(keySpace: .common, key: .commonKeyDescription, value: descriptionText)
        ]

        for descriptionItem in descriptionCandidates {
            let loaded = await StemsManifest.load(
                fromMetadataItems: [nonDescriptionItem, descriptionItem],
                audioTrackCount: 2
            )
            XCTAssertEqual(loaded, descriptionManifest)
        }
    }

    func testManifestLoadSkipsArtworkItems() async throws {
        let (_, manifestText) = try makeManifestText(groupNames: ["Voz", "Baixo"])

        let artworkItems: [AVMetadataItem] = [
            makeMetadataItem(identifier: .commonIdentifierArtwork, value: manifestText),
            makeMetadataItem(identifier: .iTunesMetadataCoverArt, value: manifestText),
            makeMetadataItem(keySpace: .common, key: .commonKeyArtwork, value: manifestText)
        ]

        let loaded = await StemsManifest.load(fromMetadataItems: artworkItems, audioTrackCount: 2)
        XCTAssertEqual(loaded, StemsManifest.fallback(audioTrackCount: 2))
    }

    func testManifestLoadFallsBackToNonDescriptionTagWhenDescriptionHasNoManifest() async throws {
        let (_, artworkText) = try makeManifestText(groupNames: ["Capa A", "Capa B"])
        let (fallbackTagManifest, fallbackTagText) = try makeManifestText(groupNames: ["Guitarras", "Teclado"])

        let items: [AVMetadataItem] = [
            makeMetadataItem(identifier: .iTunesMetadataCoverArt, value: artworkText),
            makeMetadataItem(identifier: .iTunesMetadataDescription, value: "Descrição comum sem manifesto"),
            makeMetadataItem(identifier: .iTunesMetadataUserComment, value: fallbackTagText)
        ]

        let loaded = await StemsManifest.load(fromMetadataItems: items, audioTrackCount: 2)
        XCTAssertEqual(loaded, fallbackTagManifest)
    }
}
