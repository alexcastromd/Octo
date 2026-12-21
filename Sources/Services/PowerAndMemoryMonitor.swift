import Foundation
import MetricKit
import os
import UIKit

/// Perfil energético derivado do Modo Pouca Energia e do estado térmico do iOS.
/// Ajusta cadências de metering, observadores de relógio e limite de cache sem
/// jamais pausar ou degradar a qualidade sonora da reprodução.
enum PowerProfile: String, Equatable, Sendable, CaseIterable {
    /// Operação padrão: aparelho frio/nominal e fora do Modo Pouca Energia.
    case normal
    /// Modo econômico: Modo Pouca Energia ativo ou estado térmico `.serious`.
    case reduced
    /// Estresse térmico crítico (`.critical`): suspende metering e reduz cache de capas.
    case critical

    static func resolve(
        isLowPowerModeEnabled: Bool,
        thermalState: ProcessInfo.ThermalState
    ) -> PowerProfile {
        switch thermalState {
        case .critical:
            return .critical
        case .serious:
            return .reduced
        case .nominal, .fair:
            return isLowPowerModeEnabled ? .reduced : .normal
        @unknown default:
            return isLowPowerModeEnabled ? .reduced : .normal
        }
    }

    /// Verdadeiro quando o metering em tempo real deve ser suspenso para aliviar CPU/aquecimento.
    var isMeteringSuspended: Bool {
        self == .critical
    }

    /// Intervalo do `meterTimer` em `AudioPlayerManager` (`nil` = suspenso).
    /// 15 Hz no normal, 5 Hz no econômico e suspenso em `.critical`.
    var audioPlayerMeterInterval: TimeInterval? {
        switch self {
        case .normal: return 1.0 / 15.0
        case .reduced: return 1.0 / 5.0
        case .critical: return nil
        }
    }

    /// Intervalo do observador periódico de tempo em `AudioPlayerManager`.
    var audioPlayerTimeObserverInterval: TimeInterval {
        switch self {
        case .normal: return 0.5
        case .reduced: return 1.0
        case .critical: return 2.0
        }
    }

    /// Intervalo de publicação de níveis RMS em `Surround714Decoder` (`nil` = suspenso).
    var surround714MeterInterval: TimeInterval? {
        switch self {
        case .normal: return 1.0 / 15.0
        case .reduced: return 1.0 / 5.0
        case .critical: return nil
        }
    }

    /// Intervalo do `Timer` de relógio em `Surround714Player`.
    var surround714ClockInterval: TimeInterval {
        switch self {
        case .normal: return 0.25
        case .reduced: return 0.5
        case .critical: return 1.0
        }
    }

    /// Intervalo do observador periódico de tempo em `StemsPlayer`.
    var stemsTimeObserverInterval: TimeInterval {
        switch self {
        case .normal: return 0.25
        case .reduced: return 0.5
        case .critical: return 1.0
        }
    }

    /// Intervalo mínimo entre reconstruções de `AVMutableAudioMix` durante arrasto em `StemsPlayer`.
    var stemsMixApplyInterval: TimeInterval {
        switch self {
        case .normal: return 1.0 / 30.0
        case .reduced: return 1.0 / 15.0
        case .critical: return 1.0 / 10.0
        }
    }

    /// Intervalo do observador periódico de relógio em `ComparePlayer`.
    var compareTimeObserverInterval: TimeInterval {
        switch self {
        case .normal: return 0.25
        case .reduced: return 0.5
        case .critical: return 1.0
        }
    }

    /// Fator multiplicador aplicado ao limite base do cache em memória de `ArtworkStore`.
    var artworkCacheCostLimitFactor: Double {
        switch self {
        case .normal: return 1.0
        case .reduced: return 0.5
        case .critical: return 0.25
        }
    }
}

/// Origem da sessão de reprodução para correlação de intervalos no Instruments (`OSSignposter`).
enum PlaybackSessionSource: String, Sendable {
    case mainPlayer
    case surround714
    case stems
    case compare
}

/// Participante que reage a transições de perfil energético e avisos de memória do sistema.
@MainActor
protocol PowerAndMemoryClient: AnyObject {
    func powerProfileDidChange(_ profile: PowerProfile)
    func handleMemoryWarning()
}

