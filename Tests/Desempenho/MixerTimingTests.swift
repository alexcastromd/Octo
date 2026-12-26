import Accelerate
import AVFoundation
import os
import XCTest
@preconcurrency @testable import Octo

/// Cronometra a edição do mixer junto com a reprodução nos três motores (principal/tap,
/// Stems com 24 faixas e 7.1.4 com 12 canais) e o orçamento de tempo real do DSP.
///
/// Só mede, sem reprovar por lentidão. As asserções garantem que o caminho real de áudio e
/// proteção contra clipping/mudo realmente executou.
@MainActor
final class MixerTimingTests: PlaybackTimingTestCase {

    // MARK: - DSP em tempo real (ChannelMixerTap)

    func testTapDSPRealtimeBudgetMultichannel() {
        struct Scenario {
            let name: String
            let channels: Int
            let sampleRate: Double
            let interleaved: Bool
            let rampEveryCallback: Bool
            let boost: Float
            let muteChannels: [Int]
            let gainChannels: [Int: Float]
            let metering: Bool
        }

        let scenarios = [
            Scenario(
                name: "Mixer DSP · 1 s em 7.1 (48 kHz, estável + medidor)",
                channels: 8, sampleRate: 48_000, interleaved: false,
                rampEveryCallback: false, boost: 1, muteChannels: [2, 3], gainChannels: [4: 0.6, 5: 0.6], metering: true
            ),
            Scenario(
                name: "Mixer DSP · 1 s em 7.1 (48 kHz, rampa contínua + medidor)",
                channels: 8, sampleRate: 48_000, interleaved: false,
                rampEveryCallback: true, boost: 1, muteChannels: [3], gainChannels: [0: 0.5], metering: true
            ),
            Scenario(
                name: "Mixer DSP · 1 s em 7.1 (48 kHz, reforço +6 dB com softLimit)",
                channels: 8, sampleRate: 48_000, interleaved: false,
                rampEveryCallback: false, boost: 2, muteChannels: [], gainChannels: [0: 0.99], metering: true
            ),
            Scenario(
                name: "Mixer DSP · 1 s em 7.1 (48 kHz, intercalado stride 8 + softLimit)",
                channels: 8, sampleRate: 48_000, interleaved: true,
                rampEveryCallback: false, boost: 2, muteChannels: [], gainChannels: [0: 0.99], metering: true
            ),
            Scenario(
                name: "Mixer DSP · 1 s em 7.1 Hi-Res (96 kHz, rampa + softLimit + medidor)",
                channels: 8, sampleRate: 96_000, interleaved: false,
                rampEveryCallback: true, boost: 2, muteChannels: [3], gainChannels: [2: 0.85], metering: true
            ),
            Scenario(
                name: "Mixer DSP · 1 s em 7.1.4 Hi-Res (96 kHz, rampa + softLimit + medidor)",
                channels: 12, sampleRate: 96_000, interleaved: false,
                rampEveryCallback: true, boost: 2, muteChannels: [3], gainChannels: [8: 0.8, 9: 0.8], metering: true
            )
        ]

        let block = 512
        let maxCh = ChannelMuteState.maxChannels

        for scenario in scenarios {
            let callbacks = Int((scenario.sampleRate / Double(block)).rounded(.up))
            let totalFrames = callbacks * block
            let totalSamples = scenario.channels * totalFrames
            let rampFrames = ChannelMuteState.rampFrames(sampleRate: scenario.sampleRate)

            let sourceBuf = UnsafeMutablePointer<Float>.allocate(capacity: totalSamples)
            let workBuf = UnsafeMutablePointer<Float>.allocate(capacity: totalSamples)
            let targets = UnsafeMutablePointer<Float>.allocate(capacity: maxCh)
            let applied = UnsafeMutablePointer<Float>.allocate(capacity: maxCh)
            let remaining = UnsafeMutablePointer<Int>.allocate(capacity: maxCh)
            let rampTarget = UnsafeMutablePointer<Float>.allocate(capacity: maxCh)
            let levels = UnsafeMutablePointer<Float>.allocate(capacity: maxCh)
            defer {
                sourceBuf.deallocate()
                workBuf.deallocate()
                targets.deallocate()
                applied.deallocate()
                remaining.deallocate()
                rampTarget.deallocate()
                levels.deallocate()
            }

            SyntheticAudio.fillSignal(
                sourceBuf,
                channels: scenario.channels,
                frames: totalFrames,
                interleaved: scenario.interleaved,
                amplitude: 0.72
            )

            let state = ChannelMuteState()
            var mask: UInt32 = 0
            for ch in scenario.muteChannels { mask |= (UInt32(1) << ch) }
            state.mask = mask
            state.meteringEnabled = scenario.metering
            state.setBoost(scenario.boost)
            for (ch, g) in scenario.gainChannels { state.setGain(g, channel: ch) }

            let stride = scenario.interleaved ? scenario.channels : 1
            var lastMaxAbs: Float = 0
            var lastRMS = [Float](repeating: 0, count: scenario.channels)

            func resetAndRun(timed: Bool) -> Double {
                workBuf.update(from: sourceBuf, count: totalSamples)
                let snap = state.prepareSnapshot(targets: targets)
                _ = snap
                for ch in 0..<maxCh {
                    let initial: Float = scenario.muteChannels.contains(ch) ? 0 : targets[ch]
                    applied[ch] = initial
                    remaining[ch] = 0
                    rampTarget[ch] = initial
                    levels[ch] = 0
                }

                let start = timed ? DispatchTime.now().uptimeNanoseconds : 0
                var maxAbs: Float = 0
                for cb in 0..<callbacks {
                    _ = state.trySnapshot(targets: targets)
                    var measured = 0
                    for ch in 0..<scenario.channels {
                        let ptr: UnsafeMutablePointer<Float>
                        if scenario.interleaved {
                            ptr = workBuf + cb * block * scenario.channels + ch
                        } else {
                            ptr = workBuf + ch * totalFrames + cb * block
                        }

                        var target = targets[ch]
                        if scenario.rampEveryCallback && !scenario.muteChannels.contains(ch) {
                            let step = Float((cb + ch) % 10) / 9.0
                            target = (0.25 + 0.75 * step) * scenario.boost
                        }

                        let needsLimit = ChannelMuteState.shouldSoftLimit(applied: applied[ch], target: target)
                        ChannelMuteState.applyGain(
                            applied: applied,
                            rampRemaining: remaining,
                            rampTarget: rampTarget,
                            rampFrames: rampFrames,
                            channel: ch,
                            target: target,
                            samples: ptr,
                            stride: stride,
                            frames: block
                        )
                        if needsLimit {
                            ChannelMuteState.softLimit(ptr, stride: stride, frames: block)
                        }
                        if scenario.metering {
                            var rms: Float = 0
                            vDSP_rmsqv(ptr, vDSP_Stride(stride), &rms, vDSP_Length(block))
                            levels[ch] = rms
                            measured = ch + 1
                        }
                    }
                    if measured > 0 {
                        state.tryPublishLevels(levels, count: measured)
                    }
                }
                let elapsed = timed ? TimingBench.milliseconds(since: start) : 0
                if scenario.boost > 1 {
                    var peak: Float = 0
                    vDSP_maxmgv(workBuf, 1, &peak, vDSP_Length(totalSamples))
                    maxAbs = peak
                }
                lastMaxAbs = maxAbs
                for ch in 0..<scenario.channels { lastRMS[ch] = levels[ch] }
                return elapsed
            }

            _ = autoreleasepool { resetAndRun(timed: false) }
            var times: [Double] = []
            times.reserveCapacity(15)
            for _ in 0..<15 {
                times.append(autoreleasepool { resetAndRun(timed: true) })
            }
            TimingBench.report(scenario.name, times)

            for ch in 0..<scenario.channels {
                if scenario.muteChannels.contains(ch) {
                    XCTAssertEqual(lastRMS[ch], 0, accuracy: 0.0001, "canal mudo deveria ter RMS 0: \(scenario.name)")
                } else {
                    XCTAssertGreaterThan(lastRMS[ch], 0, "canal audível deveria ter sinal: \(scenario.name)")
                }
            }
            if scenario.boost > 1 {
                XCTAssertLessThanOrEqual(lastMaxAbs, 1.0001, "softLimit deveria impedir clipping: \(scenario.name)")
            }
        }
    }

