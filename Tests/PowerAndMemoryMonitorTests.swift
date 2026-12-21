import AVFoundation
import os
import UIKit
import XCTest
@testable import Octo

final class PowerAndMemoryMonitorTests: XCTestCase {
    private var tempURLs: [URL] = []
    private var savedMode: String?
    private var savedCrashFlag = false
    private var savedVolumeBoostDB: Any?

    override func setUp() {
        super.setUp()
        savedMode = UserDefaults.standard.string(forKey: "s714.mode")
        savedCrashFlag = UserDefaults.standard.bool(forKey: "s714.connecting3D")
        savedVolumeBoostDB = UserDefaults.standard.object(forKey: "volumeBoostDB")
        UserDefaults.standard.set(Surround714Player.Mode.system.rawValue, forKey: "s714.mode")
        UserDefaults.standard.set(false, forKey: "s714.connecting3D")
        UserDefaults.standard.set(0, forKey: "volumeBoostDB")
    }

    override func tearDown() {
        for url in tempURLs {
            try? FileManager.default.removeItem(at: url)
        }
        tempURLs.removeAll()
        if let savedMode {
            UserDefaults.standard.set(savedMode, forKey: "s714.mode")
        } else {
            UserDefaults.standard.removeObject(forKey: "s714.mode")
        }
        UserDefaults.standard.set(savedCrashFlag, forKey: "s714.connecting3D")
        if let savedVolumeBoostDB {
            UserDefaults.standard.set(savedVolumeBoostDB, forKey: "volumeBoostDB")
        } else {
            UserDefaults.standard.removeObject(forKey: "volumeBoostDB")
        }
        super.tearDown()
    }

    // MARK: - Helpers

    @MainActor
    private final class MockPowerClient: PowerAndMemoryClient {
        var receivedProfiles: [PowerProfile] = []
        var memoryWarningCount = 0

        func powerProfileDidChange(_ profile: PowerProfile) {
            receivedProfiles.append(profile)
        }

        func handleMemoryWarning() {
            memoryWarningCount += 1
        }
    }

    private func makeTempDir(prefix: String = "PowerMonitorTests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempURLs.append(dir)
        return dir
    }

