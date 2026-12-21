import Accelerate
import AVFoundation
import Foundation
import MediaToolbox

/// Cópia leve dos controles de uma faixa de stem lidos na thread de áudio.
struct StemsTrackControlSnapshot {
    var targetGain: Float = 1
    var metering = false
}

/// Estado compartilhado entre a interface (`MainActor`) e as threads de áudio dos taps de stems.
/// Guarda os ganhos alvo por faixa e os níveis RMS mais recentes por faixa e agregados por grupo,
/// usando `UnfairLock` com `tryLock` no caminho de tempo real (nunca bloqueia nem aloca na thread de áudio).
final class StemsMixerState {
    struct TrackBinding {
        let trackID: CMPersistentTrackID
        /// Índice do grupo em `groupNames`, ou `-1` para faixas não mapeadas pelo manifesto.
        let groupIndex: Int
        let initialGain: Float
    }

    let trackCount: Int
    let groupNames: [String]

    private let lock = UnfairLock()
    private var _meteringEnabled = false
    private let targetGains: UnsafeMutablePointer<Float>
    private let trackLevels: UnsafeMutablePointer<Float>
    private let trackGroupIndices: UnsafeMutablePointer<Int>
    private let groupLevels: UnsafeMutablePointer<Float>
    private let slotByTrackID: [CMPersistentTrackID: Int]
    private let groupIndexByName: [String: Int]

    init(bindings: [TrackBinding], groupNames: [String]) {
        self.trackCount = bindings.count
        self.groupNames = groupNames

        let trackCapacity = max(bindings.count, 1)
        targetGains = UnsafeMutablePointer<Float>.allocate(capacity: trackCapacity)
        targetGains.initialize(repeating: 0, count: trackCapacity)
        trackLevels = UnsafeMutablePointer<Float>.allocate(capacity: trackCapacity)
        trackLevels.initialize(repeating: 0, count: trackCapacity)
        trackGroupIndices = UnsafeMutablePointer<Int>.allocate(capacity: trackCapacity)
        trackGroupIndices.initialize(repeating: -1, count: trackCapacity)

        let groupCapacity = max(groupNames.count, 1)
        groupLevels = UnsafeMutablePointer<Float>.allocate(capacity: groupCapacity)
        groupLevels.initialize(repeating: 0, count: groupCapacity)

        var slotMap: [CMPersistentTrackID: Int] = [:]
        slotMap.reserveCapacity(bindings.count)
        for (slot, binding) in bindings.enumerated() {
            targetGains[slot] = min(max(binding.initialGain, 0), 1)
            trackGroupIndices[slot] = binding.groupIndex
            slotMap[binding.trackID] = slot
        }
        self.slotByTrackID = slotMap

        var groupMap: [String: Int] = [:]
        groupMap.reserveCapacity(groupNames.count)
        for (index, name) in groupNames.enumerated() where groupMap[name] == nil {
            groupMap[name] = index
        }
        self.groupIndexByName = groupMap
    }

    deinit {
        targetGains.deallocate()
        trackLevels.deallocate()
        trackGroupIndices.deallocate()
        groupLevels.deallocate()
    }

    // MARK: - Thread de áudio

