import AVFoundation
import Foundation

/// Abstração mínima sobre `AVAudioSession` para permitir testes determinísticos de
/// reconfiguração de categoria, multicanal e ativação após resets do servidor de mídia.
@MainActor
protocol AudioSessionControlling: AnyObject {
    var category: AVAudioSession.Category { get }
    var mode: AVAudioSession.Mode { get }
    var routeSharingPolicy: AVAudioSession.RouteSharingPolicy { get }
    var supportsMultichannelContent: Bool { get }

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        policy: AVAudioSession.RouteSharingPolicy
    ) throws
    func setSupportsMultichannelContent(_ inValue: Bool) throws
    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws
}

extension AudioSessionControlling {
    func setActive(_ active: Bool) throws {
        try setActive(active, options: [])
    }
}

/// Implementação padrão que delega diretamente para `AVAudioSession.sharedInstance()`.
@MainActor
final class SystemAudioSessionAdapter: AudioSessionControlling {
    private let session: AVAudioSession

    init(session: AVAudioSession = .sharedInstance()) {
        self.session = session
    }

    var category: AVAudioSession.Category { session.category }
    var mode: AVAudioSession.Mode { session.mode }
    var routeSharingPolicy: AVAudioSession.RouteSharingPolicy { session.routeSharingPolicy }
    var supportsMultichannelContent: Bool { session.supportsMultichannelContent }

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        policy: AVAudioSession.RouteSharingPolicy
    ) throws {
        try session.setCategory(category, mode: mode, policy: policy)
    }

    func setSupportsMultichannelContent(_ inValue: Bool) throws {
        try session.setSupportsMultichannelContent(inValue)
    }

    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions = []) throws {
        try session.setActive(active, options: options)
    }
}

/// Contrato de ciclo de vida de sessão de áudio para os players gerenciados pelo coordenador.
@MainActor
protocol AudioSessionLifecycleParticipant: AnyObject {
    func audioSessionInterruptionDidBegin()
    func audioSessionInterruptionDidEnd(shouldResume: Bool)
    func audioSessionRouteDidChange(reason: AVAudioSession.RouteChangeReason?)
    func audioSessionMediaServicesWereReset()
    func audioSessionSecondaryAudioHintDidChange(shouldSilence: Bool)
}

/// Coordenador único na main actor para configuração/ativação da `AVAudioSession` e
/// distribuição dos eventos de ciclo de vida do sistema (interrupção, rota, reset do
/// servidor de mídia e áudio secundário) entre os players do app.
@MainActor
final class AudioSessionCoordinator {
    static let shared = AudioSessionCoordinator()
    /// Período de carência padrão após pausa voluntária antes de liberar o hardware de áudio.
    static let defaultDeactivationGracePeriod: Duration = .seconds(30)

    private struct WeakParticipant {
        weak var value: (any AudioSessionLifecycleParticipant)?
    }

    private let session: any AudioSessionControlling
    private let notificationCenter: NotificationCenter
    private let deactivationGracePeriod: Duration
    private let sleep: @MainActor (Duration) async throws -> Void
    private var participants: [WeakParticipant] = []
    private(set) weak var activeOwner: (any AudioSessionLifecycleParticipant)?
    /// Indica se o coordenador ativou a `AVAudioSession` e ainda não a desativou.
    private(set) var isSessionActive = false
    /// Marcado após `mediaServicesWereResetNotification`: força reaplicação completa de
    /// categoria, política long-form e multicanal na próxima ativação.
    private(set) var needsReconfiguration = false
    private var observers: [NSObjectProtocol] = []
    /// Tarefa cancelável de desativação adiada; `nonisolated(unsafe)` para permitir cancelamento no `deinit`.
    nonisolated(unsafe) private var pendingDeactivationTask: Task<Void, Never>?
    /// Contador monotônico na MainActor para impedir que uma tarefa antiga desative a sessão após retomada.
    private var deactivationGeneration: UInt64 = 0

    var hasPendingDeactivation: Bool { pendingDeactivationTask != nil }

    init(
        session: (any AudioSessionControlling)? = nil,
        notificationCenter: NotificationCenter = .default,
        deactivationGracePeriod: Duration = AudioSessionCoordinator.defaultDeactivationGracePeriod,
        sleep: (@MainActor (Duration) async throws -> Void)? = nil
    ) {
        self.session = session ?? SystemAudioSessionAdapter()
        self.notificationCenter = notificationCenter
        self.deactivationGracePeriod = deactivationGracePeriod
        self.sleep = sleep ?? { duration in
            try await Task.sleep(for: duration)
        }
        // Não ativa nem reconfigura a AVAudioSession no init: abrir o app ou acordar
        // em segundo plano por App Intents sem tocar não pode pausar outros apps.
        registerSystemObservers()
    }

    deinit {
        pendingDeactivationTask?.cancel()
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
    }

    // MARK: - Registro e posse ativa

    func register(_ participant: any AudioSessionLifecycleParticipant) {
        pruneParticipants()
        guard !participants.contains(where: { $0.value === participant }) else { return }
        participants.append(WeakParticipant(value: participant))
    }

    func unregister(_ participant: any AudioSessionLifecycleParticipant) {
        participants.removeAll { $0.value == nil || $0.value === participant }
        if activeOwner === participant {
            activeOwner = nil
            deactivateImmediately()
        }
    }

    func setActiveOwner(_ participant: (any AudioSessionLifecycleParticipant)?) {
        if let participant {
            cancelPendingDeactivation()
            register(participant)
        }
        activeOwner = participant
    }