    func testTapLockContentionWhileDraggingMixer() {
        let state = ChannelMuteState()
        state.meteringEnabled = true
        let stopFlag = OSAllocatedUnfairLock(initialState: false)
        let snapshotsCount = OSAllocatedUnfairLock(initialState: 0)
        let started = DispatchSemaphore(value: 0)
        let group = DispatchGroup()

        let audioQueue = DispatchQueue(label: "octo.bench.audio-thread", qos: .userInteractive)
        group.enter()
        audioQueue.async {
            defer { group.leave() }
            let channels = 8
            let frames = 256
            let targets = UnsafeMutablePointer<Float>.allocate(capacity: ChannelMuteState.maxChannels)
            let applied = UnsafeMutablePointer<Float>.allocate(capacity: ChannelMuteState.maxChannels)
            let remaining = UnsafeMutablePointer<Int>.allocate(capacity: ChannelMuteState.maxChannels)
            let rampTarget = UnsafeMutablePointer<Float>.allocate(capacity: ChannelMuteState.maxChannels)
            let levels = UnsafeMutablePointer<Float>.allocate(capacity: ChannelMuteState.maxChannels)
            let samples = UnsafeMutablePointer<Float>.allocate(capacity: channels * frames)
            targets.initialize(repeating: 1, count: ChannelMuteState.maxChannels)
            applied.initialize(repeating: 1, count: ChannelMuteState.maxChannels)
            remaining.initialize(repeating: 0, count: ChannelMuteState.maxChannels)
            rampTarget.initialize(repeating: 1, count: ChannelMuteState.maxChannels)
            levels.initialize(repeating: 0.25, count: ChannelMuteState.maxChannels)
            SyntheticAudio.fillSignal(samples, channels: channels, frames: frames, interleaved: false)
            defer {
                targets.deallocate()
                applied.deallocate()
                remaining.deallocate()
                rampTarget.deallocate()
                levels.deallocate()
                samples.deallocate()
            }

            let rampFrames = ChannelMuteState.rampFrames(sampleRate: 48_000)
            var localSnapshots = 0
            var signaled = false
            while !stopFlag.withLock({ $0 }) {
                if state.trySnapshot(targets: targets) != nil {
                    localSnapshots += 1
                }
                for ch in 0..<channels {
                    let chPtr = samples + ch * frames
                    ChannelMuteState.applyGain(
                        applied: applied,
                        rampRemaining: remaining,
                        rampTarget: rampTarget,
                        rampFrames: rampFrames,
                        channel: ch,
                        target: targets[ch],
                        samples: chPtr,
                        stride: 1,
                        frames: frames
                    )
                    levels[ch] = 0.2
                }
                state.tryPublishLevels(levels, count: channels)
                if !signaled {
                    signaled = true
                    started.signal()
                }
            }
            let finalSnapshots = localSnapshots
            snapshotsCount.withLock { $0 = finalSnapshots }
        }

        defer {
            stopFlag.withLock { $0 = true }
            group.wait()
        }

        started.wait()
        TimingBench.measure("Mixer DSP · contenção de trava (120 edições sob carga de áudio)", repetitions: 15) {
            for i in 0..<120 {
                let ch = i % 8
                state.setGain(Float(i % 100) / 100, channel: ch)
                if i % 10 == 0 {
                    state.mask = UInt32(1) << ch
                }
                if i % 20 == 0 {
                    state.setBoost(i % 40 == 0 ? 2 : 1)
                }
                if i % 6 == 0 {
                    _ = state.readLevels(count: 8)
                }
            }
        }

        stopFlag.withLock { $0 = true }
        group.wait()
        XCTAssertGreaterThan(snapshotsCount.withLock { $0 }, 0)
    }

