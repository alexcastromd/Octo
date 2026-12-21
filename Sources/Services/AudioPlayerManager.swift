import AVFoundation
import CoreMedia
import Foundation
import MediaPlayer
import Observation
import UIKit

extension Notification.Name {
    /// O reforço de volume (Mixer → Reforço de volume) mudou: o player 7.1.4 atualiza o ganho.
    static let volumeBoostDidChange = Notification.Name("Octo.volumeBoostDidChange")
}

@MainActor
@Observable
final class AudioPlayerManager: AudioSessionLifecycleParticipant, PlaybackLifecycleClient, PowerAndMemoryClient {
    private(set) var currentTrack: DriveItem?
    private(set) var currentArtwork: UIImage?
    /// Carregamento assíncrono da capa da sessão restaurada.
    @ObservationIgnored private var restoredArtworkTask: Task<Void, Never>?
    /// Validação pós-abertura dos arquivos locais restaurados na fila.
    @ObservationIgnored private var sessionValidationTask: Task<Void, Never>?
    /// O que diferencia a faixa atual de outra com as mesmas tags (nil = não tem gêmea).
    private(set) var currentTwinLabel: String?
    private(set) var queue: [DriveItem] = [] {
        didSet { scheduleGaplessRevalidation() }
    }
    private(set) var currentIndex: Int = 0 {
        didSet { scheduleGaplessRevalidation() }
    }
    private(set) var isPlaying: Bool = false {
        didSet {
            if oldValue != isPlaying {
                syncMeterTimer()
                if isPlaying {
                    powerMonitor.beginPlaybackSession(.mainPlayer)
                    scheduleProactiveTokenRefreshIfNeeded()
                } else {
                    powerMonitor.endPlaybackSession(.mainPlayer)
                    cancelProactiveTokenRefresh()
                    cancelStallWatchdog()
                    cancelUnexpectedPauseReconciliation()
                }
            }
        }
    }
    private(set) var isLoading: Bool = false
    /// Não é observado de propósito: quem precisa mostrar o tempo observa `clock`.
    @ObservationIgnored private(set) var currentTime: Double = 0 {
        didSet { clock.update(currentTime) }
    }
    let clock = PlaybackClock()
    private(set) var duration: Double = 0
    private(set) var streamInfo = AudioStreamInfo()
    private(set) var channelLabels: [String] = []
    private(set) var mutedChannels: Set<Int> = []
    /// Nível de cada canal: objeto separado para não redesenhar o app inteiro a cada atualização.
    let meter = ChannelMeter()
    /// Volume de cada canal no mixer (0...1). Canal ausente = 100%.
    private(set) var channelGains: [Int: Float] = [:]
    /// A/B: quando falso, o iOS não espacializa (o 7.1 vira estéreo comum).
    private(set) var spatialAllowed: Bool = true
    /// Verdadeiro quando o app desligou o Spatial sozinho porque mudo/ganho por canal
    /// não funciona no caminho Atmos do iOS (o tap não enxerga o render espacial).
    private(set) var spatialSuspendedForMixer: Bool = false
    private(set) var isShuffled: Bool = false
    /// Timer para dormir: hora em que a música vai parar (nil = desligado).
    private(set) var sleepTimerEnd: Date?
    /// Timer para dormir: parar quando a faixa atual terminar.
    private(set) var sleepAtEndOfTrack = false {
        didSet { scheduleGaplessRevalidation() }
    }
    var repeatMode: RepeatMode = .off {
        didSet { scheduleGaplessRevalidation() }
    }
    /// Mantém mute/solo/volume do Palco/Mixer ao trocar de faixa (reaplicado pelo nome do canal).
    var keepMixerBetweenTracks: Bool = UserDefaults.standard.object(forKey: "keepMixerBetweenTracks") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(keepMixerBetweenTracks, forKey: "keepMixerBetweenTracks")
            if keepMixerBetweenTracks { rememberMix() }
            scheduleGaplessRevalidation()
        }
    }
    /// Reforço de volume em dB (0 = desligado). Passa do volume máximo do iPhone com um
    /// limitador suave; vale para todas as faixas até ser desligado.
    var volumeBoostDB: Int = UserDefaults.standard.integer(forKey: "volumeBoostDB") {
        didSet {
            UserDefaults.standard.set(volumeBoostDB, forKey: "volumeBoostDB")
            muteState.setBoost(Self.boostGain(db: volumeBoostDB))
            updateAudioMix()
            if volumeBoostDB != oldValue {
                NotificationCenter.default.post(name: .volumeBoostDidChange, object: nil)
            }
        }
    }
    /// Compensa o volume quando sobra um canal só tocando (solo ou todos os outros mudos).
    /// Desligado por padrão; liga nos Ajustes.
    var soloMakeupEnabled: Bool = UserDefaults.standard.bool(forKey: "soloMakeupEnabled") {
        didSet {
            UserDefaults.standard.set(soloMakeupEnabled, forKey: "soloMakeupEnabled")
            applyChannelMuteMask()
        }
    }
    static let soloMakeupDB: Double = 6
    static let boostSteps = [0, 3, 6, 9]
    static func boostGain(db: Int) -> Float { db <= 0 ? 1 : Float(pow(10, Double(db) / 20)) }
    /// Predefinição aplicada (some ao mexer num canal à mão). Com "Manter ao trocar de faixa",
    /// é ela que vale na próxima faixa: "Só alturas" continua certo numa faixa com mais canais.
    private(set) var activePreset: ChannelPreset? {
        didSet { scheduleGaplessRevalidation() }
    }
    var errorMessage: String?

    /// Ajustes → Som. Ligado por padrão.
    var gaplessEnabled: Bool = UserDefaults.standard.object(forKey: AudioPlayerManager.gaplessKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(gaplessEnabled, forKey: Self.gaplessKey)
            scheduleGaplessRevalidation()
        }
    }

    enum RepeatMode: CaseIterable {
        case off, all, one
    }

    /// Fila do AVFoundation: com "Sem pausa entre faixas", a próxima faixa já entra
    /// preparada atrás da atual e emenda sem silêncio. Sem próxima preparada, para no fim
    /// do item (actionAtItemEnd = .pause), como o AVPlayer de antes.
    private var player: AVQueuePlayer?
    /// Próxima faixa já na fila do player (sem pausa entre faixas).
    private struct GaplessNext {
        let trackID: String
        let item: AVPlayerItem
        let asset: AVURLAsset
    }
    private var gaplessNext: GaplessNext?
    private var gaplessPreparing = false
    private var gaplessRevalidationScheduled = false
    private var currentAudioTrack: AVAssetTrack?
    private let muteState = ChannelMuteState()
    private var sleepTask: Task<Void, Never>?
    /// Carregamento da faixa atual: cancelado imediatamente ao trocar de faixa ou parar no fim da fila.
    private var loadTask: Task<Void, Never>?
    /// Inspeção de formato/canais da faixa atual: cancelada ao trocar de faixa ou limpar observadores.
    private var inspectTask: Task<Void, Never>?
    /// Leitura da caixa `dec3` (Atmos) em paralelo: cancelada junto com `inspectTask`.
    private var atmosDetectTask: Task<Void, Never>?
    /// Atrasa o indicador de carregamento (~350 ms) para trocas locais não piscarem o botão play/pause.
    private var loadingIndicatorTask: Task<Void, Never>?
    private var meteringClients = 0
    private var meterTimer: Timer?
    @ObservationIgnored private var activeMeterInterval: TimeInterval?
    @ObservationIgnored private var activeTimeObserverInterval: TimeInterval?
    @ObservationIgnored private let lifecycle: PlaybackLifecycleCoordinator
    @ObservationIgnored private let powerMonitor: PowerAndMemoryMonitor
    /// Cache em memória da leitura da caixa `dec3` por faixa (evita repetir Range requests
    /// no Drive toda vez que a mesma faixa Atmos/E-AC-3 toca).
    private var dec3Cache: [String: (isJOC: Bool, complexity: Int)] = [:]
    /// Ordem original da fila (para desligar o aleatório sem perder a ordem do álbum).
    private var originalQueue: [DriveItem] = []
    private var timeObserver: Any?
    private var itemEndObserver: NSObjectProtocol?
    /// Falha no meio da faixa (rede caiu, token do Drive vencido…).
    private var itemFailObserver: NSObjectProtocol?
    /// Aviso do AVFoundation quando o buffer de reprodução esvazia e trava.
    private var itemStalledObserver: NSObjectProtocol?
    private var bufferEmptyObservation: NSKeyValueObservation?
    private var likelyToKeepUpObservation: NSKeyValueObservation?
    /// Player parado esperando dados: mostra "carregando" em vez de "tocando" mudo.
    private var timeControlObservation: NSKeyValueObservation?
    private var waitingReasonObservation: NSKeyValueObservation?
    /// Observadores do item pré-carregado para transição sem pausa (detecta falha antes da promoção).
    private var gaplessStatusObservation: NSKeyValueObservation?
    private var gaplessFailObserver: NSObjectProtocol?
    /// Watchdog limitado para stalls de rede: tenta recarregar o stream antes de falhar a faixa.
    private var stallWatchdogTask: Task<Void, Never>?
    private var stallRecoveryAttempts = 0
    private var lastStallRecoveryPosition: Double?
    private static let stallWatchdogTimeout: Duration = .seconds(15)
    private static let maxStallRecoveryAttempts = 2
    /// Reconciliação de pausas inesperadas do AVQueuePlayer enquanto `isPlaying` é verdadeiro.
    private var unexpectedPauseTask: Task<Void, Never>?
    private static let unexpectedPauseGrace: Duration = .milliseconds(250)
    /// Verdadeiro durante uma interrupção ativa da AVAudioSession (evita reconciliar como pausa inesperada).
    private var isAudioSessionInterrupted = false
    /// Verdadeiro enquanto `reloadStream` troca o item do player (evita watchdog/reconciliação espúrios).
    private var isReloadingStream = false
    /// Renovação proativa do token OAuth antes de vencer em streams contínuos longos.
    private var tokenRefreshTask: Task<Void, Never>?
    private static let proactiveTokenRefreshMargin: TimeInterval = 180
    /// Faixas que falharam seguidas: pula para a próxima, mas sem varrer a fila inteira
    /// quando não há internet.
    private var consecutiveLoadFailures = 0
    private static let maxAutoSkips = 3
    /// Validade do token usado no streaming atual (nil = arquivo no iPhone).
    private var streamTokenExpiry: Date?
    /// Ponto da faixa em que o streaming foi retomado com token novo pela última vez.
    /// Tenta de novo só se a música avançou desde então (sem ficar em ciclo no mesmo erro).
    private var streamRecoveryPosition: Double?
    /// Sessão restaurada ao abrir o app: faixa e ponto onde parou. Vale só se o play
    /// for nesta mesma faixa (escolher outra descarta).
    private var pendingResume: (id: String, time: Double)?
    /// Ponto para pular assim que o item ficar pronto.
    private var resumeAt: Double?
    /// Folga pedida ao token no streaming (o token vai fixo no pedido do áudio).
    private static let streamTokenMargin: TimeInterval = 20 * 60
    private var statusObservation: NSKeyValueObservation?
    /// A música tocava quando a ligação/Siri/alarme interrompeu: só então volta sozinha.
    private var resumeAfterInterruption = false
    /// Incrementado a cada carregamento: um carregamento antigo que volta de um `await`
    /// (ex.: renovar o token) depois que o usuário já trocou de faixa é descartado,
    /// em vez de criar um segundo AVPlayer tocando por cima do novo.
    private var loadGeneration = 0
    /// Mixer guardado para as próximas faixas (por nome de canal).
    private var savedMix = SavedChannelMix() {
        didSet { scheduleGaplessRevalidation() }
    }
    /// Canal em que o usuário usou o gesto de solo (nil = não está em solo).
    private var soloChannel: Int?
    /// A faixa nova espera o mixer guardado ser aplicado antes de tocar
    /// (senão o canal mudo "vazava" por um instante no começo).
    private var playAfterMixApplied = false
    /// A faixa espera também o mixer guardado ser reaplicado (não só o tap).
    private var waitsForSavedMix = false

    @ObservationIgnored private weak var authService: GoogleAuthService?
    @ObservationIgnored private var driveService: GoogleDriveService?
    @ObservationIgnored private weak var offlineManager: OfflineManager?
    @ObservationIgnored weak var presetStore: ChannelPresetStore?
    @ObservationIgnored private let sessionCoordinator: AudioSessionCoordinator
    /// Área 7.1.4/Stems/Comparar tocando: os comandos da tela bloqueada vão para ela, e este
    /// player não mexe no "Tocando agora" do sistema nem responde a interrupções em nome dela.
    @ObservationIgnored weak var remoteOverride: RemoteCommandTarget? {
        didSet {
            if remoteOverride != nil {
                sessionCoordinator.relinquishOwnership(for: self)
            }
        }
    }
    private var surroundObserver: NSObjectProtocol?
    private var stemsObserver: NSObjectProtocol?

    init(
        sessionCoordinator: AudioSessionCoordinator = .shared,
        lifecycle: PlaybackLifecycleCoordinator = .shared,
        powerMonitor: PowerAndMemoryMonitor = .shared
    ) {
        self.sessionCoordinator = sessionCoordinator
        self.lifecycle = lifecycle
        self.powerMonitor = powerMonitor
        muteState.setBoost(Self.boostGain(db: volumeBoostDB))
        // Lê a rota atual sem ativar a AVAudioSession: ativar ao abrir o app (ou ao acordar
        // em segundo plano para AlbumQuery / OpenStudioIntent) pausaria outros apps.
        refreshRouteInfo()
        configureRemoteCommands()
        sessionCoordinator.register(self)
        if sessionCoordinator.activeOwner == nil {
            sessionCoordinator.setActiveOwner(self)
        }
        lifecycle.register(self)
        powerMonitor.register(self)
        surroundObserver = NotificationCenter.default.addObserver(
            forName: .surround714WillPlay, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleExternalPlayerWillPlay()
            }
        }
        // O player de stems (Estúdio) também tem a vez sozinho.
        stemsObserver = NotificationCenter.default.addObserver(
            forName: .stemsWillPlay, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleExternalPlayerWillPlay()
            }
        }
    }

    /// Outro player do app (7.1.4 ou Stems) vai assumir o áudio: cancela qualquer
    /// carregamento ou troca espacial pendente (mesmo antes de `isPlaying` virar true)
    /// para evitar que um `await` em andamento retome e tome a reprodução de volta.
    private func handleExternalPlayerWillPlay() {
        loadTask?.cancel()
        loadTask = nil
        loadGeneration += 1
        cancelInspectionTasks()
        cancelSpatialSwitchTask()
        setLoading(false)
        playAfterMixApplied = false
        waitsForSavedMix = false
        player?.pause()
        isPlaying = false
    }

    /// Este player vai tocar: a área 7.1.4 pausa e devolve a tela bloqueada.
    private func takeOverPlayback() {
        NotificationCenter.default.post(name: .mainPlayerWillPlay, object: nil)
        remoteOverride = nil
        isAudioSessionInterrupted = false
        sessionCoordinator.setActiveOwner(self)
    }

    /// Motor 7.1.4 usado quando uma faixa 7.1.4 é tocada a partir da Biblioteca.
    @ObservationIgnored weak var surround714Player: Surround714Player?

    func bind(auth: GoogleAuthService, offline: OfflineManager) {
        self.authService = auth
        self.driveService = GoogleDriveService(auth: auth)
        self.offlineManager = offline
        offline.player = self
    }

    func configureAudioSession() {
        ensureAudioSessionActive()
        refreshRouteInfo()
    }

    /// Garante a categoria `.playback` (long-form + multicanal) e ativa a sessão antes de tocar.
    /// Reaplicar a categoria protege contra interrupções ou suspensões em segundo plano onde o
    /// iOS desativa a sessão e o play da tela bloqueada acabava caindo no Apple Music.
    func ensureAudioSessionActive() {
        do {
            try sessionCoordinator.activateForPlayback()
        } catch {
            // Não polui a mensagem de erro do player principal quando Stems/7.1.4 está tocando.
            if remoteOverride == nil {
                errorMessage = "Erro ao configurar sessão 7.1: \(error.localizedDescription)"
            }
        }
    }

    func play(track: DriveItem, in list: [DriveItem]) async {
        if let pair = offlineManager?.surroundPair(for: track), let surround714Player {
            let pairs = list.compactMap { offlineManager?.surroundPair(for: $0) }
            surround714Player.play(pair, in: pairs.isEmpty ? [pair] : pairs)
            return
        }
        consecutiveLoadFailures = 0
        let audioItems = list.filter { !$0.isFolder }
        originalQueue = audioItems.isEmpty ? [track] : audioItems
        if isShuffled {
            queue = [track] + originalQueue.filter { $0.id != track.id }.shuffled()
            currentIndex = 0
        } else {
            queue = originalQueue
            currentIndex = queue.firstIndex(where: { $0.id == track.id }) ?? 0
        }
        await loadAndPlayCurrent()
    }

    /// "Reproduzir" do álbum: sempre em ordem (como no app Música), mesmo com o aleatório
    /// ligado antes.
    func playInOrder(list: [DriveItem]) async {
        guard let first = list.first(where: { !$0.isFolder }) else { return }
        isShuffled = false
        await play(track: first, in: list)
    }

    func playShuffled(list: [DriveItem]) async {
        let audioItems = list.filter { !$0.isFolder }
        guard !audioItems.isEmpty else { return }
        let shuffled = audioItems.shuffled()
        if let first = shuffled.first, let pair = offlineManager?.surroundPair(for: first), let surround714Player {
            let pairs = shuffled.compactMap { offlineManager?.surroundPair(for: $0) }
            surround714Player.play(pair, in: pairs.isEmpty ? [pair] : pairs)
            return
        }
        consecutiveLoadFailures = 0
        isShuffled = true
        originalQueue = audioItems
        queue = shuffled
        currentIndex = 0
        await loadAndPlayCurrent()
    }

    // MARK: - Sem pausa entre faixas

    static let gaplessKey = "gaplessPlayback"

    /// Faixa que vem depois da atual (a mesma regra do "próxima").
    private func expectedNextIndex() -> Int? {
        if currentIndex + 1 < queue.count { return currentIndex + 1 }
        if repeatMode == .all, !queue.isEmpty { return 0 }
        return nil
    }

    /// Dá para emendar? Repetir uma, timer "no fim desta faixa" e mixer editado precisam
    /// parar no fim da faixa (ou reaplicar o mixer pelo nome dos canais antes de tocar).
    private var gaplessAllowed: Bool {
        gaplessEnabled
            && repeatMode != .one
            && !sleepAtEndOfTrack
            && remoteOverride == nil
            && muteState.mask == 0
            && !muteState.hasChannelGain
            && mutedChannels.isEmpty
            && channelGains.isEmpty
            && activePreset == nil
            && !(keepMixerBetweenTracks && !savedMix.isEmpty)
    }

    /// Prepara a próxima faixa (só arquivos no iPhone) e põe na fila do player, já com o
    /// tap do mixer instalado: instalar com o som rodando daria um soluço.
    private func prepareGaplessNext() async {
        // currentAudioTrack só existe depois que o tap da atual foi instalado (inspectAudioFormat):
        // antes disso a atual ainda está abrindo e não vale a pena disputar o disco com ela.
        guard gaplessNext == nil, !gaplessPreparing, gaplessAllowed, currentAudioTrack != nil,
              let player, player.currentItem != nil,
              let index = expectedNextIndex(),
              let url = offlineManager?.localURL(for: queue[index]) else { return }
        let track = queue[index]
        let generation = loadGeneration
        gaplessPreparing = true
        defer { gaplessPreparing = false }

        let asset = AVURLAsset(url: url)
        guard let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first else { return }
        // Enquanto abria, a faixa, a fila ou as condições podem ter mudado.
        guard generation == loadGeneration, gaplessNext == nil, gaplessAllowed,
              self.player === player, let current = player.currentItem,
              let again = expectedNextIndex(), queue[again].id == track.id else { return }

        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 12
        // A próxima começa com o Espacial (o "Estéreo" vale só para a faixa em que foi escolhido).
        item.allowedAudioSpatializationFormats = .monoStereoAndMultichannel
        // O tap da próxima é preparado com a atual ainda tocando: começar já nos valores atuais
        // (reforço de volume) evita uma queda rápida de volume na entrada.
        item.audioMix = ChannelMixerTap.makeAudioMix(for: audioTrack, state: muteState, primeOnPrepare: true)
        guard player.canInsert(item, after: current) else { return }
        player.insert(item, after: current)
        player.actionAtItemEnd = .advance
        gaplessNext = GaplessNext(trackID: track.id, item: item, asset: asset)
        attachGaplessObservers(to: item, trackID: track.id, generation: generation)
    }

    /// Observa falha pré-promoção no item pré-carregado: se falhar antes de assumir,
    /// cancela o gapless cedo para a troca normal cuidar da faixa sem travar.
    private func attachGaplessObservers(to item: AVPlayerItem, trackID: String, generation: Int) {
        removeGaplessObservers()
        gaplessStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            Task { @MainActor in
                guard let self,
                      generation == self.loadGeneration,
                      let next = self.gaplessNext,
                      next.trackID == trackID,
                      next.item === observedItem else { return }
                if observedItem.status == .failed {
                    self.cancelGaplessNext()
                }
            }
        }
        gaplessFailObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self,
                      let item,
                      generation == self.loadGeneration,
                      let next = self.gaplessNext,
                      next.trackID == trackID,
                      next.item === item else { return }
                self.cancelGaplessNext()
            }
        }
    }

    private func removeGaplessObservers() {
        gaplessStatusObservation?.invalidate()
        gaplessStatusObservation = nil
        if let failObs = gaplessFailObserver {
            NotificationCenter.default.removeObserver(failObs)
        }
        gaplessFailObserver = nil
    }

    /// Tira a próxima preparada da fila do player (volta a parar no fim da faixa).
    private func cancelGaplessNext() {
        guard let next = gaplessNext else {
            removeGaplessObservers()
            return
        }
        // A fila do player já passou para ela (o aviso de fim ainda não chegou): tirar agora
        // cortaria a música que está tocando. Deixa o promoteGaplessNext assumir.
        if let player, player.currentItem === next.item { return }
        removeGaplessObservers()
        gaplessNext = nil
        if let player {
            player.remove(next.item)
            player.actionAtItemEnd = .pause
        }
    }

    /// Algo mudou (fila, posição, repetir, timer, mixer). Confere no próximo ciclo, e não na
    /// hora: várias mudanças vêm juntas (o aleatório troca a fila e só depois a posição) e,
    /// conferindo no meio, a fila nova era lida com a posição antiga.
    private func scheduleGaplessRevalidation() {
        guard !gaplessRevalidationScheduled else { return }
        gaplessRevalidationScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.gaplessRevalidationScheduled = false
            self.revalidateGaplessNext()
        }
    }

    /// Se a preparada não vale mais, sai da fila do player. Sem preparada (ou depois de tirar),
    /// prepara a certa se der: adicionar música na última faixa, desligar o "repetir uma",
    /// zerar o mixer ou cancelar o timer passam a emendar também.
    private func revalidateGaplessNext() {
        if let next = gaplessNext {
            let stillRight = gaplessAllowed
                && expectedNextIndex().map { queue[$0].id == next.trackID } == true
            guard !stillRight else { return }
            cancelGaplessNext()
            // Já estava tocando (ver cancelGaplessNext): o promote cuida dela.
            guard gaplessNext == nil else { return }
        }
        guard gaplessAllowed else { return }
        Task { await prepareGaplessNext() }
    }

    /// Só mostra o indicador se o carregamento realmente demorar (streaming lento ou rede
    /// travada): em arquivos no iPhone o botão play/pause não pisca nem dá sensação de lag.
    private func setLoading(_ loading: Bool) {
        if !loading {
            loadingIndicatorTask?.cancel()
            loadingIndicatorTask = nil
            if isLoading { isLoading = false }
            return
        }
        guard !isLoading, loadingIndicatorTask == nil else { return }
        loadingIndicatorTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled else { return }
            self.loadingIndicatorTask = nil
            self.isLoading = true
        }
    }

    /// A faixa atual acabou e a próxima já começou a tocar na fila: atualiza a tela,
    /// os observadores e a leitura do formato para ela, sem recriar o player.
    private func promoteGaplessNext() async {
        guard let next = gaplessNext, let player else { return }
        cancelSpatialSwitchTask()
        removeGaplessObservers()
        gaplessNext = nil
        player.actionAtItemEnd = .pause
        // O aviso de fim pode chegar um instante antes de a fila avançar.
        var waited = 0
        while player.currentItem !== next.item, waited < 20 {
            try? await Task.sleep(for: .milliseconds(25))
            waited += 1
        }
        guard self.player === player, player.currentItem === next.item else {
            await nextTrack()
            return
        }

        let index = expectedNextIndex().flatMap { queue[$0].id == next.trackID ? $0 : nil }
            ?? queue.firstIndex(where: { $0.id == next.trackID })
        guard let index else {
            await nextTrack()
            return
        }
        currentIndex = index
        let track = queue[index]
        loadGeneration += 1
        let generation = loadGeneration
        consecutiveLoadFailures = 0
        removeItemObservers()
        resetStateForNewTrack(track)
        setLoading(false)
        waitsForSavedMix = false
        playAfterMixApplied = false
        var info = AudioStreamInfo()
        info.isOffline = true
        streamInfo = info
        currentAudioTrack = nil
        attachItemObservers(to: next.item, generation: generation)
        refreshRouteInfo()
        updateNowPlayingInfo()
        saveSession()
        // Lê canais/formato da nova (e no fim prepara a seguinte) sem travar a troca.
        loadTask?.cancel()
        loadTask = nil
        cancelInspectionTasks()
        let startup = await prepareAudioTrackAndStartPlayback(asset: next.asset, trackID: track.id, generation: generation)
        if let startup {
            inspectTask = Task { @MainActor [weak self] in
                await self?.inspectMetadataInBackground(
                    asset: next.asset,
                    audioTrack: startup.audioTrack,
                    trackID: track.id,
                    generation: generation,
                    formatAlreadyInspected: startup.formatAlreadyInspected
                )
            }
        }
    }

    // MARK: - Última sessão (reabrir o app onde parou)

    private static let sessionKey = "playerSession.v1"

    private struct SavedSession: Codable {
        var queue: [DriveItem]
        var originalQueue: [DriveItem]
        var index: Int
        var time: Double
        var shuffled: Bool
    }

    /// Guarda fila, faixa e posição. Chamado ao pausar, ao trocar de faixa e quando o app
    /// vai para o segundo plano.
    func saveSession() {
        guard remoteOverride == nil, let current = currentTrack, queue.indices.contains(currentIndex) else { return }
        // Sem polling periódico em segundo plano, lê a posição real do AVQueuePlayer antes de salvar.
        let savedTime = livePlaybackTime()
        // Filas enormes (biblioteca inteira): guarda só um trecho em volta da faixa atual.
        let lower = max(0, currentIndex - 200)
        let upper = min(queue.count, currentIndex + 800)
        let slice = Array(queue[lower..<upper])
        let session = SavedSession(
            queue: slice,
            originalQueue: originalQueue.count <= 1000 ? originalQueue : slice,
            index: slice.firstIndex(where: { $0.id == current.id }) ?? 0,
            time: savedTime,
            shuffled: isShuffled
        )
        if let data = try? JSONEncoder().encode(session) {
            UserDefaults.standard.set(data, forKey: Self.sessionKey)
        }
    }

    /// Mostra a última faixa no mini player, pausada. Não abre o áudio aqui: ativar a sessão
    /// ao abrir o app pausaria o que estiver tocando em outro app. O play carrega e pula
    /// para o ponto salvo.
    /// Não faz checagens de disco nem decodificação de capa na thread principal: valida
    /// importações locais e carrega a capa de forma assíncrona após o primeiro frame.
    func restoreSession() {
        guard currentTrack == nil, queue.isEmpty,
              let data = UserDefaults.standard.data(forKey: Self.sessionKey),
              let saved = try? JSONDecoder().decode(SavedSession.self, from: data),
              saved.queue.indices.contains(saved.index) else { return }
        let track = saved.queue[saved.index]

        queue = saved.queue
        originalQueue = saved.originalQueue
        currentIndex = saved.index
        isShuffled = saved.shuffled
        currentTrack = track
        applyRestoredArtwork(for: track)
        currentTwinLabel = offlineManager?.twinLabel(for: track)
        duration = track.durationSeconds ?? 0
        currentTime = saved.time
        pendingResume = (track.id, saved.time)

        scheduleRestoredQueueValidation(expectedGeneration: loadGeneration)
    }

    /// Aplica capa já presente no cache em memória e carrega em segundo plano se faltar,
    /// sem bloquear o primeiro frame.
    private func applyRestoredArtwork(for track: DriveItem) {
        restoredArtworkTask?.cancel()
        restoredArtworkTask = nil

        let filename = track.artworkFilename
        let cachedImage = offlineManager?.cachedArtworkImage(for: filename, size: .full)
        currentArtwork = cachedImage

        guard let filename, !filename.isEmpty, let offline = offlineManager else { return }
        guard cachedImage == nil else { return }

        let expectedTrackID = track.id
        restoredArtworkTask = Task { @MainActor [weak self] in
            let image = await offline.loadArtworkImage(for: filename, size: .full)
            guard let self, !Task.isCancelled,
                  self.currentTrack?.id == expectedTrackID,
                  self.currentTrack?.artworkFilename == filename else { return }

            if self.currentArtwork !== image {
                self.currentArtwork = image
            }
            self.restoredArtworkTask = nil
        }
    }

    /// Valida em segundo plano se importações locais restauradas na fila ainda existem no disco
    /// e remove da `queue` e `originalQueue` as que foram apagadas fora do app.
    private func scheduleRestoredQueueValidation(expectedGeneration: Int) {
        sessionValidationTask?.cancel()
        sessionValidationTask = nil

        guard let offline = offlineManager else { return }
        let itemsToCheck = queue + originalQueue
        guard itemsToCheck.contains(where: \.isLocalImport) else { return }

        sessionValidationTask = Task { @MainActor [weak self] in
            let missingIDs = await offline.missingLocalImportIDs(in: itemsToCheck)
            guard let self, !Task.isCancelled else { return }
            self.sessionValidationTask = nil
            guard !missingIDs.isEmpty else { return }

            let playbackStarted = self.loadGeneration != expectedGeneration || self.isPlaying || self.player != nil
            let currentID = self.currentTrack?.id
            let keep: (DriveItem) -> Bool = { item in
                guard item.isLocalImport && missingIDs.contains(item.id) else { return true }
                return playbackStarted && item.id == currentID
            }

            let newQueue = self.queue.filter(keep)
            let newOriginalQueue = self.originalQueue.filter(keep)
            guard newQueue.count != self.queue.count || newOriginalQueue.count != self.originalQueue.count else { return }

            self.queue = newQueue
            self.originalQueue = newOriginalQueue

            if let currentID, let idx = newQueue.firstIndex(where: { $0.id == currentID }) {
                self.currentIndex = idx
            } else if newQueue.isEmpty {
                self.restoredArtworkTask?.cancel()
                self.restoredArtworkTask = nil
                self.currentIndex = 0
                self.currentTrack = nil
                self.currentArtwork = nil
                self.currentTwinLabel = nil
                self.duration = 0
                self.currentTime = 0
                self.pendingResume = nil
            } else {
                let nextIndex = min(self.currentIndex, newQueue.count - 1)
                let nextTrack = newQueue[nextIndex]
                self.currentIndex = nextIndex
                self.currentTrack = nextTrack
                self.pendingResume = nil
                self.currentTime = 0
                self.duration = nextTrack.durationSeconds ?? 0
                self.currentTwinLabel = self.offlineManager?.twinLabel(for: nextTrack)
                self.applyRestoredArtwork(for: nextTrack)
            }
        }
    }

    #if DEBUG
    /// Carrega uma faixa de demonstração em memória (apenas para testes de UI/performance no
    /// Simulador via `-uiTestSampleTrack`, sem tocar na AVAudioSession nem salvar sessão).
    func loadUITestSampleTrack() {
        var sample = DriveItem(
            id: "ui-test-atmos",
            name: "Teste Atmos.m4a",
            mimeType: "audio/mp4",
            size: nil,
            folderName: nil
        )
        sample.metaTitle = "Teste Atmos"
        sample.metaArtist = "Octo Lab"
        sample.metaAlbum = "Simulador"
        sample.durationSeconds = 210
        sample.channelCount = 6
        sample.isAtmos = true

        queue = [sample]
        originalQueue = [sample]
        currentIndex = 0
        currentTrack = sample
        duration = 210
        channelLabels = ["L", "R", "C", "LFE", "Ls", "Rs"]
        spatialAllowed = true
        spatialSuspendedForMixer = false

        var info = AudioStreamInfo()
        info.isInspected = true
        info.sourceCodec = "E-AC-3"
        info.isEAC3 = true
        info.isAtmosJOC = true
        info.jocComplexity = 16
        info.sourceChannels = 6
        info.outputChannels = 2
        info.outputPortName = "Alto-falante"
        info.isSpatialAudioEnabled = false
        info.appSpatialOff = false
        info.layoutLabels = channelLabels
        streamInfo = info

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 240))
        currentArtwork = renderer.image { ctx in
            UIColor(red: 0.72, green: 0.34, blue: 0.16, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
            UIColor(red: 0.92, green: 0.56, blue: 0.24, alpha: 1).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 40, y: 40, width: 160, height: 160))
        }
    }
    #endif

    // MARK: - Fila

    /// Liga/desliga o aleatório. Embaralha uma vez só (cada faixa toca uma vez)
    /// e, ao desligar, volta à ordem original a partir da faixa atual.
    func toggleShuffle() {
        isShuffled.toggle()
        guard let current = currentTrack, !queue.isEmpty else { return }
        if isShuffled {
            let rest = queue.filter { $0.id != current.id }.shuffled()
            queue = [current] + rest
            currentIndex = 0
        } else {
            let base = originalQueue.isEmpty ? queue : originalQueue
            queue = base
            currentIndex = queue.firstIndex(where: { $0.id == current.id }) ?? 0
        }
    }

    /// Faixas que vêm depois da atual.
    var upNext: [DriveItem] {
        guard currentIndex + 1 < queue.count else { return [] }
        return Array(queue[(currentIndex + 1)...])
    }

    func playNext(_ track: DriveItem) async {
        guard currentTrack != nil, !queue.isEmpty else {
            await play(track: track, in: [track])
            return
        }
        // A faixa que já está tocando não entra de novo.
        guard track.id != currentTrack?.id else { return }
        // Já estava em "A seguir": muda de lugar em vez de tocar duas vezes.
        removeFromUpcoming(track.id)
        queue.insert(track, at: min(currentIndex + 1, queue.count))
        if let current = currentTrack, let idx = originalQueue.firstIndex(where: { $0.id == current.id }) {
            originalQueue.insert(track, at: idx + 1)
        } else {
            originalQueue.append(track)
        }
    }

    func addToQueue(_ track: DriveItem) async {
        guard currentTrack != nil, !queue.isEmpty else {
            await play(track: track, in: [track])
            return
        }
        guard track.id != currentTrack?.id else { return }
        // Já estava em "A seguir": vai para o fim (como o "Tocar por último" do app Música).
        removeFromUpcoming(track.id)
        queue.append(track)
        originalQueue.append(track)
    }

    /// Tira a faixa só do que ainda vai tocar (depois da atual), nas duas ordens
    /// (a tocando e a original, usada ao desligar o aleatório). O que já tocou fica.
    private func removeFromUpcoming(_ id: String) {
        if currentIndex + 1 < queue.count {
            let head = queue[...currentIndex]
            let tail = queue[(currentIndex + 1)...].filter { $0.id != id }
            queue = Array(head) + tail
        }
        if let current = currentTrack, let idx = originalQueue.firstIndex(where: { $0.id == current.id }) {
            let head = originalQueue[...idx]
            let tail = originalQueue[(idx + 1)...].filter { $0.id != id }
            originalQueue = Array(head) + tail
        } else {
            originalQueue.removeAll { $0.id == id }
        }
    }

    /// Arquivos apagados do iPhone. Os que só existiam aqui (importados, Wi-Fi, Finder) saem
    /// da fila: ao chegar neles o player tentava buscar no Drive um id "local-…" que não existe
    /// lá. Os do Drive ficam (tocam por streaming). A faixa atual continua até o fim.
    func tracksDeleted(_ items: [DriveItem]) {
        let gone = Set(items.filter(\.isLocalImport).map(\.id))
        guard !gone.isEmpty, !queue.isEmpty else { return }
        let currentID = currentTrack?.id
        let keep: (DriveItem) -> Bool = { !gone.contains($0.id) || $0.id == currentID }
        let newQueue = queue.filter(keep)
        guard newQueue.count != queue.count else { return }
        queue = newQueue
        originalQueue = originalQueue.filter(keep)
        currentIndex = queue.firstIndex { $0.id == currentID } ?? min(currentIndex, max(queue.count - 1, 0))
    }

    /// Remove itens de "A seguir" (offsets relativos à lista upNext).
    func removeUpNext(atOffsets offsets: IndexSet) {
        let absolute = offsets.map { currentIndex + 1 + $0 }.filter { queue.indices.contains($0) }
        let removedIDs = Set(absolute.map { queue[$0].id })
        for idx in absolute.sorted(by: >) {
            queue.remove(at: idx)
        }
        originalQueue.removeAll { removedIDs.contains($0.id) && $0.id != currentTrack?.id }
    }

    /// Reordena "A seguir" (offsets relativos à lista upNext).
    func moveUpNext(fromOffsets source: IndexSet, toOffset destination: Int) {
        var upcoming = upNext
        upcoming.move(fromOffsets: source, toOffset: destination)
        queue = Array(queue[...currentIndex]) + upcoming
        // Sem aleatório, a ordem escolhida pelo usuário passa a ser a "original"
        // (senão ligar e desligar o aleatório desfazia a reordenação).
        if !isShuffled { originalQueue = queue }
    }

    /// Pula direto para uma faixa de "A seguir".
    func jumpToUpNext(offset: Int) async {
        let target = currentIndex + 1 + offset
        guard queue.indices.contains(target) else { return }
        currentIndex = target
        await loadAndPlayCurrent()
    }

    // MARK: - Timer para dormir

    func setSleepTimer(minutes: Int) {
        cancelSleepTimer()
        sleepTimerEnd = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.fadeOutAndPause()
        }
    }

    func setSleepAtEndOfTrack() {
        cancelSleepTimer()
        sleepAtEndOfTrack = true
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimerEnd = nil
        sleepAtEndOfTrack = false
    }

    /// Abaixa o volume em ~6 s e pausa (menos brusco para quem está pegando no sono).
    private func fadeOutAndPause() async {
        guard let first = player, isPlaying else {
            sleepTimerEnd = nil
            sleepTask = nil
            return
        }
        let startVolume = first.volume
        var fading: AVPlayer = first
        for step in 1...20 {
            // Timer cancelado/trocado no meio do fade: restaura o volume e NÃO mexe no
            // novo timer (antes o `defer` apagava o timer que o usuário acabou de ligar).
            if Task.isCancelled {
                fading.volume = startVolume
                return
            }
            // Faixa trocada no meio do fade: continua o fade no player novo.
            if let current = player, current !== fading {
                fading.volume = startVolume
                fading = current
            }
            fading.volume = startVolume * Float(20 - step) / 20
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        if Task.isCancelled {
            fading.volume = startVolume
            return
        }
        player?.pause()
        isPlaying = false
        fading.volume = startVolume
        sleepTimerEnd = nil
        sleepTask = nil
        updateNowPlayingInfo()
    }

    // MARK: - A/B Espacial x Estéreo

    /// Troca Espacial ⇄ Estéreo em andamento (toques repetidos esperam a troca terminar).
    private var spatialSwitchTask: Task<Void, Never>?
    /// Geração da troca espacial: evita que uma tarefa cancelada limpe uma troca nova no `defer`.
    private var spatialSwitchGeneration = 0

    private func cancelSpatialSwitchTask() {
        let hadTask = spatialSwitchTask != nil
        spatialSwitchGeneration += 1
        spatialSwitchTask?.cancel()
        spatialSwitchTask = nil
        if hadTask {
            player?.volume = 1
        }
    }

    func toggleSpatialAB() {
        guard spatialSwitchTask == nil else { return }
        let wantSpatial = !spatialAllowed
        // Em Atmos/E-AC-3 com mixer editado, religar o Espacial exige limpar as edições
        // por canal — caso contrário `updateAudioMix()` suspenderia o Espacial de novo.
        if wantSpatial && spatialSuspendedForMixer {
            clearChannelEditsForSpatial()
        }
        spatialSuspendedForMixer = false
        spatialAllowed = wantSpatial
        // Atualiza o selo imediatamente (sem esperar os ~400–670 ms da transição de volume).
        if streamInfo.appSpatialOff != !wantSpatial {
            var updated = streamInfo
            updated.appSpatialOff = !wantSpatial
            streamInfo = updated
        }
        // Mudar o formato espacial com a música tocando faz o iOS remontar a cadeia de áudio:
        // o som cortava seco ("travada"). Agora abaixa o volume em ~90 ms, troca, espera a
        // cadeia assentar e volta suave, como uma transição.
        guard let p = player, p.timeControlStatus == .playing else {
            applySwitchedSpatial()
            return
        }
        let base = p.volume
        spatialSwitchGeneration += 1
        let generation = spatialSwitchGeneration
        spatialSwitchTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.spatialSwitchGeneration == generation {
                    if self.player === p { p.volume = base }
                    self.spatialSwitchTask = nil
                }
            }
            for step in stride(from: 5, through: 0, by: -1) {
                guard let self, !Task.isCancelled, self.spatialSwitchGeneration == generation, p === self.player else { return }
                p.volume = base * Float(step) / 6
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
            guard let self, !Task.isCancelled, self.spatialSwitchGeneration == generation, p === self.player else { return }
            self.applySwitchedSpatial(refreshNow: false)
            try? await Task.sleep(nanoseconds: 180_000_000)
            for step in 1...10 {
                guard !Task.isCancelled, self.spatialSwitchGeneration == generation, p === self.player else { return }
                p.volume = base * Float(step) / 10
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, self.spatialSwitchGeneration == generation, p === self.player else { return }
            self.refreshRouteInfo()
        }
    }

    /// Limpa apenas as edições por canal (mantendo o volume geral/master) ao religar o Espacial em Atmos/E-AC-3.
    private func clearChannelEditsForSpatial() {
        activePreset = nil
        soloChannel = nil
        savedMix = SavedChannelMix()
        mutedChannels.removeAll()
        channelGains.removeAll()
        muteState.mask = 0
        muteState.setSoloMakeup(1)
        muteState.resetGains()
    }

    private func applySwitchedSpatial(refreshNow: Bool = true) {
        applySpatialSetting(to: player?.currentItem)
        // E-AC-3 com canais editados: religar o Spatial faria o mixer parar de funcionar
        // em silêncio. updateAudioMix volta a suspender e mostra o aviso no Mixer.
        updateAudioMix()
        guard refreshNow else { return }
        // A rota pode levar um instante para refletir a mudança.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            self.refreshRouteInfo()
        }
    }

    private func applySpatialSetting(to item: AVPlayerItem?) {
        guard let item else { return }
        item.allowedAudioSpatializationFormats = spatialAllowed ? .monoStereoAndMultichannel : []
    }

    // MARK: - Medidor por canal

    /// Chame ao abrir uma tela que mostra os níveis (Palco, Sinal) e `endMetering` ao fechar.
    func beginMetering() {
        meteringClients += 1
        guard meteringClients == 1 else { return }
        muteState.meteringEnabled = !powerMonitor.profile.isMeteringSuspended
        updateAudioMix()
        syncMeterTimer()
    }

    func endMetering() {
        meteringClients = max(0, meteringClients - 1)
        guard meteringClients == 0 else { return }
        muteState.meteringEnabled = false
        syncMeterTimer()
        meter.reset()
        updateAudioMix()
    }

    /// Mantém o timer de metering ativo apenas quando o Palco está aberto, tocando, em primeiro
    /// plano e fora de estresse térmico crítico (15 Hz normal, 5 Hz econômico, suspenso em `.critical`).
    private func syncMeterTimer() {
        let targetInterval = powerMonitor.profile.audioPlayerMeterInterval
        let shouldEnableTapMetering = meteringClients > 0 && !powerMonitor.profile.isMeteringSuspended
        if muteState.meteringEnabled != shouldEnableTapMetering {
            muteState.meteringEnabled = shouldEnableTapMetering
        }

        let shouldRun = meteringClients > 0 && isPlaying && lifecycle.isForeground && targetInterval != nil
        if shouldRun, let interval = targetInterval {
            if meterTimer != nil, activeMeterInterval == interval { return }
            meterTimer?.invalidate()
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.pollLevels() }
            }
            RunLoop.main.add(timer, forMode: .common)
            meterTimer = timer
            activeMeterInterval = interval
        } else {
            if let timer = meterTimer {
                timer.invalidate()
                meterTimer = nil
                activeMeterInterval = nil
            }
            if !isPlaying || targetInterval == nil {
                meter.reset()
            }
        }
    }

    // MARK: - Volume por canal (mixer)

    func setGain(_ value: Float, channel: Int, remember: Bool = true) {
        activePreset = nil
        let clamped = min(max(value, 0), 1)
        if clamped >= 0.999 {
            channelGains.removeValue(forKey: channel)
        } else {
            channelGains[channel] = clamped
        }
        muteState.setGain(clamped, channel: channel)
        updateAudioMix()
        if remember {
            rememberMix()
        }
    }

    /// Volta todos os canais a 100% e sem mudo.
    func resetMixer() {
        activePreset = nil
        soloChannel = nil
        savedMix = SavedChannelMix()
        channelGains.removeAll()
        muteState.resetGains()
        mutedChannels.removeAll()
        applyChannelMuteMask()
    }

    private func pollLevels() {
        let count = max(channelLabels.count, streamInfo.sourceChannels)
        guard count > 0 else { return }
        let raw = muteState.readLevels(count: count)
        let previous = meter.levels
        var next = previous.count == count ? previous : Array(repeating: 0, count: count)
        for i in 0..<count {
            // RMS linear -> 0...1 numa faixa de 60 dB
            let db = raw[i] > 0.000_001 ? 20 * log10(raw[i]) : -120
            let target = isPlaying ? min(max((db + 60) / 60, 0), 1) : 0
            // Sobe rápido, desce devagar (como um VU)
            next[i] = target > next[i] ? target : max(target, next[i] * 0.80)
        }
        meter.update(next)
    }

    /// Restaura a última sessão salva quando ainda não há fila nem faixa carregada
    /// (ex.: app acordado em segundo plano por Siri, Atalhos, Central de Controle ou tela bloqueada).
    private func restoreSessionIfNeeded() {
        if queue.isEmpty || currentTrack == nil {
            restoreSession()
        }
    }

    /// Ponto único para comandos externos de tocar/pausar (App Intents, Botão de Ação, Atalhos):
    /// respeita o `remoteOverride` ativo (7.1.4, Stems, Comparar) sem disparar `.mainPlayerWillPlay`,
    /// restaura a sessão no arranque a frio e só retorna depois que o áudio realmente começa.
    func handleExternalTogglePlayPause() async {
        if let other = remoteOverride {
            other.remoteToggle()
            return
        }
        restoreSessionIfNeeded()
        await togglePlayPauseAsync()
    }

    /// Ponto único para comandos externos de próxima faixa (App Intents e tela bloqueada):
    /// respeita `remoteOverride`, restaura a sessão se o app foi encerrado e aguarda o início do som.
    func handleExternalNextTrack() async {
        if let other = remoteOverride {
            other.remoteNext()
            return
        }
        restoreSessionIfNeeded()
        await nextTrack()
    }

    /// Ponto único para comandos externos de faixa anterior (App Intents e tela bloqueada):
    /// respeita `remoteOverride`, restaura a sessão se o app foi encerrado e aguarda o início do som.
    func handleExternalPreviousTrack() async {
        if let other = remoteOverride {
            other.remotePrevious()
            return
        }
        restoreSessionIfNeeded()
        await previousTrack()
    }

    private enum TogglePlayPauseAction {
        case none
        case loadAndPlayCurrent
        case resumeStreamWithFreshToken
    }

    /// Executa a parte síncrona de play/pause (sessão, pausa, reinício no fim da faixa e Now Playing)
    /// e devolve a ação assíncrona pendente, quando houver.
    private func beginTogglePlayPause() -> TogglePlayPauseAction {
        restoreSessionIfNeeded()
        guard let player else {
            // Sem player (sessão restaurada ou faixa falhou antes): ativa a sessão de áudio
            // na hora (para o comando da tela bloqueada não cair no Apple Music) e sinaliza o carregamento.
            if !isPlaying, currentTrack != nil, queue.indices.contains(currentIndex) {
                takeOverPlayback()
                ensureAudioSessionActive()
                consecutiveLoadFailures = 0
                return .loadAndPlayCurrent
            }
            return .none
        }
        if isPlaying {
            isPlaying = false
            player.pause()
            setLoading(false)
            saveSession()
        } else {
            takeOverPlayback()
            ensureAudioSessionActive()
            let playbackTime = livePlaybackTime()
            // Fila terminou (repetir desligado): play recomeça a faixa em vez de não fazer nada.
            if duration > 0, playbackTime >= duration - 0.5 {
                seek(to: 0)
            }
            if let expiry = streamTokenExpiry, expiry.timeIntervalSinceNow < 120 {
                // Pausada por muito tempo: o token do streaming venceu (ou está vencendo) e o
                // Drive recusaria o resto do arquivo. Troca o item por um com token novo.
                return .resumeStreamWithFreshToken
            }
            player.play()
            isPlaying = true
        }
        refreshRouteInfo()
        updateNowPlayingInfo()
        return .none
    }

    private func togglePlayPauseAsync() async {
        switch beginTogglePlayPause() {
        case .none:
            return
        case .loadAndPlayCurrent:
            // Aguarda o início do som antes de retornar (essencial para AudioPlaybackIntent).
            await loadAndPlayCurrent()
        case .resumeStreamWithFreshToken:
            await resumeStreamWithFreshTokenAsync()
        }
    }

    func togglePlayPause() {
        switch beginTogglePlayPause() {
        case .none:
            return
        case .loadAndPlayCurrent:
            Task { await loadAndPlayCurrent() }
        case .resumeStreamWithFreshToken:
            resumeStreamWithFreshToken()
        }
    }

    func nextTrack() async {
        guard !queue.isEmpty else { return }
        guard let nextIdx = expectedNextIndex() else {
            loadTask?.cancel()
            loadTask = nil
            cancelInspectionTasks()
            player?.pause()
            isPlaying = false
            setLoading(false)
            updateNowPlayingInfo()
            return
        }
        // Se a próxima já está preparada na fila do AVQueuePlayer, avança direto sem
        // recriar o player (troca instantânea, sem atraso no botão de play).
        if let next = gaplessNext, next.trackID == queue[nextIdx].id,
           next.item.status != .failed,
           let player, player.items().contains(next.item) {
            takeOverPlayback()
            ensureAudioSessionActive()
            if player.currentItem !== next.item {
                player.advanceToNextItem()
            }
            if !isPlaying {
                player.play()
                isPlaying = true
            }
            await promoteGaplessNext()
            return
        }
        currentIndex = nextIdx
        await loadAndPlayCurrent()
    }

    func previousTrack() async {
        guard !queue.isEmpty else { return }
        if livePlaybackTime() > 3.0 {
            if player == nil {
                // Arranque a frio com sessão restaurada: reinicia do 0:00 e inicia o áudio.
                pendingResume = nil
                await loadAndPlayCurrent()
            } else {
                seek(to: 0)
            }
            return
        }
        if currentIndex > 0 {
            currentIndex -= 1
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
        } else {
            if player == nil {
                pendingResume = nil
                await loadAndPlayCurrent()
            } else {
                seek(to: 0)
            }
            return
        }
        await loadAndPlayCurrent()
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, max(duration, 0)))
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = clamped
        updateNowPlayingInfo()
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    func toggleMute(channel: Int) {
        activePreset = nil
        soloChannel = nil
        if mutedChannels.contains(channel) {
            mutedChannels.remove(channel)
        } else {
            mutedChannels.insert(channel)
        }
        applyChannelMuteMask()
        rememberMix()
    }

    func solo(channel: Int) {
        activePreset = nil
        let total = max(channelLabels.count, streamInfo.sourceChannels)
        guard total > 1 else { return }
        let allExcept = Set((0..<total).filter { $0 != channel })
        if mutedChannels == allExcept {
            mutedChannels.removeAll()
            soloChannel = nil
        } else {
            mutedChannels = allExcept
            soloChannel = channel
        }
        applyChannelMuteMask()
        rememberMix()
    }

    // MARK: - Predefinições

    /// Aplica uma predefinição (mudos e volumes pelo nome do canal) na faixa atual.
    func applyPreset(_ preset: ChannelPreset) {
        soloChannel = nil
        applyPresetToCurrentChannels(preset)
        rememberMix()
        // Depois de rememberMix: a predefinição continua valendo nas próximas faixas.
        activePreset = preset
    }

    private func applyPresetToCurrentChannels(_ preset: ChannelPreset, primeOnPrepare: Bool = false) {
        let mix = preset.apply(to: channelLabels)
        mutedChannels = mix.muted
        channelGains = mix.gains
        muteState.resetGains()
        for (ch, g) in mix.gains { muteState.setGain(g, channel: ch) }
        applyChannelMuteMask(primeOnPrepare: primeOnPrepare)
    }

    /// Guarda o mixer atual como predefinição do usuário.
    func saveCurrentMixAsPreset(named name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = ChannelPreset.capture(
            name: clean.isEmpty ? "Minha predefinição" : clean,
            labels: channelLabels, muted: mutedChannels, gains: channelGains
        )
        (presetStore ?? ChannelPresetStore.shared).add(preset)
        activePreset = preset
    }

    /// Guarda o mixer atual por nome de canal (para as próximas faixas).
    private func rememberMix() {
        guard keepMixerBetweenTracks, !channelLabels.isEmpty else { return }
        savedMix = SavedChannelMix.capture(labels: channelLabels, muted: mutedChannels, gains: channelGains, soloChannel: soloChannel)
    }

    /// Reaplica o mixer guardado nos canais da faixa atual (chamado quando eles são lidos).
    /// Não sobrescreve o que está guardado: um solo no LFE segue valendo depois de uma faixa estéreo.
    private func applySavedMixIfNeeded() {
        if keepMixerBetweenTracks, let preset = activePreset, !channelLabels.isEmpty {
            applyPresetToCurrentChannels(preset, primeOnPrepare: true)
            return
        }
        guard keepMixerBetweenTracks, !savedMix.isEmpty, !channelLabels.isEmpty else { return }
        let mix = savedMix.apply(to: channelLabels)
        guard !mix.muted.isEmpty || !mix.gains.isEmpty else { return }
        if let solo = savedMix.soloLabel, let idx = channelLabels.firstIndex(of: solo) { soloChannel = idx }
        mutedChannels = mix.muted
        channelGains = mix.gains
        muteState.resetGains()
        for (ch, g) in mix.gains { muteState.setGain(g, channel: ch) }
        applyChannelMuteMask(primeOnPrepare: true)
    }

    private func startDeferredPlaybackIfNeeded() {
        guard playAfterMixApplied else { return }
        playAfterMixApplied = false
        guard isPlaying, let player else { return }
        player.play()
    }

    private func applyChannelMuteMask(primeOnPrepare: Bool = false) {
        var mask: UInt32 = 0
        for ch in mutedChannels where ch >= 0 && ch < 32 {
            mask |= (UInt32(1) << ch)
        }
        muteState.mask = mask
        // Um canal só tocando: com a opção ligada, ganha +6 dB (com o limitador suave).
        let total = max(channelLabels.count, streamInfo.sourceChannels)
        let audible = total - mutedChannels.filter { $0 >= 0 && $0 < total }.count
        let isolated = soloMakeupEnabled && total > 1 && audible == 1
        muteState.setSoloMakeup(isolated ? Float(pow(10, Self.soloMakeupDB / 20)) : 1)
        updateAudioMix(primeOnPrepare: primeOnPrepare)
    }

    /// O tap só fica ligado quando precisa: canal mudo ou medidor aberto.
    private func updateAudioMix(primeOnPrepare: Bool = false) {
        // Mixer editado: a próxima preparada dividiria o mesmo estado de mudo/volume
        // (por número de canal, não por nome). Sem pausa só com o mixer neutro.
        scheduleGaplessRevalidation()
        guard let item = player?.currentItem else { return }
        // Mudo e ganho por canal só funcionam sobre PCM: em E-AC-3 o Spatial/Atmos do iOS
        // passa por fora do tap, então desligamos o Spatial enquanto houver edição.
        // O reforço de volume geral não conta: guardado entre sessões, ele desligava o
        // Espacial de toda faixa Atmos, com "Restaurar" sem efeito.
        let editsChannels = muteState.mask != 0 || muteState.hasChannelGain
        if editsChannels, streamInfo.isEAC3, spatialAllowed {
            spatialAllowed = false
            spatialSuspendedForMixer = true
            applySpatialSetting(to: item)
            refreshRouteInfo()
        } else if !editsChannels, spatialSuspendedForMixer {
            spatialSuspendedForMixer = false
            spatialAllowed = true
            applySpatialSetting(to: item)
            refreshRouteInfo()
        }
        // O tap fica instalado a faixa inteira (instalado antes de o som começar). Antes ele
        // entrava ao abrir o Palco e saía ao fechar: cada troca de audioMix faz o iOS remontar
        // a cadeia de áudio, e a música dava um soluço a cada troca de painel. Sem nada a fazer
        // (sem mudo, volume ou medidor) o processamento do tap retorna na hora.
        if item.audioMix == nil, let track = currentAudioTrack {
            item.audioMix = ChannelMixerTap.makeAudioMix(for: track, state: muteState, primeOnPrepare: primeOnPrepare)
        }
    }

    /// Estado por faixa zerado ao trocar de música (carregando do zero ou emendando sem pausa).
    private func resetStateForNewTrack(_ track: DriveItem) {
        #if DEBUG
        clockFrozenForTesting = false
        #endif
        restoredArtworkTask?.cancel()
        restoredArtworkTask = nil
        sessionValidationTask?.cancel()
        sessionValidationTask = nil
        cancelSpatialSwitchTask()
        cancelStallWatchdog()
        cancelUnexpectedPauseReconciliation()
        cancelProactiveTokenRefresh()
        stallRecoveryAttempts = 0
        lastStallRecoveryPosition = nil
        isAudioSessionInterrupted = false
        streamTokenExpiry = nil
        streamRecoveryPosition = nil
        resumeAt = (pendingResume?.id == track.id) ? pendingResume?.time : nil
        pendingResume = nil
        errorMessage = nil
        currentTrack = track
        currentAudioTrack = nil
        channelLabels = []
        if !keepMixerBetweenTracks { activePreset = nil }
        mutedChannels.removeAll()
        soloChannel = nil
        muteState.mask = 0
        muteState.setSoloMakeup(1)
        // Zera o `streamInfo` antes de restaurar `spatialAllowed`: evita que o HUD de
        // "Dolby Atmos / Áudio Espacial" dispare com o formato da faixa anterior.
        streamInfo = AudioStreamInfo()
        // "Estéreo" vale só para a faixa em que foi escolhido (como diz o aviso): a próxima
        // começa com o Espacial de novo.
        spatialSuspendedForMixer = false
        spatialAllowed = true
        muteState.resetLevels()
        muteState.resetGains()
        channelGains.removeAll()
        meter.reset()
        currentArtwork = offlineManager?.artworkImage(for: track.artworkFilename)
        currentTwinLabel = offlineManager?.twinLabel(for: track)
        currentTime = 0
        duration = track.durationSeconds ?? 0
    }

    /// - Parameter autoplay: false = deixa a faixa pronta e pausada (fim do timer "no fim desta faixa").
    private func loadAndPlayCurrent(autoplay: Bool = true) async {
        loadTask?.cancel()
        loadTask = nil
        cancelInspectionTasks()
        guard queue.indices.contains(currentIndex) else { return }
        let track = queue[currentIndex]
        loadGeneration += 1
        let generation = loadGeneration

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoadAndPlay(track: track, generation: generation, autoplay: autoplay)
        }
        loadTask = task
        await task.value
    }

    private func performLoadAndPlay(track: DriveItem, generation: Int, autoplay: Bool) async {
        defer {
            if loadGeneration == generation {
                loadTask = nil
            }
        }
        guard !Task.isCancelled, generation == loadGeneration else { return }

        cleanupPlayerObservers()
        // Solta o player da faixa anterior já aqui: se esta não carregar, o play não pode
        // voltar a tocar a música antiga com a tela mostrando a nova.
        player = nil
        gaplessNext = nil
        resetStateForNewTrack(track)
        setLoading(true)

        let localURL = offlineManager?.localURL(for: track)
        var info = AudioStreamInfo()
        info.isOffline = (localURL != nil)
        streamInfo = info
        refreshRouteInfo()

        do {
            let asset: AVURLAsset
            if let localURL {
                asset = AVURLAsset(url: localURL)
            } else if track.isLocalImport {
                // Só existia no iPhone e foi apagada: não há o que buscar no Drive.
                throw NSError(domain: "Octo", code: 404, userInfo: [
                    NSLocalizedDescriptionKey: "O arquivo \(track.name) não está mais no iPhone."
                ])
            } else {
                guard let authService, let driveService else {
                    throw AuthError.notSignedIn
                }
                let token = try await authService.validAccessToken(minValidity: Self.streamTokenMargin)
                // Outra faixa foi pedida enquanto o token era renovado: desiste desta.
                guard !Task.isCancelled, generation == loadGeneration else { return }
                let url = driveService.mediaURL(for: track.id)
                if track.isRawDolbyStream {
                    // AC-3/E-AC-3 cru não toca por streaming no AVFoundation (só como arquivo):
                    // baixa para um cache temporário e toca localmente.
                    let cached = try await Self.cachedDolbyFile(for: track, from: url, token: token)
                    guard !Task.isCancelled, generation == loadGeneration else { return }
                    asset = AVURLAsset(url: cached)
                } else {
                    asset = Self.streamingAsset(url: url, token: token, track: track)
                    streamTokenExpiry = authService.accessTokenExpiry
                }
            }

            guard !Task.isCancelled, generation == loadGeneration else { return }

            let playerItem = AVPlayerItem(asset: asset)
            playerItem.preferredForwardBufferDuration = 12
            applySpatialSetting(to: playerItem)

            let avPlayer = AVQueuePlayer(items: [playerItem])
            avPlayer.actionAtItemEnd = .pause
            avPlayer.automaticallyWaitsToMinimizeStalling = true
            cleanupPlayerObservers()
            self.player = avPlayer

            attachItemObservers(to: playerItem, generation: generation)

            timeControlObservation = avPlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.handlePlayerTimeControlChange(for: p)
                }
            }

            waitingReasonObservation = avPlayer.observe(\.reasonForWaitingToPlay, options: [.new]) { [weak self] p, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.handlePlayerTimeControlChange(for: p)
                }
            }

            attachTimeObserver()

            takeOverPlayback()
            ensureAudioSessionActive()
            // Só toca depois que o tap estiver instalado (instalar com o som rodando dá um
            // soluço) e, com mixer guardado, depois que os canais forem lidos e o mute aplicado.
            waitsForSavedMix = keepMixerBetweenTracks && (!savedMix.isEmpty || activePreset != nil)
            playAfterMixApplied = autoplay
            isPlaying = autoplay
            if autoplay {
                scheduleProactiveTokenRefreshIfNeeded()
            }
            refreshRouteInfo()
            updateNowPlayingInfo()
            saveSession()

            // Aguarda apenas a fase de partida (faixa de áudio, tap, mixer guardado e player.play())
            // antes de retornar, para que AudioPlaybackIntent não devolva ao iOS antes do som começar.
            // Metadados lentos (capa embutida, duração, dec3 Atmos e próxima sem pausa) ficam em paralelo.
            let startup = await prepareAudioTrackAndStartPlayback(asset: asset, trackID: track.id, generation: generation)
            if let startup {
                cancelInspectionTasks()
                inspectTask = Task { @MainActor [weak self] in
                    await self?.inspectMetadataInBackground(
                        asset: asset,
                        audioTrack: startup.audioTrack,
                        trackID: track.id,
                        generation: generation,
                        formatAlreadyInspected: startup.formatAlreadyInspected
                    )
                }
            }
        } catch {
            // Cancelamento por troca de faixa não é erro: não mostra alerta nem limpa `isLoading` da nova faixa.
            // Só ignora URLError(.cancelled) se esta tarefa foi de fato cancelada ou substituída.
            if Task.isCancelled || (Self.isCancellationError(error) && generation != loadGeneration) { return }
            guard generation == loadGeneration else { return }
            loadTask = nil
            await failCurrentTrack(message: error.localizedDescription, generation: generation, wasPlaying: true)
        }
    }

    /// Asset de streaming do Drive com o token no cabeçalho.
    private static func streamingAsset(url: URL, token: String, track: DriveItem) -> AVURLAsset {
        var options: [String: Any] = [
            "AVURLAssetHTTPHeaderFieldsKey": ["Authorization": "Bearer \(token)"]
        ]
        if let mime = track.streamingMIMEType {
            options[AVURLAssetOverrideMIMETypeKey] = mime
        }
        return AVURLAsset(url: url, options: options)
    }

    /// Observa o item atual: pronto ou com erro, buffer/stall, fim da faixa e falha no meio da faixa.
    private func attachItemObservers(to playerItem: AVPlayerItem, generation: Int) {
        statusObservation = playerItem.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, generation == self.loadGeneration, item === self.player?.currentItem else { return }
                switch item.status {
                case .readyToPlay:
                    self.setLoading(false)
                    self.consecutiveLoadFailures = 0
                    let secs = CMTimeGetSeconds(item.duration)
                    if secs.isFinite && secs > 0 {
                        self.duration = secs
                    }
                    // Faixa restaurada da última vez: continua de onde parou.
                    if let t = self.resumeAt {
                        self.resumeAt = nil
                        if t > 1, self.duration <= 0 || t < self.duration - 2 { self.seek(to: t) }
                    }
                    self.refreshRouteInfo()
                    self.updateNowPlayingInfo()
                case .failed:
                    await self.handlePlaybackFailure(item.error?.localizedDescription, generation: generation)
                default:
                    break
                }
            }
        }

        bufferEmptyObservation = playerItem.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, generation == self.loadGeneration, item === self.player?.currentItem else { return }
                if item.isPlaybackBufferEmpty, self.isPlaying, !self.playAfterMixApplied, !self.isReloadingStream {
                    self.setLoading(true)
                    self.startStallWatchdogIfNeeded(generation: generation)
                }
            }
        }

        likelyToKeepUpObservation = playerItem.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, generation == self.loadGeneration, item === self.player?.currentItem else { return }
                if item.isPlaybackLikelyToKeepUp {
                    self.cancelStallWatchdog()
                    if self.player?.timeControlStatus == .playing {
                        self.setLoading(false)
                    }
                }
            }
        }

        itemStalledObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: playerItem,
            queue: .main
        ) { [weak self, weak playerItem] _ in
            Task { @MainActor in
                guard let self,
                      let playerItem,
                      generation == self.loadGeneration,
                      playerItem === self.player?.currentItem else { return }
                if self.isPlaying, !self.playAfterMixApplied, !self.isReloadingStream {
                    self.setLoading(true)
                    self.startStallWatchdogIfNeeded(generation: generation)
                }
            }
        }

        itemEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, generation == self.loadGeneration else { return }
                self.cancelStallWatchdog()
                self.cancelUnexpectedPauseReconciliation()
                // Próxima já na fila do player: ela começou sozinha, sem silêncio.
                if self.gaplessNext != nil {
                    await self.promoteGaplessNext()
                    return
                }
                if self.sleepAtEndOfTrack {
                    self.sleepAtEndOfTrack = false
                    self.isPlaying = false
                    // Para, mas deixa a PRÓXIMA faixa pronta: antes voltava esta para 0:00 e,
                    // no dia seguinte, o play repetia a mesma música.
                    if self.currentIndex + 1 < self.queue.count {
                        self.currentIndex += 1
                        await self.loadAndPlayCurrent(autoplay: false)
                    } else {
                        self.seek(to: 0)
                    }
                    self.updateNowPlayingInfo()
                    return
                }
                if self.repeatMode == .one {
                    self.seek(to: 0)
                    self.player?.play()
                } else {
                    await self.nextTrack()
                }
            }
        }

        // Sem isto, uma queda de rede ou um token vencido no meio da faixa deixava o som
        // parado com a tela dizendo "tocando".
        itemFailObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] note in
            let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?.localizedDescription
            Task { @MainActor in
                guard let self, generation == self.loadGeneration else { return }
                await self.handlePlaybackFailure(message, generation: generation)
            }
        }
    }

    private func removeItemObservers() {
        if let endObs = itemEndObserver {
            NotificationCenter.default.removeObserver(endObs)
        }
        itemEndObserver = nil
        if let failObs = itemFailObserver {
            NotificationCenter.default.removeObserver(failObs)
        }
        itemFailObserver = nil
        if let stalledObs = itemStalledObserver {
            NotificationCenter.default.removeObserver(stalledObs)
        }
        itemStalledObserver = nil
        statusObservation?.invalidate()
        statusObservation = nil
        bufferEmptyObservation?.invalidate()
        bufferEmptyObservation = nil
        likelyToKeepUpObservation?.invalidate()
        likelyToKeepUpObservation = nil
    }

    // MARK: - Watchdog de stall, pausa inesperada e renovação proativa de token

    private var stallWatchdogTimeoutForCurrentRun: Duration {
        #if DEBUG
        if let override = stallWatchdogTimeoutForTesting { return override }
        #endif
        return Self.stallWatchdogTimeout
    }

    private var maxStallRecoveryAttemptsForCurrentRun: Int {
        #if DEBUG
        if let override = maxStallRecoveryAttemptsForTesting { return override }
        #endif
        return Self.maxStallRecoveryAttempts
    }

    private var unexpectedPauseGraceForCurrentRun: Duration {
        #if DEBUG
        if let override = unexpectedPauseGraceForTesting { return override }
        #endif
        return Self.unexpectedPauseGrace
    }

    private var proactiveTokenRefreshMarginForCurrentRun: TimeInterval {
        #if DEBUG
        if let override = proactiveTokenRefreshMarginForTesting { return override }
        #endif
        return Self.proactiveTokenRefreshMargin
    }

    private static func isWaitingForBuffer(_ reason: AVPlayer.WaitingReason?) -> Bool {
        reason == nil || reason == .toMinimizeStalls || reason == .evaluatingBufferingRate
    }

    private func handlePlayerTimeControlChange(for observedPlayer: AVQueuePlayer) {
        guard observedPlayer === self.player else { return }
        let generation = loadGeneration

        switch observedPlayer.timeControlStatus {
        case .playing:
            cancelUnexpectedPauseReconciliation()
            cancelStallWatchdog()
            setLoading(false)
        case .waitingToPlayAtSpecifiedRate:
            cancelUnexpectedPauseReconciliation()
            let waitingForBuffer = Self.isWaitingForBuffer(observedPlayer.reasonForWaitingToPlay)
            let isReady = observedPlayer.currentItem?.status == .readyToPlay
            if isPlaying, !playAfterMixApplied, !isReloadingStream, waitingForBuffer {
                if isReady { setLoading(true) }
                startStallWatchdogIfNeeded(generation: generation)
            } else if !isPlaying {
                setLoading(false)
                cancelStallWatchdog()
            }
        case .paused:
            cancelStallWatchdog()
            if isPlaying {
                scheduleUnexpectedPauseReconciliation(for: observedPlayer, generation: generation)
            } else {
                setLoading(false)
                cancelUnexpectedPauseReconciliation()
            }
        @unknown default:
            break
        }
    }

    private func startStallWatchdogIfNeeded(generation: Int) {
        guard generation == loadGeneration,
              isPlaying,
              !playAfterMixApplied,
              !isReloadingStream,
              stallWatchdogTask == nil,
              let player = self.player else { return }
        let timeout = stallWatchdogTimeoutForCurrentRun
        stallWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, !Task.isCancelled else { return }
            await self.handleStallWatchdogTimeout(generation: generation, player: player)
        }
    }

    private func cancelStallWatchdog() {
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil
    }

    private func handleStallWatchdogTimeout(generation: Int, player: AVQueuePlayer) async {
        stallWatchdogTask = nil
        guard generation == loadGeneration,
              self.player === player,
              isPlaying,
              !playAfterMixApplied,
              !isReloadingStream else { return }

        // Se o player voltou a tocar ou o buffer se recuperou nesse meio tempo, não recarrega.
        #if DEBUG
        let bypassPlayingGuard = forceStallWatchdogTimeoutExecutionForTesting
        #else
        let bypassPlayingGuard = false
        #endif
        if !bypassPlayingGuard {
            if player.timeControlStatus == .playing {
                setLoading(false)
                return
            }
            if let item = player.currentItem,
               item.isPlaybackLikelyToKeepUp,
               !item.isPlaybackBufferEmpty,
               player.timeControlStatus != .waitingToPlayAtSpecifiedRate {
                setLoading(false)
                return
            }
        }

        let playbackTime = livePlaybackTime()
        let maxAttempts = maxStallRecoveryAttemptsForCurrentRun
        if streamTokenExpiry != nil, stallRecoveryAttempts < maxAttempts {
            stallRecoveryAttempts += 1
            lastStallRecoveryPosition = playbackTime
            streamRecoveryPosition = playbackTime
            setLoading(true)
            let recovered = await reloadStream(resumeAt: playbackTime, play: isPlaying, generation: generation)
            guard generation == loadGeneration, self.player === player else { return }
            if recovered {
                setLoading(false)
                return
            }
        }

        // Esgotou as tentativas ou o reload falhou: cai no fluxo padrão de falha da faixa.
        streamRecoveryPosition = livePlaybackTime()
        let message = streamTokenExpiry != nil
            ? "A reprodução travou por falta de dados. Verifique sua conexão."
            : "A reprodução travou inesperadamente."
        await handlePlaybackFailure(message, generation: generation)
    }

    private func isAtEndOfTrack(_ item: AVPlayerItem?) -> Bool {
        guard let item else { return false }
        let dur = CMTimeGetSeconds(item.duration)
        let cur = CMTimeGetSeconds(item.currentTime())
        return dur.isFinite && dur > 0 && cur.isFinite && cur >= dur - 0.25
    }

    private func scheduleUnexpectedPauseReconciliation(for observedPlayer: AVQueuePlayer, generation: Int) {
        guard !playAfterMixApplied,
              !isReloadingStream,
              !isAudioSessionInterrupted,
              observedPlayer.currentItem?.status == .readyToPlay,
              !isAtEndOfTrack(observedPlayer.currentItem) else { return }
        cancelUnexpectedPauseReconciliation()
        let grace = unexpectedPauseGraceForCurrentRun
        unexpectedPauseTask = Task { @MainActor [weak self] in
            if grace > .zero {
                try? await Task.sleep(for: grace)
            }
            guard let self, !Task.isCancelled else { return }
            self.reconcileUnexpectedPause(for: observedPlayer, generation: generation)
        }
    }

    private func cancelUnexpectedPauseReconciliation() {
        unexpectedPauseTask?.cancel()
        unexpectedPauseTask = nil
    }

    private func reconcileUnexpectedPause(for observedPlayer: AVQueuePlayer, generation: Int) {
        unexpectedPauseTask = nil
        guard generation == loadGeneration,
              self.player === observedPlayer,
              isPlaying,
              !playAfterMixApplied,
              !isReloadingStream,
              !isAudioSessionInterrupted,
              observedPlayer.timeControlStatus == .paused,
              observedPlayer.currentItem?.status != .failed,
              !isAtEndOfTrack(observedPlayer.currentItem) else { return }
        isPlaying = false
        setLoading(false)
        updateNowPlayingInfo()
        saveSession()
    }

    private func scheduleProactiveTokenRefreshIfNeeded() {
        cancelProactiveTokenRefresh()
        guard isPlaying,
              let expiry = streamTokenExpiry,
              let player = self.player else { return }
        let generation = loadGeneration
        let margin = proactiveTokenRefreshMarginForCurrentRun
        let delay = max(0, expiry.timeIntervalSinceNow - margin)

        tokenRefreshTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard let self, !Task.isCancelled else { return }
            await self.performProactiveTokenRefresh(generation: generation, player: player)
        }
    }

    private func cancelProactiveTokenRefresh() {
        tokenRefreshTask?.cancel()
        tokenRefreshTask = nil
    }

    private func performProactiveTokenRefresh(generation: Int, player: AVQueuePlayer) async {
        tokenRefreshTask = nil
        guard generation == loadGeneration,
              self.player === player,
              isPlaying,
              let expiry = streamTokenExpiry else { return }
        guard !isReloadingStream else { return }

        let margin = proactiveTokenRefreshMarginForCurrentRun
        // Se o token já foi renovado (por exemplo, por um reload recente), apenas reagenda.
        if expiry.timeIntervalSinceNow > margin + 5 {
            scheduleProactiveTokenRefreshIfNeeded()
            return
        }

        let ok = await reloadStream(resumeAt: livePlaybackTime(), play: true, generation: generation)
        guard generation == loadGeneration, self.player === player else { return }
        if ok {
            if let newExpiry = streamTokenExpiry, newExpiry.timeIntervalSinceNow > margin {
                scheduleProactiveTokenRefreshIfNeeded()
            }
        } else if let currentExpiry = streamTokenExpiry, currentExpiry.timeIntervalSinceNow > 15 {
            // Falha transitória enquanto o token atual ainda tem folga: tenta de novo em breve
            // sem interromper o áudio que segue tocando.
            tokenRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled else { return }
                await self.performProactiveTokenRefresh(generation: generation, player: player)
            }
        }
    }

    /// A faixa falhou (ao abrir ou no meio). Streaming: tenta uma vez de novo com token
    /// novo, do ponto onde parou. Senão mostra o erro e segue para a próxima.
    private func handlePlaybackFailure(_ message: String?, generation: Int) async {
        guard generation == loadGeneration else { return }
        let playbackTime = livePlaybackTime()
        if streamTokenExpiry != nil, playbackTime > (streamRecoveryPosition ?? -.infinity) + 30 {
            streamRecoveryPosition = playbackTime
            let wasPlaying = isPlaying
            setLoading(true)
            if await reloadStream(resumeAt: playbackTime, play: wasPlaying, generation: generation) {
                setLoading(false)
                return
            }
            guard generation == loadGeneration else { return }
        }
        await failCurrentTrack(
            message: message ?? "Falha ao reproduzir este arquivo.",
            generation: generation,
            wasPlaying: isPlaying
        )
    }

    /// Para a faixa que falhou e, se a música estava tocando, pula para a próxima
    /// (até `maxAutoSkips` falhas seguidas: sem internet, não percorre a fila inteira).
    private func failCurrentTrack(message: String, generation: Int, wasPlaying: Bool) async {
        guard generation == loadGeneration else { return }
        cleanupPlayerObservers()
        player = nil
        gaplessNext = nil
        streamTokenExpiry = nil
        setLoading(false)
        isPlaying = false
        updateNowPlayingInfo()
        consecutiveLoadFailures += 1
        let hasNext = currentIndex + 1 < queue.count || (repeatMode == .all && queue.count > 1)
        guard wasPlaying, hasNext, consecutiveLoadFailures < Self.maxAutoSkips else {
            errorMessage = message
            return
        }
        let title = currentTrack?.displayTitle ?? "A faixa"
        await nextTrack()
        // O carregamento da próxima limpa o erro: avisa que esta foi pulada (se a próxima
        // também falhar, fica o erro dela).
        if errorMessage == nil {
            errorMessage = "“\(title)” não tocou e foi pulada: \(message)"
        }
    }

    /// Streaming do Drive: troca o item por um novo, com token novo, no mesmo ponto.
    /// Fila, mudo e volume por canal ficam como estão (o tap é refeito no item novo).
    private func reloadStream(resumeAt: Double, play: Bool, generation: Int) async -> Bool {
        guard !isReloadingStream else { return false }
        isReloadingStream = true
        cancelSpatialSwitchTask()
        cancelProactiveTokenRefresh()
        defer { isReloadingStream = false }
        #if DEBUG
        if let override = reloadStreamOverrideForTesting {
            return await override(resumeAt, play, generation)
        }
        #endif
        let minValidity = max(Self.streamTokenMargin, proactiveTokenRefreshMarginForCurrentRun + 60)
        guard let track = currentTrack, let player, let authService, let driveService,
              let token = try? await authService.validAccessToken(minValidity: minValidity),
              generation == loadGeneration, self.player === player else { return false }
        let asset = Self.streamingAsset(url: driveService.mediaURL(for: track.id), token: token, track: track)
        // Abre o arquivo antes de trocar: sem conexão, falha aqui e a faixa atual fica como está.
        guard let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first,
              generation == loadGeneration, self.player === player else { return false }
        streamTokenExpiry = authService.accessTokenExpiry
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 12
        applySpatialSetting(to: item)
        cancelSpatialSwitchTask()
        cancelGaplessNext()
        removeItemObservers()
        currentAudioTrack = audioTrack
        player.replaceCurrentItem(with: item)
        attachItemObservers(to: item, generation: generation)
        // Começa já com o mudo/volume atuais, sem rampa a partir de 100%.
        updateAudioMix(primeOnPrepare: true)
        let target = CMTime(seconds: max(0, resumeAt), preferredTimescale: 600)
        _ = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        guard generation == loadGeneration, self.player === player else { return false }
        if play {
            player.play()
            isPlaying = true
            scheduleProactiveTokenRefreshIfNeeded()
        }
        updateNowPlayingInfo()
        return true
    }

    private func beginStreamTokenResume() -> Int {
        let generation = loadGeneration
        isPlaying = true
        cancelProactiveTokenRefresh()
        setLoading(true)
        refreshRouteInfo()
        updateNowPlayingInfo()
        return generation
    }

    private func finishStreamTokenResume(generation: Int) async {
        let ok = await reloadStream(resumeAt: livePlaybackTime(), play: true, generation: generation)
        guard generation == loadGeneration else { return }
        setLoading(false)
        if !ok {
            // Sem conexão: fica pausada no mesmo ponto; o próximo play tenta de novo.
            isPlaying = false
            errorMessage = "Não foi possível retomar: sem conexão com o Google Drive."
            updateNowPlayingInfo()
        }
    }

    /// Play depois de uma pausa longa no streaming: retoma com token novo (aguardável por Intents).
    private func resumeStreamWithFreshTokenAsync() async {
        let generation = beginStreamTokenResume()
        await finishStreamTokenResume(generation: generation)
    }

    /// Versão síncrona para a interface e a tela bloqueada: atualiza o estado na hora e recarrega em paralelo.
    private func resumeStreamWithFreshToken() {
        let generation = beginStreamTokenResume()
        Task { @MainActor in
            await finishStreamTokenResume(generation: generation)
        }
    }

    private struct StartupInspectionResult {
        let audioTrack: AVAssetTrack
        let formatAlreadyInspected: Bool
    }

    /// Fase 1 (aguardada antes de retornar): abre a faixa `.audio`, instala o `ChannelMixerTap`,
    /// aplica o mixer guardado quando `waitsForSavedMix` está ativo e inicia o `player.play()`.
    /// - Parameter generation: carregamento a que esta leitura pertence. Comparar só o id da
    ///   faixa não bastava: tocar a mesma faixa de novo deixava a leitura antiga instalar o
    ///   tap com a faixa do asset anterior, e mudo, volume por canal e medidor paravam.
    private func prepareAudioTrackAndStartPlayback(asset: AVURLAsset, trackID: String, generation: Int) async -> StartupInspectionResult? {
        func isCurrent() -> Bool {
            !Task.isCancelled && generation == loadGeneration && currentTrack?.id == trackID
        }
        // Segurança: se a leitura falhar ou terminar sem aplicar o mixer, a faixa toca mesmo assim
        // (apenas se esta geração ainda for a atual e não cancelada, para nunca acordar um player antigo).
        defer { if isCurrent() { startDeferredPlaybackIfNeeded() } }
        guard isCurrent() else { return nil }
        var loadedAudioTrack: AVAssetTrack?
        do {
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            // Se o usuário já pulou de faixa, descarta a leitura desta.
            guard isCurrent(), let audioTrack = tracks.first,
                  (player?.currentItem?.asset as? AVURLAsset) === asset else { return nil }
            loadedAudioTrack = audioTrack
            // Sem mixer guardado para reaplicar: instala o tap e toca imediatamente.
            if !waitsForSavedMix {
                currentAudioTrack = audioTrack
                updateAudioMix()
                startDeferredPlaybackIfNeeded()
                return StartupInspectionResult(audioTrack: audioTrack, formatAlreadyInspected: false)
            }
            // Com mixer guardado: lê o formato e reaplica mudo/volumes antes de instalar o tap
            // já preparado nos ganhos atuais, evitando vazamento dos canais mudos no 1º buffer.
            let descriptions = try await audioTrack.load(.formatDescriptions)
            guard isCurrent() else { return nil }
            currentAudioTrack = audioTrack
            if let desc = descriptions.first {
                applyFormatDescription(desc)
                updateAudioMix(primeOnPrepare: true)
                startDeferredPlaybackIfNeeded()
                return StartupInspectionResult(audioTrack: audioTrack, formatAlreadyInspected: true)
            }
            updateAudioMix(primeOnPrepare: true)
            startDeferredPlaybackIfNeeded()
            return StartupInspectionResult(audioTrack: audioTrack, formatAlreadyInspected: false)
        } catch {
            if !Self.isCancellationError(error), isCurrent() {
                if currentAudioTrack == nil, let loadedAudioTrack {
                    currentAudioTrack = loadedAudioTrack
                    updateAudioMix(primeOnPrepare: waitsForSavedMix)
                }
                streamInfo.isInspected = true
            }
            return nil
        }
    }

    /// Aplica codec, canais, layout e mixer guardado a partir do `CMAudioFormatDescription`.
    private func applyFormatDescription(_ desc: CMAudioFormatDescription) {
        // Monta todas as propriedades numa cópia local e publica `streamInfo` uma vez só
        // (antes eram mais de 10 publicações separadas para cada música).
        var info = streamInfo
        if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
            info.sourceCodec = AudioFormatInspector.codecName(for: asbd.mFormatID)
            info.isEAC3 = AudioFormatInspector.isEAC3(asbd.mFormatID)
            info.formatFourCC = AudioFormatInspector.fourCC(asbd.mFormatID)
            info.cookieBytes = AudioFormatInspector.cookieSize(of: desc)
            info.sourceChannels = Int(asbd.mChannelsPerFrame)
            info.sampleRate = asbd.mSampleRate
            info.bitDepth = AudioFormatInspector.resolveBitDepth(asbd: asbd)
        }
        if let joc = AudioFormatInspector.detectJOC(in: desc) {
            info.isAtmosJOC = joc.isJOC
            info.jocComplexity = joc.complexity
            info.jocUnknown = false
            if joc.isJOC { info.jocSource = "dec3 do sistema (CoreMedia)" }
        } else {
            info.jocUnknown = true
        }
        let resolvedLabels = resolveChannelLayout(desc: desc, track: currentTrack, into: &info)
        info.isInspected = true
        if info != streamInfo { streamInfo = info }
        if channelLabels != resolvedLabels { channelLabels = resolvedLabels }
        applySavedMixIfNeeded()
    }

    /// Fase 2 (em segundo plano, sem bloquear o retorno dos App Intents): lê o formato caso
    /// ainda não tenha sido lido na partida, dispara a leitura da caixa `dec3` (Atmos),
    /// extrai capa embutida, lê duração, atualiza o "Tocando agora" e prepara a próxima faixa.
    private func inspectMetadataInBackground(
        asset: AVURLAsset,
        audioTrack: AVAssetTrack,
        trackID: String,
        generation: Int,
        formatAlreadyInspected: Bool
    ) async {
        func isCurrent() -> Bool {
            !Task.isCancelled && generation == loadGeneration && currentTrack?.id == trackID
        }
        defer {
            if generation == loadGeneration { inspectTask = nil }
        }
        guard isCurrent() else { return }
        do {
            if !formatAlreadyInspected {
                let descriptions = try await audioTrack.load(.formatDescriptions)
                guard isCurrent() else { return }
                if let desc = descriptions.first {
                    applyFormatDescription(desc)
                }
            }
            guard isCurrent() else { return }
            // Em paralelo: no streaming a leitura da dec3 vai à rede, e esperar por ela
            // atrasava a capa, a duração e a Tela Bloqueada. Guardamos a tarefa para cancelá-la
            // imediatamente se o usuário trocar de faixa.
            atmosDetectTask?.cancel()
            atmosDetectTask = Task { @MainActor [weak self] in
                await self?.detectAtmosFromFileIfNeeded(asset: asset, trackID: trackID, generation: generation)
            }

            guard isCurrent() else { return }
            if currentArtwork == nil, let common = try? await asset.load(.commonMetadata) {
                guard isCurrent() else { return }
                for item in common where item.commonKey == .commonKeyArtwork {
                    guard isCurrent() else { return }
                    if let data = try? await item.load(.dataValue), let img = UIImage(data: data) {
                        guard isCurrent() else { return }
                        currentArtwork = img
                        break
                    }
                }
            }

            guard isCurrent() else { return }
            let assetDuration = try await asset.load(.duration)
            guard isCurrent() else { return }
            let secs = CMTimeGetSeconds(assetDuration)
            if secs.isFinite && secs > 0 {
                duration = secs
            }
            refreshRouteInfo()
            updateNowPlayingInfo()
            guard isCurrent() else { return }
            await prepareGaplessNext()
        } catch {
            if !Self.isCancellationError(error), isCurrent() {
                streamInfo.isInspected = true
            }
        }
    }

    /// M4A/MP4: se o sistema não mostrou Atmos, lê a caixa dec3 direto do arquivo
    /// (no iPhone, a dec3 não vinha no format description como no Mac).
    /// Ordem dos canais, nesta prioridade:
    /// 1. layout declarado no arquivo (tag, bitmap ou descritores) — é o que o decodificador entrega;
    /// 2. FLAC: tag WAVEFORMATEXTENSIBLE_CHANNEL_MASK (ffmpeg grava em layouts fora do padrão);
    /// 3. ordem padrão para o número de canais (FLAC/WAVE) — marcada como presumida.
    private func resolveChannelLayout(desc: CMAudioFormatDescription, track: DriveItem?, into info: inout AudioStreamInfo) -> [String] {
        let count = info.sourceChannels
        guard count > 0 else {
            info.sourceChannelLayout = "Não declarado no cabeçalho"
            info.layoutLabels = []
            info.layoutSource = ""
            return []
        }
        var labels: [String]?
        var source = ""

        var layoutSize = 0
        if let layoutPtr = CMAudioFormatDescriptionGetChannelLayout(desc, sizeOut: &layoutSize),
           let fromHeader = AudioFormatInspector.channelLabels(for: layoutPtr, byteSize: layoutSize, count: count) {
            labels = fromHeader
            source = "Cabeçalho do arquivo"
            info.sourceChannelLayout = AudioFormatInspector.channelLayoutName(for: layoutPtr, byteSize: layoutSize, labels: fromHeader)
        }

        if labels == nil, let track, let url = offlineManager?.localURL(for: track),
           url.pathExtension.lowercased() == "flac",
           let mask = FLACTagReader.readChannelMask(url: url) {
            let fromMask = AudioFormatInspector.labelsFromWaveMask(mask)
            if fromMask.count == count {
                labels = fromMask
                source = "Máscara de canais do FLAC (0x\(String(mask, radix: 16)))"
            }
        }

        let resolved = labels ?? AudioFormatInspector.defaultChannelLabels(count: count)
        info.layoutIsGuessed = (labels == nil && count > 2)
        if labels == nil {
            source = count > 2 ? "Presumido pelo nº de canais (arquivo não declara)" : "Padrão"
        }
        if labels == nil || source.hasPrefix("Máscara") {
            info.sourceChannelLayout = "\(AudioFormatInspector.friendlyLayoutName(labels: resolved)) (\(resolved.joined(separator: " ")))"
        }
        info.layoutLabels = resolved
        info.layoutSource = source
        return resolved
    }

    private func detectAtmosFromFileIfNeeded(asset: AVURLAsset, trackID: String, generation: Int) async {
        defer {
            if generation == loadGeneration { atmosDetectTask = nil }
        }
        guard !Task.isCancelled, generation == loadGeneration, let track = currentTrack,
              track.id == trackID, track.isMP4Container, !streamInfo.isAtmosJOC else { return }
        let joc: (isJOC: Bool, complexity: Int)
        if let cached = dec3Cache[trackID] {
            joc = cached
        } else {
            let payload: [UInt8]?
            if asset.url.isFileURL {
                let url = asset.url
                let localTask = Task.detached(priority: .utility) { await MP4Dec3Reader.readLocal(url: url) }
                payload = await withTaskCancellationHandler {
                    await localTask.value
                } onCancel: {
                    localTask.cancel()
                }
            } else if let authService, let driveService {
                guard !Task.isCancelled else { return }
                if let token = try? await authService.validAccessToken() {
                    guard !Task.isCancelled, generation == loadGeneration, currentTrack?.id == trackID else { return }
                    payload = await MP4Dec3Reader.readRemote(url: driveService.mediaURL(for: track.id), token: token)
                } else {
                    payload = nil
                }
            } else {
                payload = nil
            }
            guard !Task.isCancelled, generation == loadGeneration, currentTrack?.id == trackID,
                  let payload, let parsed = AudioFormatInspector.parseDec3(payload) else { return }
            dec3Cache[trackID] = parsed
            joc = parsed
        }
        guard !Task.isCancelled, generation == loadGeneration, currentTrack?.id == trackID else { return }
        // Tem dec3: é E-AC-3, mesmo que o sistema tenha reportado outro código.
        var info = streamInfo
        info.isEAC3 = true
        if info.sourceCodec != "E-AC-3" { info.sourceCodec = "E-AC-3" }
        info.jocUnknown = false
        info.isAtmosJOC = joc.isJOC
        info.jocComplexity = joc.complexity
        if joc.isJOC { info.jocSource = "dec3 lida do arquivo" }
        if info != streamInfo { streamInfo = info }
        // Com E-AC-3 confirmado, reavalia a suspensão do Spatial para o mixer.
        updateAudioMix()
    }

    func refreshRouteInfo() {
        let session = AVAudioSession.sharedInstance()
        // Monta numa cópia e publica uma vez, só se algo mudou (antes eram 6 publicações
        // por chamada, e esta função roda a cada play/pause, troca de rota etc.).
        var info = streamInfo
        info.outputChannels = session.outputNumberOfChannels
        info.maxOutputChannels = session.maximumOutputNumberOfChannels
        info.supportsMultichannel = session.supportsMultichannelContent

        let route = session.currentRoute
        if let output = route.outputs.first {
            info.outputPortName = output.portName
            info.outputPortType = output.portType.rawValue
            info.isSpatialAudioEnabled = output.isSpatialAudioEnabled
        } else {
            info.outputPortName = "Alto-falante"
            info.outputPortType = ""
            info.isSpatialAudioEnabled = false
        }
        info.appSpatialOff = !spatialAllowed
        if info != streamInfo { streamInfo = info }
    }

    // MARK: - AudioSessionLifecycleParticipant

    func audioSessionRouteDidChange(reason: AVAudioSession.RouteChangeReason?) {
        // Fone tirado / Bluetooth desconectado: o iOS pausa o som sozinho. Sem isto a
        // tela seguia mostrando "tocando" e era preciso tocar duas vezes no play.
        if reason == .oldDeviceUnavailable, isPlaying, remoteOverride == nil {
            player?.pause()
            isPlaying = false
            setLoading(false)
            saveSession()
            updateNowPlayingInfo()
        }
        refreshRouteInfo()
    }

    func audioSessionInterruptionDidBegin() {
        // Antes o fim da interrupção dava play mesmo com a música pausada antes
        // da ligação: guarda se ela estava tocando.
        isAudioSessionInterrupted = true
        resumeAfterInterruption = isPlaying && remoteOverride == nil
        player?.pause()
        isPlaying = false
        setLoading(false)
        cancelSleepTimer()
        cancelSpatialSwitchTask()
        saveSession()
        updateNowPlayingInfo()
    }

    func audioSessionInterruptionDidEnd(shouldResume: Bool) {
        isAudioSessionInterrupted = false
        let shouldResumePlayback = resumeAfterInterruption
        resumeAfterInterruption = false
        if shouldResumePlayback, remoteOverride == nil, player != nil, shouldResume {
            togglePlayPause()
            return
        }
        updateNowPlayingInfo()
    }

    func audioSessionSecondaryAudioHintDidChange(shouldSilence: Bool) {
        guard shouldSilence, remoteOverride == nil else { return }
        if isPlaying {
            player?.pause()
            isPlaying = false
            setLoading(false)
            cancelSpatialSwitchTask()
            saveSession()
            updateNowPlayingInfo()
        }
    }

    func audioSessionMediaServicesWereReset() {
        // O servidor de mídia do iOS reiniciou: o AVQueuePlayer e o MTAudioProcessingTap
        // ficam inválidos. Desmonta tudo, guarda a posição e recria no próximo play.
        let savedPosition = livePlaybackTime()
        loadTask?.cancel()
        loadTask = nil
        loadGeneration += 1
        cancelSleepTimer()
        cancelSpatialSwitchTask()
        cancelInspectionTasks()

        player?.currentItem?.audioMix = nil
        gaplessNext?.item.audioMix = nil
        cleanupPlayerObservers()
        player?.removeAllItems()
        player = nil
        gaplessNext = nil
        gaplessPreparing = false
        currentAudioTrack = nil
        playAfterMixApplied = false
        waitsForSavedMix = false
        resumeAfterInterruption = false
        isAudioSessionInterrupted = false

        isPlaying = false
        setLoading(false)
        meter.reset()

        if let track = currentTrack, savedPosition > 0 {
            pendingResume = (track.id, savedPosition)
        }
        saveSession()
        refreshRouteInfo()
        updateNowPlayingInfo()
    }

    private func configureRemoteCommands() {
        UIApplication.shared.beginReceivingRemoteControlEvents()
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        // Na main thread executa de forma síncrona ANTES de responder `.success` (o MediaRemote
        // precisa da AVAudioSession ativa e do play() iniciado para não cair no Apple Music).
        // Fora da main thread despacha sem `DispatchQueue.main.sync` para evitar deadlock.
        func runOnMain(_ body: @escaping @MainActor () -> MPRemoteCommandHandlerStatus) -> MPRemoteCommandHandlerStatus {
            if Thread.isMainThread {
                return MainActor.assumeIsolated(body)
            }
            Task { @MainActor in _ = body() }
            return .success
        }

        center.playCommand.addTarget { [weak self] _ in
            runOnMain {
                guard let self else { return .noActionableNowPlayingItem }
                if let other = self.remoteOverride { other.remotePlay(); return .success }
                self.restoreSessionIfNeeded()
                guard self.currentTrack != nil else { return .noActionableNowPlayingItem }
                if !self.isPlaying { self.togglePlayPause() }
                return .success
            }
        }

        center.pauseCommand.addTarget { [weak self] _ in
            runOnMain {
                guard let self else { return .noActionableNowPlayingItem }
                if let other = self.remoteOverride { other.remotePause(); return .success }
                if self.isPlaying { self.togglePlayPause() }
                return .success
            }
        }

        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            runOnMain {
                guard let self else { return .noActionableNowPlayingItem }
                if let other = self.remoteOverride { other.remoteToggle(); return .success }
                self.restoreSessionIfNeeded()
                guard self.currentTrack != nil else { return .noActionableNowPlayingItem }
                self.togglePlayPause()
                return .success
            }
        }

        // Responde o status real: com a fila vazia, `.success` fazia o iOS achar que o Octo
        // ainda tinha o que tocar (o MediaRemote usa o status para decidir quem é o "Tocando agora").
        // A troca de faixa em si é assíncrona (carregar/renovar token), então só ela vai para o Task.
        center.nextTrackCommand.addTarget { [weak self] _ in
            runOnMain {
                guard let self, self.canHandleRemoteTrackChange() else { return .noActionableNowPlayingItem }
                Task { await self.handleExternalNextTrack() }
                return .success
            }
        }

        center.previousTrackCommand.addTarget { [weak self] _ in
            runOnMain {
                guard let self, self.canHandleRemoteTrackChange() else { return .noActionableNowPlayingItem }
                Task { await self.handleExternalPreviousTrack() }
                return .success
            }
        }

        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            return runOnMain {
                guard let self else { return .noActionableNowPlayingItem }
                if let other = self.remoteOverride { other.remoteSeek(to: posEvent.positionTime); return .success }
                self.seek(to: posEvent.positionTime)
                return .success
            }
        }
    }

    /// Há para onde mandar um próxima/anterior da tela bloqueada: outro player do app no comando
    /// ou uma fila (restaurada da última sessão, se o app acordou a frio).
    private func canHandleRemoteTrackChange() -> Bool {
        if remoteOverride != nil { return true }
        restoreSessionIfNeeded()
        return !queue.isEmpty
    }

    func refreshTwinLabel() {
        let label = currentTrack.flatMap { offlineManager?.twinLabel(for: $0) }
        if label != currentTwinLabel { currentTwinLabel = label }
    }

    /// Faixas editadas na biblioteca (nome, álbum, capa): atualiza a fila e o "tocando agora".
    func refreshTrackInfo(_ updated: [DriveItem]) {
        let byID = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        queue = queue.map { byID[$0.id] ?? $0 }
        originalQueue = originalQueue.map { byID[$0.id] ?? $0 }
        if let current = currentTrack, let fresh = byID[current.id] {
            restoredArtworkTask?.cancel()
            restoredArtworkTask = nil
            currentTrack = fresh
            currentTwinLabel = offlineManager?.twinLabel(for: fresh)
            // Aceita nil: "Restaurar" pode deixar a faixa sem capa.
            currentArtwork = offlineManager?.artworkImage(for: fresh.artworkFilename)
            updateNowPlayingInfo()
        }
    }

    private func updateNowPlayingInfo() {
        guard remoteOverride == nil, let track = currentTrack else { return }
        let elapsed = livePlaybackTime()
        NowPlayingCenterHelper.publish(
            title: track.displayTitle,
            artist: track.displayArtist,
            album: track.displayAlbum,
            elapsed: elapsed,
            duration: duration > 0 ? duration : nil,
            isPlaying: isPlaying,
            artwork: currentArtwork
        )
    }

    /// Cópia temporária de um AC-3/E-AC-3 do Drive (Caches/DolbyStream). Mantém só os
    /// últimos arquivos tocados, para não encher o armazenamento.
    /// `nonisolated` para manter todo o I/O de `FileManager` fora da main thread.
    nonisolated static func cachedDolbyFile(
        for track: DriveItem,
        from url: URL,
        token: String,
        session: URLSession = .shared,
        cacheDirectory: URL? = nil
    ) async throws -> URL {
        try Task.checkCancellation()
        let fm = FileManager.default
        let dir = cacheDirectory ?? fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DolbyStream", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeID = track.id.replacingOccurrences(of: "/", with: "_")
        let dest = dir.appendingPathComponent("\(safeID).\(track.fileExtension)")
        if fm.fileExists(atPath: dest.path) {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
            return dest
        }

        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (temp, response) = try await session.download(for: request)
        if Task.isCancelled {
            try? fm.removeItem(at: temp)
            throw CancellationError()
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            try? fm.removeItem(at: temp)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "DolbyStream", code: code, userInfo: [
                NSLocalizedDescriptionKey: "Erro HTTP \(code) ao carregar \(track.name)"
            ])
        }
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: temp, to: dest)

        // Limpa: fica com os 5 mais recentes.
        if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let sorted = files.sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }
            for old in sorted.dropFirst(5) { try? fm.removeItem(at: old) }
        }
        return dest
    }

    private nonisolated static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private func cancelInspectionTasks() {
        inspectTask?.cancel()
        inspectTask = nil
        atmosDetectTask?.cancel()
        atmosDetectTask = nil
    }

    private func attachTimeObserver() {
        guard lifecycle.isForeground, let avPlayer = player else { return }
        let targetSeconds = powerMonitor.profile.audioPlayerTimeObserverInterval
        if timeObserver != nil, activeTimeObserverInterval == targetSeconds { return }
        detachTimeObserver()
        let interval = CMTime(seconds: targetSeconds, preferredTimescale: 600)
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                let secs = CMTimeGetSeconds(time)
                #if DEBUG
                let clockFrozen = self.clockFrozenForTesting
                #else
                let clockFrozen = false
                #endif
                if secs.isFinite, !clockFrozen {
                    self.currentTime = secs
                    if self.isPlaying,
                       self.stallRecoveryAttempts > 0,
                       let lastPos = self.lastStallRecoveryPosition,
                       secs >= lastPos + 15 {
                        self.stallRecoveryAttempts = 0
                        self.lastStallRecoveryPosition = nil
                    }
                }
                if self.duration <= 0, let itemDuration = self.player?.currentItem?.duration {
                    let d = CMTimeGetSeconds(itemDuration)
                    if d.isFinite && d > 0 {
                        self.duration = d
                    }
                }
            }
        }
        activeTimeObserverInterval = targetSeconds
    }

    private func detachTimeObserver() {
        if let observer = timeObserver, let player {
            player.removeTimeObserver(observer)
        }
        timeObserver = nil
        activeTimeObserverInterval = nil
    }

    /// Retorna a posição de reprodução atualizada. Em segundo plano o observador periódico
    /// fica suspenso, então sincroniza sob demanda com o `AVQueuePlayer` antes de ler.
    func livePlaybackTime() -> Double {
        if !lifecycle.isForeground, resumeAt == nil {
            syncClockFromPlayer()
        }
        return currentTime
    }

    private func syncClockFromPlayer() {
        guard let avPlayer = player else { return }
        let secs = CMTimeGetSeconds(avPlayer.currentTime())
        if secs.isFinite && secs >= 0 {
            currentTime = secs
        }
        if duration <= 0, let itemDuration = avPlayer.currentItem?.duration {
            let d = CMTimeGetSeconds(itemDuration)
            if d.isFinite && d > 0 {
                duration = d
            }
        }
    }

    // MARK: - PlaybackLifecycleClient

    func handleAppDidEnterBackground() {
        detachTimeObserver()
        syncMeterTimer()
    }

    func handleAppWillEnterForeground() {
        syncClockFromPlayer()
        attachTimeObserver()
        syncMeterTimer()
    }

    // MARK: - PowerAndMemoryClient

    func powerProfileDidChange(_ profile: PowerProfile) {
        syncMeterTimer()
        if player != nil, lifecycle.isForeground {
            attachTimeObserver()
        }
    }

    private func cleanupPlayerObservers() {
        // Não cancela `loadTask` aqui porque `performLoadAndPlay` chama este método no meio do carregamento.
        cancelInspectionTasks()
        cancelSpatialSwitchTask()
        cancelStallWatchdog()
        cancelUnexpectedPauseReconciliation()
        cancelProactiveTokenRefresh()
        removeGaplessObservers()
        detachTimeObserver()
        removeItemObservers()
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        waitingReasonObservation?.invalidate()
        waitingReasonObservation = nil
        player?.pause()
    }

    #if DEBUG
    var reloadStreamOverrideForTesting: (@MainActor (Double, Bool, Int) async -> Bool)?
    var stallWatchdogTimeoutForTesting: Duration?
    var maxStallRecoveryAttemptsForTesting: Int?
    var unexpectedPauseGraceForTesting: Duration?
    var proactiveTokenRefreshMarginForTesting: TimeInterval?
    var forceStallWatchdogTimeoutExecutionForTesting = false

    var hasActivePlayerForTesting: Bool { player != nil }
    var activePlayerObjectIDForTesting: ObjectIdentifier? { player.map(ObjectIdentifier.init) }
    var hasActiveTimeObserverForTesting: Bool { timeObserver != nil }
    var activeTimeObserverIntervalForTesting: TimeInterval? { activeTimeObserverInterval }
    var isMeterTimerActiveForTesting: Bool { meterTimer != nil }
    var activeMeterIntervalForTesting: TimeInterval? { activeMeterInterval }
    var isTapMeteringEnabledForTesting: Bool { muteState.meteringEnabled }
    var activePlayerRateForTesting: Float { player?.rate ?? 0 }
    var activePlayerVolumeForTesting: Float? { player?.volume }
    var isPlayerTimeControlPlayingForTesting: Bool { player?.timeControlStatus == .playing }
    var hasInstalledAudioMixForTesting: Bool { player?.currentItem?.audioMix != nil }
    var isWaitingForDeferredPlayForTesting: Bool { playAfterMixApplied }
    var currentLoadGenerationForTesting: Int { loadGeneration }
    var hasSleepTaskForTesting: Bool { sleepTask != nil }
    var hasSpatialSwitchTaskForTesting: Bool { spatialSwitchTask != nil }
    var hasActiveLoadTaskForTesting: Bool { loadTask != nil }
    var pendingResumeTimeForTesting: Double? { pendingResume?.time }
    var hasGaplessNextForTesting: Bool { gaplessNext != nil }
    var hasGaplessObserversForTesting: Bool { gaplessStatusObservation != nil || gaplessFailObserver != nil }
    var hasActiveStallWatchdogForTesting: Bool { stallWatchdogTask != nil }
    var hasScheduledTokenRefreshForTesting: Bool { tokenRefreshTask != nil }
    var activePlayerItemForTesting: AVPlayerItem? { player?.currentItem }
    var isGaplessAllowedForTesting: Bool { gaplessAllowed }
    var isSavedMixEmptyForTesting: Bool { savedMix.isEmpty }
    var originalQueueForTesting: [DriveItem] { originalQueue }

    func waitForRestoredSessionTasksForTesting() async {
        await sessionValidationTask?.value
        await restoredArtworkTask?.value
    }
    var streamRecoveryPositionForTesting: Double? { streamRecoveryPosition }
    var lastStallRecoveryPositionForTesting: Double? { lastStallRecoveryPosition }

    func setChannelLabelsForTesting(_ labels: [String]) {
        channelLabels = labels
    }

    func setSpatialSuspendedForTesting(_ suspended: Bool, spatialAllowed allowed: Bool) {
        spatialSuspendedForMixer = suspended
        spatialAllowed = allowed
    }

    func attachPlayerForTesting(
        _ testPlayer: AVQueuePlayer,
        track: DriveItem,
        duration: Double = 0,
        queue: [DriveItem]? = nil,
        currentIndex: Int = 0
    ) {
        cleanupPlayerObservers()
        self.player = testPlayer
        let items = queue ?? [track]
        self.queue = items
        self.originalQueue = items
        self.currentIndex = currentIndex
        self.currentTrack = track
        self.duration = duration
        self.resumeAt = nil
        attachTimeObserver()
    }

    func setIsPlayingForTesting(_ playing: Bool) {
        isPlaying = playing
    }

    func setStreamRecoveryPositionForTesting(_ position: Double?) {
        streamRecoveryPosition = position
    }

    func triggerPlaybackFailureForTesting(_ message: String? = "Falha simulada") async {
        await handlePlaybackFailure(message, generation: loadGeneration)
    }

    func setStreamTokenExpiryForTesting(_ expiry: Date?) {
        streamTokenExpiry = expiry
        scheduleProactiveTokenRefreshIfNeeded()
    }

    /// Posição simulada pelo teste: o observador periódico (0,5 s) sobrescrevia o valor com a
    /// posição real do AVPlayer no meio do teste, e as asserções falhavam ao acaso no CI.
    /// Fica congelada até a próxima troca de faixa.
    var clockFrozenForTesting = false

    func setCurrentTimeForTesting(_ seconds: Double) {
        currentTime = seconds
        clockFrozenForTesting = true
    }

    func setLoadingForTesting(_ loading: Bool) {
        isLoading = loading
    }

    func setPlayingForTesting(_ playing: Bool) {
        isPlaying = playing
    }

    func setLoadTaskForTesting(_ task: Task<Void, Never>?) {
        loadTask = task
    }

    func installSpatialSwitchTaskForTesting(_ task: Task<Void, Never>) {
        spatialSwitchTask?.cancel()
        spatialSwitchTask = task
    }

    func invokeStartupPhaseForTesting(asset: AVURLAsset, trackID: String, generation: Int) async -> Bool {
        await prepareAudioTrackAndStartPlayback(asset: asset, trackID: trackID, generation: generation) != nil
    }

    func pauseUnderlyingPlayerForTesting() {
        player?.pause()
    }

    func triggerStallWatchdogForTesting() {
        startStallWatchdogIfNeeded(generation: loadGeneration)
    }

    func cancelStallWatchdogForTesting() {
        cancelStallWatchdog()
    }

    func installGaplessNextForTesting(trackID: String, item: AVPlayerItem, asset: AVURLAsset) {
        guard let player, let current = player.currentItem else { return }
        if player.canInsert(item, after: current) {
            player.insert(item, after: current)
            player.actionAtItemEnd = .advance
        }
        gaplessNext = GaplessNext(trackID: trackID, item: item, asset: asset)
        attachGaplessObservers(to: item, trackID: trackID, generation: loadGeneration)
    }

    func promoteGaplessNextForTesting() async {
        await promoteGaplessNext()
    }

    func replaceCurrentItemAndAttachObserversForTesting(with item: AVPlayerItem) {
        guard let player else { return }
        removeItemObservers()
        player.replaceCurrentItem(with: item)
        attachItemObservers(to: item, generation: loadGeneration)
    }
    #endif
}