    /// Thread de áudio (`prepare`, fora do tempo real): copia ganho alvo e estado da medição.
    func prepareSnapshot(slot: Int) -> StemsTrackControlSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return makeSnapshotLocked(slot: slot)
    }

    /// Thread de áudio (`process`): tenta copiar controles sem esperar.
    /// Retorna `nil` se a interface estiver atualizando ganhos neste instante; o tap mantém
    /// a cópia anterior por um buffer sem travar o áudio.
    func trySnapshot(slot: Int) -> StemsTrackControlSnapshot? {
        guard lock.tryLock() else { return nil }
        defer { lock.unlock() }
        return makeSnapshotLocked(slot: slot)
    }

    /// Thread de áudio (`process`): publica o nível RMS medido desta faixa e atualiza o nível
    /// agregado do grupo correspondente sem esperar pelo lock.
    func tryPublishTrackLevel(_ rms: Float, slot: Int) {
        guard slot >= 0, slot < trackCount, rms.isFinite else { return }
        guard lock.tryLock() else { return }
        defer { lock.unlock() }

        let clamped = max(0, rms)
        trackLevels[slot] = clamped
        let groupIndex = trackGroupIndices[slot]
        if groupIndex >= 0, groupIndex < groupNames.count {
            recomputeGroupLevelLocked(groupIndex)
        }
    }

    /// Chamar com `lock` retido.
    private func makeSnapshotLocked(slot: Int) -> StemsTrackControlSnapshot {
        guard slot >= 0, slot < trackCount else {
            return StemsTrackControlSnapshot(targetGain: 0, metering: _meteringEnabled)
        }
        return StemsTrackControlSnapshot(targetGain: targetGains[slot], metering: _meteringEnabled)
    }

    /// Chamar com `lock` retido: combina os stems do grupo pela soma quadrática (RMS energético),
    /// limitada em `0...1` para leitura direta por medidores.
    private func recomputeGroupLevelLocked(_ groupIndex: Int) {
        var sumSquares: Float = 0
        for i in 0..<trackCount where trackGroupIndices[i] == groupIndex {
            let level = trackLevels[i]
            sumSquares += level * level
        }
        groupLevels[groupIndex] = min(1, Foundation.sqrt(sumSquares))
    }

    // MARK: - Interface / controle

    var meteringEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _meteringEnabled
        }
        set {
            lock.lock()
            _meteringEnabled = newValue
            if !newValue {
                if trackCount > 0 {
                    trackLevels.update(repeating: 0, count: trackCount)
                }
                if !groupNames.isEmpty {
                    groupLevels.update(repeating: 0, count: groupNames.count)
                }
            }
            lock.unlock()
        }
    }

    /// Atualiza os ganhos alvo de todas as faixas de uma só vez.
    /// Faixas ausentes em `gainsByTrackID` (por exemplo, não mapeadas pelo manifesto) recebem 0.
    func updateTargetGains(_ gainsByTrackID: [CMPersistentTrackID: Float]) {
        lock.lock()
        for (trackID, slot) in slotByTrackID {
            let value = gainsByTrackID[trackID] ?? 0
            targetGains[slot] = min(max(value, 0), 1)
        }
        lock.unlock()
    }

    func setTargetGain(_ value: Float, forTrackID trackID: CMPersistentTrackID) {
        guard let slot = slotByTrackID[trackID] else { return }
        lock.lock()
        targetGains[slot] = min(max(value, 0), 1)
        lock.unlock()
    }

    func targetGain(forTrackID trackID: CMPersistentTrackID) -> Float? {
        guard let slot = slotByTrackID[trackID] else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return targetGains[slot]
    }

    func slot(forTrackID trackID: CMPersistentTrackID) -> Int? {
        slotByTrackID[trackID]
    }

    func readTrackLevel(forTrackID trackID: CMPersistentTrackID) -> Float {
        guard let slot = slotByTrackID[trackID] else { return 0 }
        lock.lock()
        defer { lock.unlock() }
        return trackLevels[slot]
    }

    func readGroupLevel(for groupName: String) -> Float {
        guard let index = groupIndexByName[groupName] else { return 0 }
        lock.lock()
        defer { lock.unlock() }
        return groupLevels[index]
    }

    func readGroupLevels() -> [String: Float] {
        lock.lock()
        defer { lock.unlock() }
        var result: [String: Float] = [:]
        result.reserveCapacity(groupNames.count)
        for (index, name) in groupNames.enumerated() {
            result[name] = groupLevels[index]
        }
        return result
    }

    func resetLevels() {
        lock.lock()
        if trackCount > 0 {
            trackLevels.update(repeating: 0, count: trackCount)
        }
        if !groupNames.isEmpty {
            groupLevels.update(repeating: 0, count: groupNames.count)
        }
        lock.unlock()
    }
}

/// Constrói um único `AVMutableAudioMix` com um `MTAudioProcessingTap` por faixa da composição
/// de stems, aplicando ganho com rampa linear por buffer (`vDSP_vrampmul`) e medição RMS (`vDSP_rmsqv`).
enum StemsMixerTap {
    private final class TapContext {
        let state: StemsMixerState
        let slot: Int
        /// Daqui para baixo, só lido e escrito na thread de áudio deste tap (`prepare` e `process`).
        var channelCount = 0
        /// Formato esperado pelo tap (Float32 Linear PCM). Outro formato passa sem alteração.
        var formatOK = false
        var snapshot = StemsTrackControlSnapshot()
        var appliedGain: Float = 1

        init(state: StemsMixerState, slot: Int) {
            self.state = state
            self.slot = slot
        }
    }