    // MARK: - Player principal (7.1 Hi-Res 96 kHz)

    func testLiveMixerEditingDuring71HiResPlayback() async throws {
        let filename = "mixer-71-96k.caf"
        let url = dir.appendingPathComponent(filename)
        let size = try SyntheticAudio.writeCAF(
            to: url,
            layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C,
            sampleRate: 96_000,
            seconds: 25
        )
        let track = SyntheticAudio.makeTrack(id: "mix-71", filename: filename, size: size, seconds: 25, channels: 8)
        let player = makePlayer()
        player.gaplessEnabled = false
        player.keepMixerBetweenTracks = true
        defer {
            player.endMetering()
            stopPlayer(player)
        }

        await player.playInOrder(list: [track])
        let ready = await TimingBench.wait("inspeção 7.1 96 kHz") {
            player.streamInfo.isInspected && player.channelLabels.count == 8
        }
        XCTAssertTrue(ready)
        player.beginMetering()

        TimingBench.measure("Mixer ao vivo · arrastar fader 60 passos em 7.1 96 kHz", repetitions: 15) {
            for step in 0..<60 {
                player.setGain(Float(step) / 60, channel: 2, remember: false)
            }
            player.setGain(0.5, channel: 2, remember: true)
        }

        let presets = Array(ChannelPreset.builtIn.prefix(3))
        TimingBench.measure("Mixer ao vivo · mudo, solo, predefinições e reforço em 7.1 96 kHz", repetitions: 15) {
            player.toggleMute(channel: 0)
            player.toggleMute(channel: 0)
            player.solo(channel: 2)
            player.solo(channel: 2)
            for preset in presets {
                player.applyPreset(preset)
            }
            player.volumeBoostDB = 6
            player.volumeBoostDB = 9
            player.volumeBoostDB = 0
            player.resetMixer()
        }

        // Espelha o cálculo de `AudioPlayerManager.pollLevels()` em 12 canais (4 s a 15 Hz).
        let meterState = ChannelMuteState()
        let seededLevels: [Float] = (0..<12).map { 0.08 + Float($0) * 0.05 }
        seededLevels.withUnsafeBufferPointer { buf in
            meterState.tryPublishLevels(buf.baseAddress!, count: buf.count)
        }
        let meter = ChannelMeter()
        TimingBench.measure("Mixer ao vivo · 60 atualizações do medidor em 12 canais (4 s a 15 Hz)", repetitions: 15) {
            for tick in 0..<60 {
                let raw = meterState.readLevels(count: 12)
                let previous = meter.levels
                var next = previous.count == 12 ? previous : Array(repeating: 0, count: 12)
                let pulse: Float = (tick % 2 == 0) ? 1.0 : 0.4
                for i in 0..<12 {
                    let sample = raw[i] * pulse
                    let db = sample > 0.000_001 ? 20 * log10(sample) : -120
                    let target = min(max((db + 60) / 60, 0), 1)
                    next[i] = target > next[i] ? target : max(target, next[i] * 0.80)
                }
                meter.update(next)
            }
        }
        XCTAssertEqual(meter.levels.count, 12)
    }

