import Foundation
import UIKit

/// Participante do ciclo de vida de reprodução: suspende observadores periódicos de UI em
/// segundo plano e reanexa/sincroniza o relógio ao voltar ao primeiro plano.
@MainActor
protocol PlaybackLifecycleClient: AnyObject {
    func handleAppDidEnterBackground()
    func handleAppWillEnterForeground()
}

/// Coordena as transições de primeiro/segundo plano para todos os players de áudio.
/// Mantém referências fracas aos clientes para evitar ciclos de retenção e não exigir
/// remoção no `deinit` (que é nonisolated em Swift 5.9).
@MainActor
final class PlaybackLifecycleCoordinator {
    static let shared = PlaybackLifecycleCoordinator()

    private struct WeakClient {
        weak var value: (any PlaybackLifecycleClient)?
    }

    private(set) var isForeground: Bool
    private var clients: [WeakClient] = []
    private let notificationCenter: NotificationCenter
    private var observers: [NSObjectProtocol] = []

    init(isForeground: Bool? = nil, notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
        self.isForeground = isForeground ?? (UIApplication.shared.applicationState != .background)

        observers.append(
            notificationCenter.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setForeground(false)
                }
            }
        )
        observers.append(
            notificationCenter.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setForeground(true)
                }
            }
        )
    }

    deinit {
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
    }

    func register(_ client: any PlaybackLifecycleClient) {
        clients.removeAll { $0.value == nil }
        guard !clients.contains(where: { $0.value === client }) else { return }
        clients.append(WeakClient(value: client))
    }

    /// Seam de estado usado pelas notificações do sistema e diretamente por testes unitários.
    func setForeground(_ foreground: Bool) {
        guard isForeground != foreground else { return }
        isForeground = foreground
        clients.removeAll { $0.value == nil }
        let activeClients = clients.compactMap(\.value)
        if foreground {
            for client in activeClients {
                client.handleAppWillEnterForeground()
            }
        } else {
            for client in activeClients {
                client.handleAppDidEnterBackground()
            }
        }
    }
}
