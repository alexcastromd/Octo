import AVFoundation
import XCTest
@testable import Octo

/// Base dos testes dos players: pasta temporária, músicas de silêncio e sessão de áudio falsa
/// (a real bloqueia a thread principal no simulador e deixava os testes lentos e instáveis).
@MainActor
class PlayerTestCase: XCTestCase {
    private(set) var dir: URL!
    private(set) var offline: OfflineManager!
    private(set) var session: FakeAudioSession!
    private(set) var notifications: NotificationCenter!
    private(set) var coordinator: AudioSessionCoordinator!

    override func setUp() async throws {
        try await super.setUp()
        UserDefaults.standard.removeObject(forKey: PlaybackSessionStore.key)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("OctoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        offline = makeOffline()
        session = FakeAudioSession()
        notifications = NotificationCenter()
        coordinator = AudioSessionCoordinator(session: session, notificationCenter: notifications)
    }

    override func tearDown() async throws {
        offline.flushIndex()
        offline = nil
        coordinator = nil
        UserDefaults.standard.removeObject(forKey: PlaybackSessionStore.key)
        try? FileManager.default.removeItem(at: dir)
        try await super.tearDown()
    }

    /// Biblioteca isolada na pasta temporária (outra chamada = app reaberto com os mesmos arquivos).
    func makeOffline(network: URLSessionConfiguration? = nil) -> OfflineManager {
        OfflineManager(
            sessionConfiguration: network,
            documentsDir: dir,
            appSupportDir: dir,
            scanOnInit: false,
            accessTokenProvider: { "token" },
            shortcutUpdater: {}
        )
    }

    func makePlayer() -> AudioPlayerManager {
        let player = AudioPlayerManager(sessionCoordinator: coordinator)
        player.bind(auth: GoogleAuthService(), offline: offline)
        return player
    }

    /// Música de silêncio já "importada" na biblioteca.
    func makeTrack(_ id: String, seconds: Double = 5) throws -> DriveItem {
        let name = "\(id).wav"
        let data = Self.silentWAV(seconds: seconds)
        try data.write(to: dir.appendingPathComponent(name))
        var item = DriveItem(id: id, name: name, mimeType: "audio/wav", size: Int64(data.count), folderName: nil)
        item.localRelativePath = name
        item.isLocalImport = true
        item.durationSeconds = seconds
        return item
    }

    /// WAV estéreo de 16 bits a 8 kHz.
    static func silentWAV(seconds: Double) -> Data {
        let rate = 8_000
        let size = Int(seconds * Double(rate)) * 4
        func le(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(value >> ($0 * 8) & 0xFF) }) }
        var data = Data("RIFF".utf8)
        data.append(le(36 + size, 4))
        data.append(Data("WAVEfmt ".utf8))
        // Tamanho do bloco, PCM, canais, taxa, bytes/s, bytes por quadro, bits.
        for (value, bytes) in [(16, 4), (1, 2), (2, 2), (rate, 4), (rate * 4, 4), (4, 2), (16, 2)] {
            data.append(le(value, bytes))
        }
        data.append(Data("data".utf8))
        data.append(le(size, 4))
        data.append(Data(count: size))
        return data
    }

    /// Espera a condição sem dormir um tempo fixo; falha com a linha de quem chamou.
    func wait(
        _ what: String, timeout: Double = 5,
        file: StaticString = #filePath, line: UInt = #line,
        until condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Tempo esgotado: \(what)", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Dá tempo para um trabalho atrasado aparecer, quando o teste verifica que ele NÃO aparece.
    func settle() async {
        try? await Task.sleep(for: .milliseconds(50))
    }

    func postInterruption(_ type: AVAudioSession.InterruptionType, shouldResume: Bool = false) {
        var info: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
        if shouldResume {
            info[AVAudioSessionInterruptionOptionKey] = AVAudioSession.InterruptionOptions.shouldResume.rawValue
        }
        notifications.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: info)
    }
}

@MainActor
final class FakeAudioSession: AudioSessionControlling {
    var category: AVAudioSession.Category = .ambient
    var mode: AVAudioSession.Mode = .default
    var routeSharingPolicy: AVAudioSession.RouteSharingPolicy = .default
    var supportsMultichannelContent = false
    var categoryChanges = 0

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        policy: AVAudioSession.RouteSharingPolicy
    ) throws {
        self.category = category
        self.mode = mode
        routeSharingPolicy = policy
        categoryChanges += 1
    }

    func setSupportsMultichannelContent(_ inValue: Bool) throws {
        supportsMultichannelContent = inValue
    }

    func setActive(_ active: Bool) throws {}
}