    func testTrackSwitchWithPersistedMixerAcrossLayouts() async throws {
        let f71 = "switch-71-96k.caf"
        let f51 = "switch-51-48k.caf"
        let s71 = try SyntheticAudio.writeCAF(
            to: dir.appendingPathComponent(f71),
            layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C,
            sampleRate: 96_000,
            seconds: 5
        )
        let s51 = try SyntheticAudio.writeCAF(
            to: dir.appendingPathComponent(f51),
            layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A,
            sampleRate: 48_000,
            seconds: 5
        )
        let tracks = [
            SyntheticAudio.makeTrack(id: "t71", filename: f71, size: s71, seconds: 5, channels: 8),
            SyntheticAudio.makeTrack(id: "t51", filename: f51, size: s51, seconds: 5, channels: 6)
        ]

        let player = makePlayer()
        player.gaplessEnabled = false
        player.keepMixerBetweenTracks = true
        player.setRepeatMode(.all)
        defer { stopPlayer(player) }

        await player.playInOrder(list: tracks)
        let ready = await TimingBench.wait("carga inicial 7.1") {
            player.streamInfo.isInspected && player.channelLabels.count == 8
        }
        XCTAssertTrue(ready)

        let centerIdx = try XCTUnwrap(player.channelLabels.firstIndex(of: "C"))
        let surroundIdx = try XCTUnwrap(player.channelLabels.firstIndex(of: "Ls"))
        player.toggleMute(channel: centerIdx)
        player.setGain(0.45, channel: surroundIdx)

        await TimingBench.measureAsync("Mixer entre faixas · trocar 7.1 96 kHz ⇄ 5.1 mantendo mixer", repetitions: 7) {
            let previousID = player.currentTrack?.id
            await player.nextTrack()
            let switched = await TimingBench.wait("inspeção após troca de layout") {
                player.currentTrack?.id != previousID
                    && player.streamInfo.isInspected
                    && !player.channelLabels.isEmpty
            }
            XCTAssertTrue(switched)
            if let cIdx = player.channelLabels.firstIndex(of: "C") {
                XCTAssertTrue(player.mutedChannels.contains(cIdx), "canal C deveria continuar mudo")
            }
        }

        let labels12 = Surround714Pair.channelLabels
        let muted: Set<Int> = [2, 3, 8, 9]
        let gains: [Int: Float] = [4: 0.6, 5: 0.6, 6: 0.5, 7: 0.5]
        TimingBench.measure("Mixer entre faixas · reaplicar SavedChannelMix e predefinições (100x em 12 ch)", repetitions: 15) {
            for _ in 0..<100 {
                let saved = SavedChannelMix.capture(labels: labels12, muted: muted, gains: gains, soloChannel: nil)
                let reapplied = saved.apply(to: labels12)
                XCTAssertEqual(reapplied.muted.count, muted.count)
                for preset in ChannelPreset.builtIn {
                    _ = preset.apply(to: labels12)
                }
            }
        }
    }