    func relinquishOwnership(for participant: any AudioSessionLifecycleParticipant) {
        if activeOwner === participant {
            activeOwner = nil
            deactivateImmediately()
        }
    }

    // MARK: - Configuração, ativação e desativação

    /// Garante categoria `.playback`, política `.longFormAudio`, suporte multicanal e sessão ativa.
    /// Após um reset de serviços de mídia do iOS, força reaplicação completa antes de `setActive(true)`.
    func activateForPlayback() throws {
        cancelPendingDeactivation()
        let forceConfigure = needsReconfiguration
        if forceConfigure
            || session.category != .playback
            || session.mode != .default
            || session.routeSharingPolicy != .longFormAudio {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        }
        if forceConfigure || !session.supportsMultichannelContent {
            try session.setSupportsMultichannelContent(true)
        }
        try session.setActive(true, options: [])
        isSessionActive = true
        needsReconfiguration = false
    }

    /// Cancela qualquer desativação adiada pendente.
    func cancelPendingDeactivation() {
        deactivationGeneration &+= 1
        pendingDeactivationTask?.cancel()
        pendingDeactivationTask = nil
    }

    /// Agenda a desativação da sessão com `.notifyOthersOnDeactivation` após o período de carência.
    /// Ignora a chamada se outro player já assumiu a posse ativa ou se a sessão não estiver ativa.
    func scheduleDeactivation(
        after delay: Duration? = nil,
        for participant: (any AudioSessionLifecycleParticipant)? = nil
    ) {
        if let participant, let activeOwner, activeOwner !== participant {
            return
        }
        guard isSessionActive else {
            cancelPendingDeactivation()
            return
        }
        cancelPendingDeactivation()
        let waitDuration = delay ?? deactivationGracePeriod
        if waitDuration <= .zero {
            performDeactivation()
            return
        }
        let generation = deactivationGeneration
        let hasParticipant = participant != nil
        let sleepFn = self.sleep
        pendingDeactivationTask = Task { @MainActor [weak self, weak participant] in
            do {
                try await sleepFn(waitDuration)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.deactivationGeneration == generation else { return }
            self.pendingDeactivationTask = nil
            guard self.isSessionActive else { return }
            if hasParticipant, let activeOwner = self.activeOwner, activeOwner !== participant {
                return
            }
            self.performDeactivation()
        }
    }

    /// Cancela qualquer temporizador pendente e desativa a sessão imediatamente com
    /// `.notifyOthersOnDeactivation` (usado no fim definitivo da reprodução ou sem dono ativo).
    func deactivateImmediately(for participant: (any AudioSessionLifecycleParticipant)? = nil) {
        if let participant, let activeOwner, activeOwner !== participant {
            return
        }
        cancelPendingDeactivation()
        guard isSessionActive else { return }
        performDeactivation()
    }

    private func performDeactivation() {
        guard isSessionActive else { return }
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            isSessionActive = false
        } catch {
            // Falha ao desativar (ex.: AVAudioSessionErrorCodeIsBusy enquanto o hardware ainda
            // finaliza buffers): não exibe alerta ao usuário e mantém `isSessionActive` coerente
            // para permitir nova tentativa ou próxima ativação sem inconsistência.
        }
    }

    // MARK: - Observadores do sistema

    private func registerSystemObservers() {
        observers.append(notificationCenter.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Self.dispatchToMainActor {
                guard let self,
                      let typeRaw,
                      let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                self.handleInterruption(type: type, optionsRaw: optionsRaw)
            }
        })

        observers.append(notificationCenter.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = reasonRaw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            Self.dispatchToMainActor {
                self?.handleRouteChange(reason: reason)
            }
        })

        observers.append(notificationCenter.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Self.dispatchToMainActor {
                self?.handleMediaServicesReset()
            }
        })

        observers.append(notificationCenter.addObserver(
            forName: AVAudioSession.silenceSecondaryAudioHintNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? UInt
            Self.dispatchToMainActor {
                guard let self,
                      let typeRaw,
                      let type = AVAudioSession.SilenceSecondaryAudioHintType(rawValue: typeRaw) else { return }
                self.handleSecondaryAudioHint(shouldSilence: type == .begin)
            }
        })
    }

    private func handleInterruption(type: AVAudioSession.InterruptionType, optionsRaw: UInt) {
        switch type {
        case .began:
            activeOwner?.audioSessionInterruptionDidBegin()
        case .ended:
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
            activeOwner?.audioSessionInterruptionDidEnd(shouldResume: shouldResume)
        @unknown default:
            break
        }
    }

    private func handleRouteChange(reason: AVAudioSession.RouteChangeReason?) {
        for participant in liveParticipants() {
            participant.audioSessionRouteDidChange(reason: reason)
        }
    }

    private func handleMediaServicesReset() {
        // O mediaserverd descartou toda a configuração da sessão e invalidou todos os players.
        cancelPendingDeactivation()
        isSessionActive = false
        needsReconfiguration = true
        for participant in liveParticipants() {
            participant.audioSessionMediaServicesWereReset()
        }
    }

    private func handleSecondaryAudioHint(shouldSilence: Bool) {
        activeOwner?.audioSessionSecondaryAudioHintDidChange(shouldSilence: shouldSilence)
    }

    private func pruneParticipants() {
        participants.removeAll { $0.value == nil }
    }

    private func liveParticipants() -> [any AudioSessionLifecycleParticipant] {
        pruneParticipants()
        return participants.compactMap(\.value)
    }

    private nonisolated static func dispatchToMainActor(_ action: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(action)
        } else {
            Task { @MainActor in
                action()
            }
        }
    }
}