    /// Monta o estado compartilhado e atribui um único `AVMutableAudioMix` em `item.audioMix`
    /// com um `MTAudioProcessingTap` por faixa única de áudio.
    static func configureAudioMix(
        for item: AVPlayerItem,
        manifest: StemsManifest,
        compositionTracks: [Int: AVMutableCompositionTrack]
    ) -> StemsMixerState {
        var entries: [(track: AVAssetTrack, groupIndex: Int, initialGain: Float)] = []
        var assignedTrackIDs = Set<CMPersistentTrackID>()
        entries.reserveCapacity(compositionTracks.count)
        assignedTrackIDs.reserveCapacity(compositionTracks.count)

        let groupNames = manifest.grupos.map(\.nome)
        for (groupIndex, group) in manifest.grupos.enumerated() {
            for stem in group.stems {
                guard let track = compositionTracks[stem.faixa],
                      assignedTrackIDs.insert(track.trackID).inserted else { continue }
                entries.append((track: track, groupIndex: groupIndex, initialGain: 1))
            }
        }

        // Qualquer faixa de áudio da composição não mapeada pelo manifesto recebe ganho 0
        // no estado do tap para não vazar áudio em volume cheio.
        for track in compositionTracks.values where assignedTrackIDs.insert(track.trackID).inserted {
            entries.append((track: track, groupIndex: -1, initialGain: 0))
        }
        if let composition = item.asset as? AVComposition {
            for track in composition.tracks where track.mediaType == .audio && assignedTrackIDs.insert(track.trackID).inserted {
                entries.append((track: track, groupIndex: -1, initialGain: 0))
            }
        }

        let bindings = entries.map {
            StemsMixerState.TrackBinding(
                trackID: $0.track.trackID,
                groupIndex: $0.groupIndex,
                initialGain: $0.initialGain
            )
        }
        let state = StemsMixerState(bindings: bindings, groupNames: groupNames)

        let audioMix = AVMutableAudioMix()
        var params: [AVMutableAudioMixInputParameters] = []
        params.reserveCapacity(entries.count)
        for (slot, entry) in entries.enumerated() {
            if let inputParams = makeInputParameters(for: entry.track, state: state, slot: slot) {
                params.append(inputParams)
            } else {
                // Fallback defensivo caso a criação do tap falhe: ainda garante silêncio em faixas não mapeadas.
                let fallback = AVMutableAudioMixInputParameters(track: entry.track)
                fallback.setVolume(entry.initialGain, at: .zero)
                params.append(fallback)
            }
        }
        audioMix.inputParameters = params
        item.audioMix = audioMix
        return state
    }