    // MARK: - Stems (24 faixas estéreo em 6 grupos)

    func testStems24TracksLoadAndLiveMixerEdits() async throws {
        let stemsURL = dir.appendingPathComponent("stems-base.caf")
        _ = try SyntheticAudio.writeCAF(
            to: stemsURL,
            layoutTag: kAudioChannelLayoutTag_Stereo,
            sampleRate: 48_000,
            seconds: 30
        )
        // Retém asset e track durante todo o teste: sem eles a AVMutableComposition falha (-11800).
        let sourceAsset = AVURLAsset(url: stemsURL)
        let loadedTracks = try await sourceAsset.loadTracks(withMediaType: .audio)
        let sourceTrack = try XCTUnwrap(loadedTracks.first)

        let groupNames = ["Voz", "Bateria", "Baixo", "Guitarras", "Teclados", "Efeitos"]
        let track = StemsTrack(item: DriveItem(
            id: "bench-stems-\(UUID().uuidString)",
            name: "Faixa Completa [stems].m4a",
            mimeType: "audio/mp4",
            size: 1,
            folderName: nil,
            metaTitle: "Faixa Completa"
        ))

        let makeLoaded: @MainActor (StemsTrack) throws -> StemsPlayer.LoadedStems = { target in
            let composition = AVMutableComposition()
            var compositionTracks: [Int: AVMutableCompositionTrack] = [:]
            var groups: [StemsManifest.Group] = []
            let range = CMTimeRange(start: .zero, duration: CMTime(seconds: 30, preferredTimescale: 48_000))
            var idx = 0
            for groupName in groupNames {
                var stems: [StemsManifest.Stem] = []
                for part in 1...4 {
                    let mutable = try XCTUnwrap(
                        composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                    )
                    try mutable.insertTimeRange(range, of: sourceTrack, at: .zero)
                    compositionTracks[idx] = mutable
                    stems.append(.init(id: "\(groupName)-\(part)", nome: "\(groupName) \(part)", faixa: idx, db: -6))
                    idx += 1
                }
                groups.append(.init(nome: groupName, stems: stems))
            }
            return StemsPlayer.LoadedStems(
                track: target,
                manifest: StemsManifest(versao: 1, grupos: groups, descartados: nil),
                compositionTracks: compositionTracks,
                duration: 30,
                item: AVPlayerItem(asset: composition)
            )
        }

        let stemsPlayer = StemsPlayer(
            sessionCoordinator: coordinator,
            lifecycle: lifecycle,
            assetLoader: { try makeLoaded($0) }
        )
        defer {
            stemsPlayer.forgetAll()
            StemsMixStore.save(StemsMix(), for: track.id)
        }

        await TimingBench.measureAsync("Stems 24 faixas · montar composição e carregar no player", repetitions: 5) {
            stemsPlayer.play(track, in: [track])
            let ready = await TimingBench.wait("stems 24 faixas prontos") { stemsPlayer.isReady }
            XCTAssertTrue(ready)
        }

        let firstGroup = try XCTUnwrap(stemsPlayer.manifest?.grupos.first)
        XCTAssertEqual(stemsPlayer.manifest?.grupos.count, 6)

        TimingBench.measure("Stems 24 faixas · mudo, solo e restaurar tocando", repetitions: 15) {
            stemsPlayer.toggleGroup(firstGroup)
            stemsPlayer.toggleGroup(firstGroup)
            stemsPlayer.solo(firstGroup)
            stemsPlayer.solo(firstGroup)
            stemsPlayer.resetMix()
        }

        TimingBench.measure("Stems 24 faixas · arrastar fader 60 passos + commitMix", repetitions: 15) {
            for step in 0..<60 {
                stemsPlayer.setGroupGain(Float(step) / 60, for: firstGroup, persist: false)
            }
            stemsPlayer.commitMix()
        }

        await TimingBench.measureAsync("Stems 24 faixas · 5 seeks com chase-seek", repetitions: 5) {
            for sec in [5.0, 12.0, 20.0, 8.0, 15.0] {
                stemsPlayer.seek(to: sec)
                let done = await TimingBench.wait("chase-seek em stems") {
                    !stemsPlayer.isSeekInProgressForTesting
                }
                XCTAssertTrue(done)
            }
        }
    }

