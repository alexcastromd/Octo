import MediaPlayer
import UIKit

/// Comando da tela bloqueada, fone, CarPlay ou Central de Controle.
enum RemoteCommand {
    case play, pause, toggle, next, previous, seek
}

/// Um dos players do app (principal, 7.1.4, Stems, Comparar). Só um toca por vez:
/// quem tem a vez é o `PlaybackRouter.active`.
@MainActor
protocol PlaybackEngine: AnyObject {
    func remotePlay()
    func remotePause()
    func remoteToggle()
    func remoteNext()
    func remotePrevious()
    func remoteSeek(to seconds: Double)
    /// Outro player do app vai tocar: este para (cancela carregamentos, pausa) e solta o som.
    func yieldPlayback()
    /// Há o que fazer com este comando agora? (false = o iOS mostra que não há o que tocar.)
    func canHandleRemote(_ command: RemoteCommand) -> Bool
}

extension PlaybackEngine {
    func canHandleRemote(_ command: RemoteCommand) -> Bool { true }
    /// Sem nada a parar por padrão (ex.: alvos simples só de comandos).
    func yieldPlayback() {}
}

/// Nome antigo, mantido para o código e os testes que ainda falam em "alvo dos comandos".
typealias RemoteCommandTarget = PlaybackEngine

/// O "chefe" de reprodução: decide qual player do app está com a vez e manda para ele os
/// comandos da tela bloqueada. Como no app Música, há um só "Tocando agora".
///
/// Antes cada player avisava os outros por `NotificationCenter` (`.mainPlayerWillPlay`,
/// `.surround714WillPlay`, `.stemsWillPlay`) e gravava `remoteOverride` no player principal;
/// a entrega assíncrona das notificações podia trocar a ordem dos eventos. Agora quem vai
/// tocar chama `activate(_:)`: a vez muda primeiro e os outros param em seguida, na hora.
///
/// Cada player principal tem o seu (os outros o acham por `mainPlayer.router`), então os
/// testes que criam players separados não dividem estado.
@MainActor
final class PlaybackRouter {
    private struct WeakEngine {
        weak var value: (any PlaybackEngine)?
    }

    private struct CommandAvailability: Equatable {
        let overrideActive: Bool
        let nextEnabled: Bool
        let prevEnabled: Bool
        let shuffleEnabled: Bool
        let repeatEnabled: Bool
        let shuffleType: MPShuffleType
        let repeatType: MPRepeatType
    }

    /// Player principal: tem a vez quando nenhum outro está tocando.
    private(set) weak var main: AudioPlayerManager?
    /// Outro player com a vez (7.1.4, Stems, Comparar). nil = o principal.
    private(set) weak var override: (any PlaybackEngine)?
    private var engines: [WeakEngine] = []
    private var commandsConfigured = false
    private var lastCommandAvailability: CommandAvailability?
    private weak var lastCommandCenter: MPRemoteCommandCenter?

    /// Quem recebe os comandos agora.
    var active: (any PlaybackEngine)? { override ?? main }

    /// Liga ao player principal (chamado no `init` dele).
    func attachMain(_ main: AudioPlayerManager) {
        self.main = main
        register(main)
    }

    func isActive(_ engine: any PlaybackEngine) -> Bool {
        active === engine
    }

    /// Players que param quando outro assume.
    func register(_ engine: any PlaybackEngine) {
        engines.removeAll { $0.value == nil }
        guard !engines.contains(where: { $0.value === engine }) else { return }
        engines.append(WeakEngine(value: engine))
    }

    /// `engine` vai tocar: passa a ter a vez e todos os outros param.
    func activate(_ engine: any PlaybackEngine) {
        register(engine)
        // A vez muda antes: quem para já não se acha dono da tela bloqueada e não a regrava.
        setOverride(engine === main ? nil : engine)
        for other in engines.compactMap(\.value) where other !== engine {
            other.yieldPlayback()
        }
    }

    /// `engine` não tem mais o que tocar: a vez volta para o player principal.
    func release(_ engine: any PlaybackEngine) {
        guard override === engine else { return }
        setOverride(nil)
    }

    /// Troca direta da vez, sem parar ninguém (usada por `AudioPlayerManager.remoteOverride`).
    func setOverride(_ engine: (any PlaybackEngine)?) {
        let changed = override !== engine
        override = engine
        if changed, engine != nil, let main {
            main.playbackDidMove(to: engine)
        }
        refreshCommandAvailability()
    }

    // MARK: - Comandos da tela bloqueada