    static func makeInputParameters(
        for track: AVAssetTrack,
        state: StemsMixerState,
        slot: Int
    ) -> AVMutableAudioMixInputParameters? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(TapContext(state: state, slot: slot)).toOpaque(),
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<TapContext>.fromOpaque(storage).release()
            },
            prepare: { tap, _, processingFormat in
                let storage = MTAudioProcessingTapGetStorage(tap)
                let context = Unmanaged<TapContext>.fromOpaque(storage).takeUnretainedValue()
                let format = processingFormat.pointee
                context.channelCount = Int(format.mChannelsPerFrame)
                context.formatOK = format.mFormatID == kAudioFormatLinearPCM
                    && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                    && format.mBitsPerChannel == 32
                let snap = context.state.prepareSnapshot(slot: context.slot)
                context.snapshot = snap
                context.appliedGain = snap.targetGain
            },
            unprepare: nil,
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap,
                    numberFrames,
                    bufferListInOut,
                    flagsOut,
                    nil,
                    numberFramesOut
                )
                guard status == noErr else { return }

                let storage = MTAudioProcessingTapGetStorage(tap)
                let context = Unmanaged<TapContext>.fromOpaque(storage).takeUnretainedValue()
                guard context.formatOK else { return }

                if let fresh = context.state.trySnapshot(slot: context.slot) {
                    context.snapshot = fresh
                }
                let snap = context.snapshot
                let start = context.appliedGain
                let target = snap.targetGain
                guard start != 1 || target != 1 || snap.metering else { return }

                let framesOut = Int(numberFramesOut.pointee)
                guard framesOut > 0 else { return }

                let result = processAudioBufferList(
                    bufferListInOut,
                    framesOut: framesOut,
                    fallbackChannelCount: context.channelCount,
                    startGain: start,
                    targetGain: target,
                    measureRMS: snap.metering
                )
                if result.processedFrames > 0 {
                    context.appliedGain = target
                }
                if let rms = result.rms {
                    context.state.tryPublishTrackLevel(rms, slot: context.slot)
                }
            }
        )

        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        guard err == noErr, let tap else {
            Unmanaged<TapContext>.fromOpaque(callbacks.clientInfo!).release()
            return nil
        }

        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        return params
    }

    struct ProcessResult {
        let processedFrames: Int
        let rms: Float?
    }

    /// Thread de áudio: aplica rampa linear (`vDSP_vrampmul`) ou ganho constante em todos os canais
    /// do `AudioBufferList` e calcula o RMS real pós-ganho (`vDSP_rmsqv`) quando `measureRMS` está ativo.
    static func processAudioBufferList(
        _ bufferList: UnsafeMutablePointer<AudioBufferList>,
        framesOut: Int,
        fallbackChannelCount: Int,
        startGain: Float,
        targetGain: Float,
        measureRMS: Bool
    ) -> ProcessResult {
        guard framesOut > 0 else {
            return ProcessResult(processedFrames: 0, rms: nil)
        }

        var processedFrames = 0
        var sumSquares: Float = 0
        var measuredChannels = 0
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)

        if buffers.count > 1 {
            // Não intercalado: um buffer por canal (formato padrão do tap: Float32)
            for buf in buffers {
                guard let ptr = buf.mData else { continue }
                let count = min(Int(buf.mDataByteSize) / MemoryLayout<Float>.size, framesOut)
                guard count > 0 else { continue }
                let samples = ptr.assumingMemoryBound(to: Float.self)
                applyGain(start: startGain, target: targetGain, samples: samples, stride: 1, frames: count)
                processedFrames = max(processedFrames, count)
                if measureRMS {
                    var chRms: Float = 0
                    vDSP_rmsqv(samples, 1, &chRms, vDSP_Length(count))
                    sumSquares += chRms * chRms
                    measuredChannels += 1
                }
            }
        } else if let buf = buffers.first, let raw = buf.mData {
            // Mono ou intercalado (Float32)
            let chCount = max(Int(buf.mNumberChannels), fallbackChannelCount)
            guard chCount > 0 else {
                return ProcessResult(processedFrames: 0, rms: nil)
            }
            let floatCount = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            let frames = min(floatCount / chCount, framesOut)
            guard frames > 0 else {
                return ProcessResult(processedFrames: 0, rms: nil)
            }
            let samples = raw.assumingMemoryBound(to: Float.self)
            for ch in 0..<chCount {
                applyGain(start: startGain, target: targetGain, samples: samples + ch, stride: chCount, frames: frames)
                if measureRMS {
                    var chRms: Float = 0
                    vDSP_rmsqv(samples + ch, vDSP_Stride(chCount), &chRms, vDSP_Length(frames))
                    sumSquares += chRms * chRms
                    measuredChannels += 1
                }
            }
            processedFrames = frames
        }

        let rms: Float? = (measureRMS && measuredChannels > 0)
            ? Foundation.sqrt(sumSquares / Float(measuredChannels))
            : nil
        return ProcessResult(processedFrames: processedFrames, rms: rms)
    }

    /// Thread de áudio: aplica o ganho `target` com rampa linear a partir de `start` (`vDSP_vrampmul`)
    /// quando houve mudança, evitando degraus de amplitude e cliques no meio do áudio.
    static func applyGain(
        start: Float,
        target: Float,
        samples: UnsafeMutablePointer<Float>,
        stride: Int,
        frames: Int
    ) {
        guard frames > 0 else { return }
        if start == target {
            if target == 1 { return }
            if target == 0 {
                if stride == 1 {
                    vDSP_vclr(samples, 1, vDSP_Length(frames))
                } else {
                    var zero: Float = 0
                    vDSP_vfill(&zero, samples, vDSP_Stride(stride), vDSP_Length(frames))
                }
                return
            }
            var g = target
            vDSP_vsmul(samples, vDSP_Stride(stride), &g, samples, vDSP_Stride(stride), vDSP_Length(frames))
            return
        }
        var rampStart = start
        var step = (target - start) / Float(frames)
        vDSP_vrampmul(samples, vDSP_Stride(stride), &rampStart, &step, samples, vDSP_Stride(stride), vDSP_Length(frames))
    }
}