extension PowerAndMemoryClient {
    func handleMemoryWarning() {}
}

/// Persistência local e rotacionada de relatórios `MetricKit` (`MXMetricPayload` e `MXDiagnosticPayload`).
/// Grava sempre fora da thread principal em um diretório dedicado do sandbox, sem dados pessoais
/// nem envio por rede, respeitando limite máximo de arquivos e teto total em bytes.
final class MetricKitReportStore: Sendable {
    enum PayloadKind: String, Sendable {
        case metric
        case diagnostic
    }

    /// Retenção padrão: últimos 14 relatórios ou teto de 5 MB (o que for atingido primeiro).
    static let defaultMaxFiles = 14
    static let defaultMaxTotalBytes = 5 * 1024 * 1024

    let directory: URL
    let maxFiles: Int
    let maxTotalBytes: Int

    private let ioQueue = DispatchQueue(
        label: "Octo.PowerAndMemoryMonitor.metricKitIO",
        qos: .utility
    )

    init(
        directory: URL = MetricKitReportStore.defaultDirectory(),
        maxFiles: Int = MetricKitReportStore.defaultMaxFiles,
        maxTotalBytes: Int = MetricKitReportStore.defaultMaxTotalBytes
    ) {
        self.directory = directory
        self.maxFiles = max(1, maxFiles)
        self.maxTotalBytes = max(1, maxTotalBytes)
    }

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("MetricKitReports", isDirectory: true)
    }

    /// Agenda a gravação atômica do JSON em fila serial de baixa prioridade e aplica a rotação.
    func enqueueWrite(
        data: Data,
        kind: PayloadKind,
        timestamp: Date = Date(),
        completion: (@Sendable (URL?) -> Void)? = nil
    ) {
        let targetDir = directory
        let limitFiles = maxFiles
        let limitBytes = maxTotalBytes
        ioQueue.async {
            let savedURL = Self.writeAndRotate(
                data: data,
                kind: kind,
                timestamp: timestamp,
                directory: targetDir,
                maxFiles: limitFiles,
                maxTotalBytes: limitBytes
            )
            completion?(savedURL)
        }
    }

    /// Aguarda todas as gravações já enfileiradas (útil para inspeção determinística em testes).
    func waitForPendingWrites() {
        ioQueue.sync {}
    }

    /// Lista os arquivos JSON atualmente retidos, do mais recente ao mais antigo.
    func storedReportURLs() -> [URL] {
        ioQueue.sync {
            Self.sortedReportEntries(in: directory).map(\.url)
        }
    }

    private struct ReportEntry {
        let url: URL
        let modificationDate: Date
        let fileSize: Int
    }

    private static func writeAndRotate(
        data: Data,
        kind: PayloadKind,
        timestamp: Date,
        directory: URL,
        maxFiles: Int,
        maxTotalBytes: Int
    ) -> URL? {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                var excluded = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? excluded.setResourceValues(values)
            } catch {
                return nil
            }
        }

        // Nome estritamente técnico (tipo + timestamp UTC + sufixo aleatório):
        // nunca inclui caminhos pessoais, tokens ou identificadores do usuário.
        let stamp = formatUTCTimestamp(timestamp)
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        let filename = "\(kind.rawValue)-\(stamp)-\(suffix).json"
        let destination = directory.appendingPathComponent(filename, isDirectory: false)

        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            return nil
        }

        enforceRetention(in: directory, maxFiles: maxFiles, maxTotalBytes: maxTotalBytes)
        return destination
    }

    private static func enforceRetention(
        in directory: URL,
        maxFiles: Int,
        maxTotalBytes: Int
    ) {
        let fm = FileManager.default
        let entries = sortedReportEntries(in: directory)
        var keptCount = 0
        var keptBytes = 0

        for entry in entries {
            let withinCount = keptCount < maxFiles
            let withinBytes = keptBytes + entry.fileSize <= maxTotalBytes
            // Mantém sempre o relatório mais recente mesmo se sozinho ultrapassar o teto,
            // removendo os demais para respeitar ambos os limites.
            if withinCount && (withinBytes || keptCount == 0) {
                keptCount += 1
                keptBytes += entry.fileSize
            } else {
                try? fm.removeItem(at: entry.url)
            }
        }
    }

    private static func sortedReportEntries(in directory: URL) -> [ReportEntry] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let entries: [ReportEntry] = urls.compactMap { url in
            guard url.pathExtension.lowercased() == "json" else { return nil }
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.isRegularFile != false else { return nil }
            let modDate = values?.contentModificationDate ?? .distantPast
            let size = values?.fileSize ?? 0
            return ReportEntry(url: url, modificationDate: modDate, fileSize: size)
        }

        return entries.sorted { lhs, rhs in
            if lhs.modificationDate != rhs.modificationDate {
                return lhs.modificationDate > rhs.modificationDate
            }
            return lhs.url.lastPathComponent > rhs.url.lastPathComponent
        }
    }

    private static func formatUTCTimestamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let c = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .nanosecond],
            from: date
        )
        let ms = (c.nanosecond ?? 0) / 1_000_000
        return String(
            format: "%04d%02d%02d-%02d%02d%02d%03d",
            c.year ?? 0,
            c.month ?? 0,
            c.day ?? 0,
            c.hour ?? 0,
            c.minute ?? 0,
            c.second ?? 0,
            ms
        )
    }
}