    private func makeFormat(channels: AVAudioChannelCount, sampleRate: Double) throws -> AVAudioFormat {
        let tag: AudioChannelLayoutTag
        switch channels {
        case 2: tag = kAudioChannelLayoutTag_Stereo
        case 4: tag = kAudioChannelLayoutTag_Quadraphonic
        case 8: tag = kAudioChannelLayoutTag_MPEG_7_1_A
        case 12: tag = kAudioChannelLayoutTag_Atmos_7_1_4
        default: tag = kAudioChannelLayoutTag_DiscreteInOrder | channels
        }
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: tag))
        return AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
    }

    private func makeTempAudioFile(
        channels: AVAudioChannelCount,
        sampleRate: Double = 48_000,
        frames: AVAudioFrameCount = 4096
    ) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("power-test-\(UUID().uuidString).caf")
        tempURLs.append(url)
        let format = try makeFormat(channels: channels, sampleRate: sampleRate)
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
            throw NSError(domain: "PowerAndMemoryMonitorTests", code: 1)
        }
        buffer.frameLength = frames
        if let channelData = buffer.floatChannelData {
            for c in 0..<Int(channels) {
                for i in 0..<Int(frames) {
                    channelData[c][i] = 0.2
                }
            }
        }
        try file.write(from: buffer)
        return url
    }

    private func makeValid714Reader() throws -> Merged714Reader {
        let baseURL = try makeTempAudioFile(channels: 8)
        let heightsURL = try makeTempAudioFile(channels: 4)
        return try Merged714Reader(base: baseURL, heights: heightsURL, chunk: 2048)
    }

    private func make714Pair() -> Surround714Pair {
        let base = DriveItem(id: "base-pw", name: "Track [7.1.4 base].flac", mimeType: "audio/flac", size: 1024, folderName: nil)
        let heights = DriveItem(id: "heights-pw", name: "Track [7.1.4 alturas].flac", mimeType: "audio/flac", size: 512, folderName: nil)
        return Surround714Pair(key: "Track", base: base, heights: heights)
    }

    private func makeLoadedStems(for track: StemsTrack, duration: Double = 120) -> StemsPlayer.LoadedStems {
        let composition = AVMutableComposition()
        var tracks: [Int: AVMutableCompositionTrack] = [:]
        if let compTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            tracks[0] = compTrack
        }
        let stem = StemsManifest.Stem(id: "stem-0", nome: "Voz", faixa: 0, db: nil)
        let manifest = StemsManifest(versao: 1, grupos: [StemsManifest.Group(nome: "Voz", stems: [stem])], descartados: nil)
        return StemsPlayer.LoadedStems(
            track: track,
            manifest: manifest,
            compositionTracks: tracks,
            duration: duration,
            item: AVPlayerItem(asset: composition)
        )
    }

    private func makeImageData(side: Int, color: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let image = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        return image.pngData() ?? Data()
    }

    @MainActor
    private func makeIsolatedMonitor(
        isLowPowerModeEnabled: Bool = false,
        thermalState: ProcessInfo.ThermalState = .nominal,
        notificationCenter: NotificationCenter = NotificationCenter(),
        reportStore: MetricKitReportStore? = nil
    ) throws -> PowerAndMemoryMonitor {
        let store = try reportStore ?? MetricKitReportStore(directory: makeTempDir(prefix: "MetricKit"))
        return PowerAndMemoryMonitor(
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            thermalState: thermalState,
            notificationCenter: notificationCenter,
            lowPowerModeProvider: { isLowPowerModeEnabled },
            thermalStateProvider: { thermalState },
            reportStore: store,
            registerWithMetricKit: false
        )
    }

    // MARK: - PowerProfile & Monitor

    func testPowerProfileResolutionCoversAllThermalAndLowPowerCombinations() {
        XCTAssertEqual(PowerProfile.resolve(isLowPowerModeEnabled: false, thermalState: .nominal), .normal)
        XCTAssertEqual(PowerProfile.resolve(isLowPowerModeEnabled: false, thermalState: .fair), .normal)
        XCTAssertEqual(PowerProfile.resolve(isLowPowerModeEnabled: true, thermalState: .nominal), .reduced)
        XCTAssertEqual(PowerProfile.resolve(isLowPowerModeEnabled: true, thermalState: .fair), .reduced)
        XCTAssertEqual(PowerProfile.resolve(isLowPowerModeEnabled: false, thermalState: .serious), .reduced)
        XCTAssertEqual(PowerProfile.resolve(isLowPowerModeEnabled: true, thermalState: .serious), .reduced)
        XCTAssertEqual(PowerProfile.resolve(isLowPowerModeEnabled: false, thermalState: .critical), .critical)
        XCTAssertEqual(PowerProfile.resolve(isLowPowerModeEnabled: true, thermalState: .critical), .critical)
    }

    @MainActor
    func testMonitorReactsToSystemNotificationsAndTestSeamsAndDropsWeakClients() throws {
        let center = NotificationCenter()
        var simulatedLowPower = false
        var simulatedThermal: ProcessInfo.ThermalState = .nominal
        let store = MetricKitReportStore(directory: try makeTempDir(prefix: "MonitorNotif"))

        let monitor = PowerAndMemoryMonitor(
            isLowPowerModeEnabled: false,
            thermalState: .nominal,
            notificationCenter: center,
            lowPowerModeProvider: { simulatedLowPower },
            thermalStateProvider: { simulatedThermal },
            reportStore: store,
            registerWithMetricKit: false
        )

        var client: MockPowerClient? = MockPowerClient()
        monitor.register(client!)
        XCTAssertEqual(monitor.profile, .normal)
        XCTAssertEqual(monitor.registeredClientCountForTesting, 1)

        // Notificação de Modo Pouca Energia -> .reduced
        simulatedLowPower = true
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertEqual(monitor.profile, .reduced)
        XCTAssertEqual(client?.receivedProfiles, [.reduced])

        // Transição repetida é idempotente.
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertEqual(client?.receivedProfiles, [.reduced])

        // Notificação de estado térmico crítico -> .critical
        simulatedThermal = .critical
        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        XCTAssertEqual(monitor.profile, .critical)
        XCTAssertEqual(client?.receivedProfiles, [.reduced, .critical])

        // Notificação de aviso de memória -> dispara handleMemoryWarning
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(monitor.memoryWarningCount, 1)
        XCTAssertEqual(client?.memoryWarningCount, 1)

        // Retorno ao normal via seam direto.
        monitor.setPowerState(isLowPowerModeEnabled: false, thermalState: .nominal)
        XCTAssertEqual(monitor.profile, .normal)
        XCTAssertEqual(client?.receivedProfiles, [.reduced, .critical, .normal])

        // Cliente desalocado é descartado sem reter ciclo.
        client = nil
        monitor.setThermalState(.serious)
        XCTAssertEqual(monitor.registeredClientCountForTesting, 0)
    }

    // MARK: - AudioPlayerManager

    @MainActor
    func testAudioPlayerManagerAdaptsMeteringAndClockIntervalsAcrossPowerProfiles() throws {
        let lifecycle = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let monitor = try makeIsolatedMonitor()
        let manager = AudioPlayerManager(lifecycle: lifecycle, powerMonitor: monitor)

        let url = try makeTempAudioFile(channels: 2, frames: 96_000)
        let track = DriveItem(id: "track-pw-1", name: "Teste.caf", mimeType: "audio/x-caf", size: 1024, folderName: nil)
        let avPlayer = AVQueuePlayer(items: [AVPlayerItem(url: url)])

        manager.attachPlayerForTesting(avPlayer, track: track, duration: 2.0)
        manager.beginMetering()
        manager.setPlayingForTesting(true)

        XCTAssertTrue(manager.isPlaying)
        XCTAssertTrue(manager.isMeterTimerActiveForTesting)
        XCTAssertTrue(manager.isTapMeteringEnabledForTesting)
        XCTAssertEqual(manager.activeMeterIntervalForTesting ?? 0, 1.0 / 15.0, accuracy: 0.001)
        XCTAssertEqual(manager.activeTimeObserverIntervalForTesting ?? 0, 0.5, accuracy: 0.001)
        XCTAssertTrue(monitor.activePlaybackSourcesForTesting.contains(.mainPlayer))

        // Modo Pouca Energia -> metering reduz para 5 Hz, relógio para 1,0 s; áudio segue tocando.
        monitor.setLowPowerModeEnabled(true)
        XCTAssertTrue(manager.isPlaying)
        XCTAssertTrue(manager.isMeterTimerActiveForTesting)
        XCTAssertEqual(manager.activeMeterIntervalForTesting ?? 0, 1.0 / 5.0, accuracy: 0.001)
        XCTAssertEqual(manager.activeTimeObserverIntervalForTesting ?? 0, 1.0, accuracy: 0.001)

        // Térmico crítico -> metering suspenso e limpo, relógio em 2,0 s; áudio nunca pausa.
        manager.meter.update([0.8, 0.7])
        monitor.setThermalState(.critical)
        XCTAssertTrue(manager.isPlaying)
        XCTAssertFalse(manager.isMeterTimerActiveForTesting)
        XCTAssertFalse(manager.isTapMeteringEnabledForTesting)
        XCTAssertTrue(manager.meter.levels.isEmpty)
        XCTAssertEqual(manager.activeTimeObserverIntervalForTesting ?? 0, 2.0, accuracy: 0.001)

        // Retorno ao normal restaura 15 Hz e 0,5 s.
        monitor.setPowerState(isLowPowerModeEnabled: false, thermalState: .nominal)
        XCTAssertTrue(manager.isMeterTimerActiveForTesting)
        XCTAssertTrue(manager.isTapMeteringEnabledForTesting)
        XCTAssertEqual(manager.activeMeterIntervalForTesting ?? 0, 1.0 / 15.0, accuracy: 0.001)
        XCTAssertEqual(manager.activeTimeObserverIntervalForTesting ?? 0, 0.5, accuracy: 0.001)

        manager.setPlayingForTesting(false)
        XCTAssertFalse(monitor.activePlaybackSourcesForTesting.contains(.mainPlayer))
    }

    // MARK: - Surround714Player & Surround714Decoder

    @MainActor
    func testSurround714AdaptsDecoderLevelIntervalMeteringAndClockTimer() throws {
        let lifecycle = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let monitor = try makeIsolatedMonitor()
        let player = Surround714Player(lifecycle: lifecycle, powerMonitor: monitor)
        player.engineStarter = { _ in }

        let reader = try makeValid714Reader()
        player.finishLoading(make714Pair(), reader: reader, autoplay: true)
        player.beginMetering()

        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.isMeteringActiveForTesting)
        XCTAssertTrue(player.decoderForTesting.isMeteringEnabled)
        XCTAssertEqual(player.decoderForTesting.currentLevelPushInterval, 1.0 / 15.0, accuracy: 0.001)
        XCTAssertEqual(player.activeTimerIntervalForTesting ?? 0, 0.25, accuracy: 0.001)
        XCTAssertTrue(monitor.activePlaybackSourcesForTesting.contains(.surround714))

        // Térmico `.serious` (econômico) -> 5 Hz no decoder e 0,5 s no relógio.
        monitor.setThermalState(.serious)
        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.isMeteringActiveForTesting)
        XCTAssertEqual(player.decoderForTesting.currentLevelPushInterval, 1.0 / 5.0, accuracy: 0.001)
        XCTAssertEqual(player.activeTimerIntervalForTesting ?? 0, 0.5, accuracy: 0.001)

        // Térmico `.critical` -> suspende metering, limpa níveis e amplia relógio para 1,0 s sem pausar áudio.
        player.meter.update(Array(repeating: 0.6, count: 12))
        monitor.setThermalState(.critical)
        XCTAssertTrue(player.isPlaying)
        XCTAssertFalse(player.isMeteringActiveForTesting)
        XCTAssertFalse(player.decoderForTesting.isMeteringEnabled)
        XCTAssertTrue(player.meter.levels.isEmpty)
        XCTAssertEqual(player.activeTimerIntervalForTesting ?? 0, 1.0, accuracy: 0.001)

        // Volta ao `.nominal` -> restaura 15 Hz e 0,25 s.
        monitor.setThermalState(.nominal)
        XCTAssertTrue(player.isMeteringActiveForTesting)
        XCTAssertTrue(player.decoderForTesting.isMeteringEnabled)
        XCTAssertEqual(player.decoderForTesting.currentLevelPushInterval, 1.0 / 15.0, accuracy: 0.001)
        XCTAssertEqual(player.activeTimerIntervalForTesting ?? 0, 0.25, accuracy: 0.001)
    }

    // MARK: - StemsPlayer

    @MainActor
    func testStemsPlayerAdaptsPeriodicTimeObserverAndMixApplyInterval() async throws {
        let lifecycle = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let monitor = try makeIsolatedMonitor()
        let item = DriveItem(id: "stems-pw-1", name: "Musica [stems].m4a", mimeType: "audio/mp4", size: 1024, folderName: nil)
        let track = StemsTrack(item: item)
        let loaded = makeLoadedStems(for: track)

        let player = StemsPlayer(lifecycle: lifecycle, powerMonitor: monitor) { _ in loaded }
        player.play(track, in: [track])
        await Task.yield()
        await Task.yield()

        XCTAssertTrue(player.isReady)
        XCTAssertEqual(player.activeTimeObserverIntervalForTesting ?? 0, 0.25, accuracy: 0.001)
        XCTAssertEqual(player.currentMixApplyIntervalForTesting, 1.0 / 30.0, accuracy: 0.001)

        monitor.setLowPowerModeEnabled(true)
        XCTAssertEqual(player.activeTimeObserverIntervalForTesting ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(player.currentMixApplyIntervalForTesting, 1.0 / 15.0, accuracy: 0.001)

        monitor.setThermalState(.critical)
        XCTAssertEqual(player.activeTimeObserverIntervalForTesting ?? 0, 1.0, accuracy: 0.001)
        XCTAssertEqual(player.currentMixApplyIntervalForTesting, 1.0 / 10.0, accuracy: 0.001)

        monitor.setPowerState(isLowPowerModeEnabled: false, thermalState: .nominal)
        XCTAssertEqual(player.activeTimeObserverIntervalForTesting ?? 0, 0.25, accuracy: 0.001)
        XCTAssertEqual(player.currentMixApplyIntervalForTesting, 1.0 / 30.0, accuracy: 0.001)
    }

    // MARK: - ComparePlayer

    @MainActor
    func testComparePlayerAdaptsPeriodicClockObserverAcrossPowerProfiles() async throws {
        let lifecycle = PlaybackLifecycleCoordinator(isForeground: true, notificationCenter: NotificationCenter())
        let monitor = try makeIsolatedMonitor()
        let compare = ComparePlayer(lifecycle: lifecycle, powerMonitor: monitor)

        let urlA = try makeTempAudioFile(channels: 2, frames: 48_000)
        let urlB = try makeTempAudioFile(channels: 2, frames: 96_000)
        await compare.load(urls: [urlA, urlB])

        XCTAssertEqual(compare.activeClockIntervalForTesting ?? 0, 0.25, accuracy: 0.001)

        monitor.setLowPowerModeEnabled(true)
        XCTAssertEqual(compare.activeClockIntervalForTesting ?? 0, 0.5, accuracy: 0.001)

        monitor.setThermalState(.critical)
        XCTAssertEqual(compare.activeClockIntervalForTesting ?? 0, 1.0, accuracy: 0.001)

        monitor.setPowerState(isLowPowerModeEnabled: false, thermalState: .nominal)
        XCTAssertEqual(compare.activeClockIntervalForTesting ?? 0, 0.25, accuracy: 0.001)

        compare.stop()
        XCTAssertNil(compare.activeClockIntervalForTesting)
    }

    // MARK: - ArtworkStore

    @MainActor
    func testArtworkStoreReducesLimitAndEvictsOnCriticalThermalAndMemoryWarning() async throws {
        let dir = try makeTempDir(prefix: "ArtworkPower")
        let jpeg = MetadataExtractor.compressArtwork(makeImageData(side: 600, color: .systemTeal))
        try jpeg.write(to: dir.appendingPathComponent("cover.jpg"), options: .atomic)

        let baseLimit = 40 * 1024 * 1024
        let store = ArtworkStore(
            directory: dir,
            costLimit: baseLimit,
            notificationCenter: NotificationCenter()
        )
        let monitor = try makeIsolatedMonitor()
        monitor.register(store)

        _ = await store.loadImage(for: "cover.jpg", size: .thumb)
        _ = await store.loadImage(for: "cover.jpg", size: .full)
        XCTAssertEqual(store.totalCostLimit, baseLimit)
        XCTAssertNotNil(store.cachedImage(for: "cover.jpg", size: .thumb))
        XCTAssertNotNil(store.cachedImage(for: "cover.jpg", size: .full))

        // Modo econômico reduz o limite para 50%.
        monitor.setLowPowerModeEnabled(true)
        XCTAssertEqual(store.totalCostLimit, baseLimit / 2)

        // Estado térmico crítico reduz o limite para 25% e descarta capas decodificadas.
        monitor.setThermalState(.critical)
        XCTAssertEqual(store.totalCostLimit, baseLimit / 4)
        XCTAssertNil(store.cachedImage(for: "cover.jpg", size: .thumb))
        XCTAssertNil(store.cachedImage(for: "cover.jpg", size: .full))

        // Volta ao normal restaura o limite base.
        monitor.setPowerState(isLowPowerModeEnabled: false, thermalState: .nominal)
        XCTAssertEqual(store.totalCostLimit, baseLimit)

        // Aviso de memória pelo coordenador também limpa o cache.
        _ = await store.loadImage(for: "cover.jpg", size: .thumb)
        XCTAssertNotNil(store.cachedImage(for: "cover.jpg", size: .thumb))
        monitor.simulateMemoryWarning()
        XCTAssertNil(store.cachedImage(for: "cover.jpg", size: .thumb))
    }

    // MARK: - MetricKitReportStore & Persistência Local

    @MainActor
    func testMetricKitPayloadsPersistOffMainThreadAndEnforceFileLimit() throws {
        let dir = try makeTempDir(prefix: "MetricKitCount")
        let store = MetricKitReportStore(directory: dir, maxFiles: 3, maxTotalBytes: 1024 * 1024)
        let monitor = try makeIsolatedMonitor(reportStore: store)

        let offMainFlags = OSAllocatedUnfairLock(initialState: [Bool]())
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        for i in 0..<5 {
            let payload = Data("{\"seq\":\(i),\"kind\":\"\(i % 2 == 0 ? "metric" : "diagnostic")\"}".utf8)
            let stamp = baseDate.addingTimeInterval(Double(i))
            if i % 2 == 0 {
                monitor.ingestMetricPayloadJSON(payload, timestamp: stamp) { _ in
                    offMainFlags.withLock { $0.append(!Thread.isMainThread) }
                }
            } else {
                monitor.ingestDiagnosticPayloadJSON(payload, timestamp: stamp) { _ in
                    offMainFlags.withLock { $0.append(!Thread.isMainThread) }
                }
            }
        }

        store.waitForPendingWrites()

        let flags = offMainFlags.withLock { $0 }
        XCTAssertEqual(flags.count, 5)
        XCTAssertTrue(flags.allSatisfy { $0 }, "Gravações do MetricKit nunca devem ocorrer na thread principal")

        let retained = store.storedReportURLs()
        XCTAssertEqual(retained.count, 3, "Política de retenção deve manter no máximo 3 arquivos")

        // Verifica nomes estritamente técnicos e JSON íntegro.
        for url in retained {
            let name = url.lastPathComponent
            XCTAssertTrue(name.hasPrefix("metric-") || name.hasPrefix("diagnostic-"))
            XCTAssertTrue(name.hasSuffix(".json"))
            let data = try Data(contentsOf: url)
            let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNotNil(obj["seq"])
        }
    }

    @MainActor
    func testMetricKitReportStoreEnforcesTotalByteLimit() throws {
        let dir = try makeTempDir(prefix: "MetricKitBytes")
        let store = MetricKitReportStore(directory: dir, maxFiles: 14, maxTotalBytes: 120)
        let monitor = try makeIsolatedMonitor(reportStore: store)

        let chunk = Data(repeating: UInt8(ascii: "a"), count: 70)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_100)

        for i in 0..<3 {
            monitor.ingestMetricPayloadJSON(chunk, timestamp: baseDate.addingTimeInterval(Double(i)))
        }
        store.waitForPendingWrites()

        let retained = store.storedReportURLs()
        XCTAssertEqual(retained.count, 1, "Com teto de 120 bytes e arquivos de 70 bytes, apenas 1 deve ser mantido")
        let totalSize = try retained.reduce(0) { acc, url in
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            return acc + size
        }
        XCTAssertLessThanOrEqual(totalSize, 120)
    }
}