    /// Registra os comandos uma vez só. Cada um vai para `active`.
    func configureRemoteCommands(center: MPRemoteCommandCenter = .shared()) {
        guard !commandsConfigured else { return }
        commandsConfigured = true
        UIApplication.shared.beginReceivingRemoteControlEvents()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        center.playCommand.addTarget { [weak self] _ in
            PlaybackRouter.runOnMain { self?.route(.play) { $0.remotePlay() } ?? .noActionableNowPlayingItem }
        }
        center.pauseCommand.addTarget { [weak self] _ in
            PlaybackRouter.runOnMain { self?.route(.pause) { $0.remotePause() } ?? .noActionableNowPlayingItem }
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            PlaybackRouter.runOnMain { self?.route(.toggle) { $0.remoteToggle() } ?? .noActionableNowPlayingItem }
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            PlaybackRouter.runOnMain { self?.route(.next) { $0.remoteNext() } ?? .noActionableNowPlayingItem }
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            PlaybackRouter.runOnMain { self?.route(.previous) { $0.remotePrevious() } ?? .noActionableNowPlayingItem }
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            return PlaybackRouter.runOnMain { self?.route(.seek) { $0.remoteSeek(to: position) } ?? .noActionableNowPlayingItem }
        }

        // Aleatório e repetir (tela bloqueada, CarPlay, Apple Watch): só o player principal tem fila.
        center.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let on = event.shuffleType != .off
            return PlaybackRouter.runOnMain {
                guard let self, self.override == nil, let main = self.main, !main.queue.isEmpty else {
                    return .noActionableNowPlayingItem
                }
                main.setShuffle(on)
                return .success
            }
        }
        center.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: PlaybackQueue.RepeatMode = switch event.repeatType {
            case .one: .one
            case .all: .all
            default: .off
            }
            return PlaybackRouter.runOnMain {
                guard let self, self.override == nil, let main = self.main, !main.queue.isEmpty else {
                    return .noActionableNowPlayingItem
                }
                main.setRepeatMode(mode)
                return .success
            }
        }
        refreshCommandAvailability(center: center)
    }

    /// Liga/desliga botões conforme quem tem a vez, como no app Música: sem próxima faixa
    /// o botão fica cinza; aleatório e repetir só existem no player principal.
    func refreshCommandAvailability(center: MPRemoteCommandCenter = .shared()) {
        guard commandsConfigured else { return }
        let next: CommandAvailability
        if override != nil {
            next = CommandAvailability(
                overrideActive: true,
                nextEnabled: true,
                prevEnabled: true,
                shuffleEnabled: false,
                repeatEnabled: false,
                shuffleType: .off,
                repeatType: .off
            )
        } else {
            let hasQueue = !(main?.queue.isEmpty ?? true)
            let shuffleType: MPShuffleType = (main?.isShuffled ?? false) ? .items : .off
            let repeatType: MPRepeatType = switch main?.repeatMode ?? .off {
            case .off: .off
            case .all: .all
            case .one: .one
            }
            next = CommandAvailability(
                overrideActive: false,
                nextEnabled: main?.playback.nextIndex != nil,
                prevEnabled: hasQueue,
                shuffleEnabled: hasQueue,
                repeatEnabled: hasQueue,
                shuffleType: shuffleType,
                repeatType: repeatType
            )
        }
        if lastCommandCenter === center && lastCommandAvailability == next { return }
        lastCommandCenter = center
        lastCommandAvailability = next
        if next.overrideActive {
            center.nextTrackCommand.isEnabled = true
            center.previousTrackCommand.isEnabled = true
            center.changeShuffleModeCommand.isEnabled = false
            center.changeRepeatModeCommand.isEnabled = false
            return
        }
        center.nextTrackCommand.isEnabled = next.nextEnabled
        // "Anterior" sempre faz algo com fila: volta faixa ou reinicia a atual.
        center.previousTrackCommand.isEnabled = next.prevEnabled
        center.changeShuffleModeCommand.isEnabled = next.shuffleEnabled
        center.changeRepeatModeCommand.isEnabled = next.repeatEnabled
        center.changeShuffleModeCommand.currentShuffleType = next.shuffleType
        center.changeRepeatModeCommand.currentRepeatType = next.repeatType
    }

    private func route(_ command: RemoteCommand, _ action: (any PlaybackEngine) -> Void) -> MPRemoteCommandHandlerStatus {
        guard let engine = active, engine.canHandleRemote(command) else { return .noActionableNowPlayingItem }
        action(engine)
        return .success
    }

    /// Na main thread executa de forma síncrona ANTES de responder (o MediaRemote precisa da
    /// AVAudioSession ativa e do play() iniciado para não cair no Apple Music). Fora da main
    /// thread despacha sem `DispatchQueue.main.sync`, para não travar.
    private nonisolated static func runOnMain(
        _ body: @escaping @MainActor () -> MPRemoteCommandHandlerStatus
    ) -> MPRemoteCommandHandlerStatus {
        if Thread.isMainThread {
            return MainActor.assumeIsolated(body)
        }
        Task { @MainActor in _ = body() }
        return .success
    }
}