/// Coordenador central de energia, temperatura, avisos de memória e telemetria local `MetricKit`.
/// Segue o padrão de referências fracas e injeção de `NotificationCenter` de
/// `PlaybackLifecycleCoordinator`, evitando ciclos de retenção e remoção no `deinit`.
@MainActor
final class PowerAndMemoryMonitor: NSObject, MXMetricManagerSubscriber {
    static let shared = PowerAndMemoryMonitor()

    private struct WeakClient {
        weak var value: (any PowerAndMemoryClient)?
    }

    private(set) var isLowPowerModeEnabled: Bool
    private(set) var thermalState: ProcessInfo.ThermalState
    private(set) var profile: PowerProfile
    private(set) var memoryWarningCount: Int = 0

    let reportStore: MetricKitReportStore
    private let notificationCenter: NotificationCenter
    private let lowPowerModeProvider: () -> Bool
    private let thermalStateProvider: () -> ProcessInfo.ThermalState
    private let registerWithMetricKit: Bool
    private var clients: [WeakClient] = []
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

    /// Signposter compartilhado para correlacionar transições, avisos de memória e sessões no Instruments.
    private nonisolated let signposter = OSSignposter(
        subsystem: Bundle.main.bundleIdentifier ?? "com.mixandmaster.drive71player",
        category: "PowerAndMemory"
    )
    private var activePlaybackIntervals: [PlaybackSessionSource: OSSignpostIntervalState] = [:]