    // MARK: - Surround 7.1.4 (12 canais Hi-Res 96 kHz)

    func testSurround714MixerEditsAndDecodeLoop() throws {
        let baseURL = dir.appendingPathComponent("s714-base-96k.caf")
        let heightsURL = dir.appendingPathComponent("s714-alturas-96k.caf")
        let baseSize = try SyntheticAudio.writeCAF(
            to: baseURL,
            layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 8,
            sampleRate: 96_000,
            seconds: 10
        )
        let heightsSize = try SyntheticAudio.writeCAF(
            to: heightsURL,
            layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4,
            sampleRate: 96_000,
            seconds: 10
        )

        let reader = try Merged714Reader(base: baseURL, heights: heightsURL, chunk: Surround714Decoder.chunk)
        let pair = Surround714Pair(
            key: "Faixa 7.1.4",
            base: SyntheticAudio.makeTrack(id: "s714-b", filename: baseURL.lastPathComponent, size: baseSize, seconds: 10, channels: 8),
            heights: SyntheticAudio.makeTrack(id: "s714-h", filename: heightsURL.lastPathComponent, size: heightsSize, seconds: 10, channels: 4)
        )

        let surround = Surround714Player(lifecycle: lifecycle)
        surround.engineStarter = { _ in }
        surround.finishLoading(pair, reader: reader, autoplay: false)
        defer { surround.forgetAll() }

        let preset = try XCTUnwrap(ChannelPreset.builtIn.first)
        TimingBench.measure("7.1.4 · editar mixer (mudo, solo, 60 ganhos e predefinição)", repetitions: 15) {
            surround.toggleMute(channel: 0)
            surround.solo(channel: 8)
            surround.solo(channel: 8)
            for step in 0..<60 {
                surround.setGain(Float(step) / 60, channel: 2)
            }
            surround.applyPreset(preset)
            surround.resetMixer()
        }

        // Replica o laço interno de `Surround714Decoder.scheduleMore` (reordenação + ganho + RMS + softLimit).
        let outputMap = [0, 1, 2, 3, 6, 7, 4, 5, 8, 9, 10, 11]
        let chunk = Int(Surround714Decoder.chunk)
        let blocksPerSecond = Int((96_000.0 / Double(chunk)).rounded(.up))
        var scratch = Array(repeating: [Float](repeating: 0, count: chunk), count: 12)
        var outBuffers = Array(repeating: [Float](repeating: 0, count: chunk), count: 12)
        let gains = [Float](repeating: 1.5, count: 12)
        var rms = [Float](repeating: 0, count: 12)

        func runOneSecond(timed: Bool) -> Double {
            reader.seek(to: 0)
            let start = timed ? DispatchTime.now().uptimeNanoseconds : 0
            for _ in 0..<blocksPerSecond {
                let frames = (try? reader.read(into: &scratch)) ?? 0
                if frames <= 0 { break }
                for outChannel in 0..<12 {
                    let source = outputMap[outChannel]
                    let gain = gains[source]
                    outBuffers[outChannel].withUnsafeMutableBufferPointer { dst in
                        guard let dstBase = dst.baseAddress else { return }
                        var sum: Float = 0
                        scratch[source].withUnsafeBufferPointer { src in
                            for i in 0..<frames {
                                let v = src[i] * gain
                                dstBase[i] = v
                                sum += v * v
                            }
                        }
                        rms[source] = sqrt(sum / Float(frames))
                        if gain > 1 {
                            ChannelMuteState.softLimit(dstBase, stride: 1, frames: frames)
                        }
                    }
                }
            }
            return timed ? TimingBench.milliseconds(since: start) : 0
        }

        _ = autoreleasepool { runOneSecond(timed: false) }
        var times: [Double] = []
        times.reserveCapacity(10)
        for _ in 0..<10 {
            times.append(autoreleasepool { runOneSecond(timed: true) })
        }
        TimingBench.report("7.1.4 · ler e mixar 1 s a 96 kHz (12 canais + RMS + softLimit)", times)
        XCTAssertGreaterThan(rms[0], 0)
    }
}