    init(
        isLowPowerModeEnabled: Bool? = nil,
        thermalState: ProcessInfo.ThermalState? = nil,
        notificationCenter: NotificationCenter = .default,
        lowPowerModeProvider: @escaping () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        thermalStateProvider: @escaping () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState },
        reportStore: MetricKitReportStore = MetricKitReportStore(),
        registerWithMetricKit: Bool = true
    ) {
        let initialLowPower = isLowPowerModeEnabled ?? lowPowerModeProvider()
        let initialThermal = thermalState ?? thermalStateProvider()
        self.isLowPowerModeEnabled = initialLowPower
        self.thermalState = initialThermal
        self.profile = PowerProfile.resolve(
            isLowPowerModeEnabled: initialLowPower,
            thermalState: initialThermal
        )
        self.notificationCenter = notificationCenter
        self.lowPowerModeProvider = lowPowerModeProvider
        self.thermalStateProvider = thermalStateProvider
        self.reportStore = reportStore
        self.registerWithMetricKit = registerWithMetricKit
        super.init()

        observers.append(
            notificationCenter.addObserver(
                forName: .NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.setLowPowerModeEnabled(self.lowPowerModeProvider())
                }
            }
        )
        observers.append(
            notificationCenter.addObserver(
                forName: ProcessInfo.thermalStateDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.setThermalState(self.thermalStateProvider())
                }
            }
        )
        observers.append(
            notificationCenter.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.simulateMemoryWarning()
                }
            }
        )

        if registerWithMetricKit {
            MXMetricManager.shared.add(self)
        }
    }

    deinit {
        if registerWithMetricKit {
            MXMetricManager.shared.remove(self)
        }
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
    }

    // MARK: - Registro de clientes

    func register(_ client: any PowerAndMemoryClient) {
        clients.removeAll { $0.value == nil }
        guard !clients.contains(where: { $0.value === client }) else { return }
        clients.append(WeakClient(value: client))
    }

    // MARK: - Seams determinísticos de energia, temperatura e memória

    func setLowPowerModeEnabled(_ enabled: Bool) {
        setPowerState(isLowPowerModeEnabled: enabled, thermalState: thermalState)
    }

    func setThermalState(_ state: ProcessInfo.ThermalState) {
        setPowerState(isLowPowerModeEnabled: isLowPowerModeEnabled, thermalState: state)
    }

    func setPowerState(
        isLowPowerModeEnabled enabled: Bool,
        thermalState state: ProcessInfo.ThermalState
    ) {
        isLowPowerModeEnabled = enabled
        thermalState = state
        let nextProfile = PowerProfile.resolve(
            isLowPowerModeEnabled: enabled,
            thermalState: state
        )
        guard nextProfile != profile else { return }
        let previous = profile
        profile = nextProfile
        signposter.emitEvent(
            "PowerProfileChanged",
            "\(previous.rawValue, privacy: .public) -> \(nextProfile.rawValue, privacy: .public)"
        )
        clients.removeAll { $0.value == nil }
        for client in clients.compactMap(\.value) {
            client.powerProfileDidChange(nextProfile)
        }
    }

    func simulateMemoryWarning() {
        memoryWarningCount += 1
        signposter.emitEvent("MemoryWarning")
        clients.removeAll { $0.value == nil }
        for client in clients.compactMap(\.value) {
            client.handleMemoryWarning()
        }
    }

    // MARK: - Instrumentação OSSignposter de sessões de reprodução

    func beginPlaybackSession(_ source: PlaybackSessionSource) {
        guard activePlaybackIntervals[source] == nil else { return }
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval(
            "PlaybackSession",
            id: id,
            "\(source.rawValue, privacy: .public)"
        )
        activePlaybackIntervals[source] = state
    }

    func endPlaybackSession(_ source: PlaybackSessionSource) {
        guard let state = activePlaybackIntervals.removeValue(forKey: source) else { return }
        signposter.endInterval("PlaybackSession", state)
    }

    // MARK: - MXMetricManagerSubscriber (sempre fora da thread principal)

    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            ingestMetricPayloadJSON(payload.jsonRepresentation(), timestamp: payload.timeStampEnd)
        }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            ingestDiagnosticPayloadJSON(payload.jsonRepresentation(), timestamp: payload.timeStampEnd)
        }
    }

    /// Seam determinístico para gravar JSON de `MXMetricPayload` em testes unitários.
    nonisolated func ingestMetricPayloadJSON(
        _ data: Data,
        timestamp: Date = Date(),
        completion: (@Sendable (URL?) -> Void)? = nil
    ) {
        signposter.emitEvent("MetricKitPayloadReceived", "metric")
        reportStore.enqueueWrite(data: data, kind: .metric, timestamp: timestamp, completion: completion)
    }

    /// Seam determinístico para gravar JSON de `MXDiagnosticPayload` em testes unitários.
    nonisolated func ingestDiagnosticPayloadJSON(
        _ data: Data,
        timestamp: Date = Date(),
        completion: (@Sendable (URL?) -> Void)? = nil
    ) {
        signposter.emitEvent("MetricKitPayloadReceived", "diagnostic")
        reportStore.enqueueWrite(data: data, kind: .diagnostic, timestamp: timestamp, completion: completion)
    }

    #if DEBUG
    var activePlaybackSourcesForTesting: Set<PlaybackSessionSource> {
        Set(activePlaybackIntervals.keys)
    }
    var registeredClientCountForTesting: Int {
        clients.compactMap(\.value).count
    }
    var isRegisteredWithMetricKitForTesting: Bool {
        registerWithMetricKit
    }
    #endif
}
