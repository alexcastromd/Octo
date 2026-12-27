import AppIntents
import CryptoKit
import Foundation
import Observation
import os
import UIKit

@MainActor
@Observable
final class OfflineManager {
    private(set) var downloadedTracks: [DriveItem] = [] {
        didSet { rebuildDerivedData() }
    }
    /// Álbuns, artistas e espaço usado ficam em cache e só são recalculados quando a
    /// biblioteca muda. Antes eram propriedades calculadas: cada redesenho de tela
    /// (inclusive a cada atualização de progresso de download) reagrupava a biblioteca
    /// inteira e lia o tamanho de cada arquivo no disco, na thread principal.
    private(set) var albums: [AlbumGroup] = []
    /// Últimos álbuns (id → título) enviados para os atalhos da Siri; evita chamar
    /// `updateAppShortcutParameters()` quando nada na lista de álbuns mudou.
    /// `nil` indica que os parâmetros ainda não foram enviados nesta sessão.
    private var lastShortcutAlbumSignature: [String: String]?
    @ObservationIgnored private var shortcutSyncTask: Task<Void, Never>?
    /// Faixas da biblioteca principal: sem as metades dos pares 7.1.4 do Cavernize, que só
    /// tocam juntas na aba 7.1.4 (aqui apareceriam em dobro, uma delas só com as alturas).
    private(set) var libraryTracks: [DriveItem] = []
    private(set) var artists: [ArtistGroup] = []
    /// Muda sempre que as listas derivadas (álbuns, artistas, versões…) são refeitas.
    /// As telas guardam suas listas filtradas/ordenadas e só refazem quando ele muda.
    private(set) var libraryRevision = 0
    /// Pares 7.1.4 do Cavernize, seus álbuns e as metades sem par. Em cache como os álbuns:
    /// a aba 7.1.4 recalculava os pares a cada redesenho (a cada play/pause/mute).
    private(set) var surroundPairs: [Surround714Pair] = []
    private(set) var surroundAlbums: [Surround714Album] = []
    private(set) var surroundOrphans: [DriveItem] = []
    private(set) var surroundPairByBaseID: [String: Surround714Pair] = [:]

    /// Retorna o par 7.1.4 associado a uma faixa da Biblioteca, se houver.
    func surroundPair(for track: DriveItem) -> Surround714Pair? {
        surroundPairByBaseID[track.id]
    }
    /// Músicas em stems ("[stems]" no nome) e seus álbuns: só no Estúdio, fora da Biblioteca.
    private(set) var stemsTracks: [StemsTrack] = []
    private(set) var stemsAlbums: [StemsAlbum] = []
    private(set) var totalStorageBytes: Int64 = 0
    /// id da faixa → o que a diferencia de outra com as mesmas tags (só para faixas "gêmeas").
    private(set) var twinLabels: [String: String] = [:]
    /// Faixas sem artista ou sem álbum (decide se o filtro "Sem informações" aparece).
    private(set) var untaggedCount = 0
    /// Músicas com duas ou mais versões, na Biblioteca e no Estúdio ("Minhas versões").
    private(set) var versionGroups: [SongVersionGroup] = []
    /// id da faixa → posição em `versionGroups` (os menus de cada linha perguntam por ela).
    private var versionGroupIndex: [String: Int] = [:]

    /// Faixas ocultas: continuam no iPhone, mas saem da Biblioteca, da busca e das
    /// versões. Voltam por Ajustes › Músicas ocultas (ou pela Biblioteca).
    private static let hiddenTracksKey = "library.hiddenTracks"
    private(set) var hiddenTrackIDs: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: OfflineManager.hiddenTracksKey) ?? [])

    /// Faixas ocultas que ainda existem na biblioteca, por título.
    var hiddenTracks: [DriveItem] {
        downloadedTracks.filter { hiddenTrackIDs.contains($0.id) }
    }

    func hide(_ tracks: [DriveItem]) {
        setHidden(hiddenTrackIDs.union(tracks.map(\.id)))
    }

    func unhide(_ tracks: [DriveItem]) {
        setHidden(hiddenTrackIDs.subtracting(tracks.map(\.id)))
    }

    private func setHidden(_ ids: Set<String>) {
        // Ids de faixas que não existem mais não precisam ficar guardados.
        let known = Set(downloadedTracks.map(\.id))
        let clean = ids.intersection(known)
        guard clean != hiddenTrackIDs else { return }
        hiddenTrackIDs = clean
        UserDefaults.standard.set(Array(clean), forKey: Self.hiddenTracksKey)
        rebuildDerivedData()
    }

    /// Mostrar as faixas Atmos como um álbum à parte do 7.1/5.1/estéreo do mesmo disco.
    private static let separateAtmosKey = "library.separateAtmos"
    var separateAtmos = UserDefaults.standard.bool(forKey: OfflineManager.separateAtmosKey) {
        didSet {
            guard separateAtmos != oldValue else { return }
            UserDefaults.standard.set(separateAtmos, forKey: Self.separateAtmosKey)
            rebuildDerivedData()
        }
    }
    /// Escolha feita no menu de um álbum (chave do álbum → separar). Vale mais que a geral.
    private static let separateAtmosByAlbumKey = "library.separateAtmosByAlbum"
    private var separateAtmosByAlbum: [String: Bool] =
        UserDefaults.standard.dictionary(forKey: OfflineManager.separateAtmosByAlbumKey) as? [String: Bool] ?? [:]

    func setSeparateAtmos(_ separate: Bool, for album: AlbumGroup) {
        separateAtmosByAlbum[album.baseID] = separate
        UserDefaults.standard.set(separateAtmosByAlbum, forKey: Self.separateAtmosByAlbumKey)
        rebuildDerivedData()
    }

    /// Agrupamento manual de "Minhas versões": id da faixa → id do grupo (ou `SongVersions.soloKey`).
    private static let manualVersionsKey = "versions.manualGroups"
    private var manualVersionGroups: [String: String] =
        UserDefaults.standard.dictionary(forKey: OfflineManager.manualVersionsKey) as? [String: String] ?? [:]
    /// Nomes dados à mão aos grupos de "Minhas versões" (id do grupo → nome).
    private static let manualVersionNamesKey = "versions.manualNames"
    private var manualVersionNames: [String: String] =
        UserDefaults.standard.dictionary(forKey: OfflineManager.manualVersionNamesKey) as? [String: String] ?? [:]

    /// Junta à mão as faixas escolhidas como versões da mesma música (elas continuam nos
    /// álbuns delas). Devolve o id do grupo.
    @discardableResult
    func createVersionGroup(named name: String, tracks: [DriveItem]) -> String {
        let id = SongVersions.newManualKey()
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updateManualVersions(names: { if !clean.isEmpty { $0[id] = clean } }) { map in
            for t in tracks { map[t.id] = id }
        }
        return id
    }

    /// Dá outro nome a um grupo de versões.
    func renameVersionGroup(_ groupID: String, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updateManualVersions(names: { $0[groupID] = clean.isEmpty ? nil : clean }) { _ in }
    }

    /// Grupo em que a faixa está agora (automático ou manual).
    func versionGroup(containing track: DriveItem) -> SongVersionGroup? {
        versionGroupIndex[track.id].flatMap { versionGroups.indices.contains($0) ? versionGroups[$0] : nil }
    }

    /// A faixa foi agrupada ou separada à mão.
    func hasManualVersionGroup(_ track: DriveItem) -> Bool {
        manualVersionGroups[track.id] != nil
    }

    /// Junta as faixas ao grupo escolhido.
    func moveVersions(_ tracks: [DriveItem], toGroup groupID: String) {
        updateManualVersions { map in for t in tracks { map[t.id] = groupID } }
    }

    /// "Não é esta música": a faixa sai de Minhas versões até ser juntada a outra.
    func separateVersion(_ track: DriveItem) {
        updateManualVersions { $0[track.id] = SongVersions.soloKey(for: track.id) }
    }

    /// Esquece a escolha manual: a faixa volta para o grupo do nome.
    func resetVersionGroup(_ track: DriveItem) {
        updateManualVersions { $0[track.id] = nil }
    }

    private func rebuildVersionGroups() {
        versionGroups = SongVersions.build(
            from: libraryTracks + stemsTracks.map(\.item),
            overrides: manualVersionGroups, names: manualVersionNames
        )
        var index: [String: Int] = [:]
        for (i, group) in versionGroups.enumerated() {
            for track in group.tracks { index[track.id] = i }
        }
        versionGroupIndex = index
    }

    private func updateManualVersions(
        names changeNames: (inout [String: String]) -> Void = { _ in },
        _ change: (inout [String: String]) -> Void
    ) {
        change(&manualVersionGroups)
        changeNames(&manualVersionNames)
        // Faixas apagadas da biblioteca não precisam ficar guardadas.
        let known = Set(downloadedTracks.map(\.id))
        manualVersionGroups = manualVersionGroups.filter { known.contains($0.key) }
        UserDefaults.standard.set(manualVersionGroups, forKey: Self.manualVersionsKey)
        rebuildVersionGroups()
        untaggedCount = libraryTracks.filter(needsInfo).count
        // Nome de grupo que ficou sem faixas é esquecido (os do app antigo continuam valendo).
        let live = Set(versionGroups.map(\.id)).union(manualVersionGroups.values)
        manualVersionNames = manualVersionNames.filter { live.contains($0.key) || SongVersions.isLegacyKey($0.key) }
        UserDefaults.standard.set(manualVersionNames, forKey: Self.manualVersionNamesKey)
        libraryRevision &+= 1
    }

    /// Faixa que precisa de informação (filtro "Sem informações"): sem artista, ou sem álbum
    /// sem que a pessoa tenha escolhido isso. Tirada do álbum à mão ou juntada à mão em
    /// "Minhas versões" já foi organizada: antes ficava pedindo para arrumar para sempre.
    func needsInfo(_ t: DriveItem) -> Bool {
        let blank = { (s: String?) in (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if blank(t.metaArtist) { return true }
        guard blank(t.metaAlbum) else { return false }
        if t.userEdits?.album == TrackEdits.noAlbum { return false }
        if let group = manualVersionGroups[t.id], !group.hasPrefix("solo:") { return false }
        return true
    }

    func twinLabel(for track: DriveItem) -> String? {
        twinLabels[track.id]
    }
    @ObservationIgnored private var duplicateCache: [DuplicateGroup]?
    /// Músicas repetidas (calculado só quando alguém pede, e guardado até a biblioteca mudar).
    var duplicateGroups: [DuplicateGroup] {
        _ = libraryRevision
        if let duplicateCache { return duplicateCache }
        let regularTracks = libraryTracks.filter { surroundPairByBaseID[$0.id] == nil }
        let groups = DuplicateFinder.find(tracks: regularTracks + stemsTracks.map(\.item), pairs: surroundPairs)
        duplicateCache = groups
        return groups
    }
    /// id da faixa → artista do álbum usado no agrupamento.
    @ObservationIgnored private var albumArtistByTrackID: [String: String] = [:]
    @ObservationIgnored private var albumIDByTrackID: [String: String] = [:]

    /// Álbum da Biblioteca em que a faixa aparece (já considerando o Atmos separado).
    func albumID(for track: DriveItem) -> String {
        albumIDByTrackID[track.id]
            ?? LibraryGrouping.albumKey(album: track.displayAlbum, artist: albumArtist(for: track))
    }
    /// Player principal, avisado quando arquivos são apagados (para tirá-los da fila).
    @ObservationIgnored weak var player: AudioPlayerManager?

    /// Artista do álbum da faixa (para agrupar fora daqui, ex.: aba Espaciais).
    func albumArtist(for track: DriveItem) -> String {
        albumArtistByTrackID[track.id] ?? LibraryGrouping.primaryArtist(track.displayArtist)
    }

    /// Sobe quando o extrator passa a ler campos novos: a biblioteca é relida uma vez.
    /// v2: artista do álbum, disco e tags de FLAC. v3: Atmos lido da dec3 do arquivo.
    /// v4: relê faixas que o envio Wi-Fi indexou pela metade (sem tags nem capa).
    /// v5: número da faixa/disco do M4A (trkn/disk só vêm como bytes).
    /// v6: capas individuais para faixas sem álbum (antes colidiam por artista).
    /// v7: capas regravadas em 1400 px (antes 600).
    static let currentMetadataVersion = 7
    /// id do Drive → caminho relativo do arquivo baixado. A lista do Drive traz itens "crus"
    /// (sem localRelativePath), então a checagem de "já baixei" precisa consultar o índice.
    @ObservationIgnored private var relativePathByDriveID: [String: String] = [:]
    /// Comparação com o Drive, montada só quando uma tela do Drive pergunta.
    @ObservationIgnored private var driveIndexCache: DriveLibraryIndex?
    @ObservationIgnored private let driveNameKeys = DriveNameKeys()
    /// Progresso dos downloads publicado separado para não redesenhar todas as telas da
    /// biblioteca a cada 1% baixado (só as subviews de progresso no Drive observam isto).
    let downloadProgressStore = DownloadProgressStore()
    var isScanningLocal: Bool = false
    var errorMessage: String?
    /// Aviso da última importação (Compartilhar → Octo, AirDrop, "+"): mostrado no topo da tela.
    var importNotice: ImportNotice?

    private let fileManager: FileManager
    private let shortcutUpdater: @MainActor () -> Void
    @ObservationIgnored private var activeTasks: [String: URLSessionDownloadTask] = [:]
    /// Ficha de cada download em andamento. Cancelar e baixar de novo rápido fazia a
    /// limpeza do download antigo apagar o progresso do novo, e um aviso de progresso
    /// atrasado recriava a barra depois do cancelamento (faixa presa "baixando").
    @ObservationIgnored private var downloadTokens: [String: UUID] = [:]
    private let indexWriter = LibraryIndexWriter()
    /// Caminhos já escolhidos por downloads em andamento (dois "Intro.flac" baixados ao
    /// mesmo tempo para a mesma pasta caíam no mesmo arquivo).
    @ObservationIgnored private var reservedPaths: Set<String> = []
    private let delegateProxy = DownloadDelegateProxy()
    /// Muda ao cancelar tudo: "baixar as que faltam" para de abrir novos downloads.
    @ObservationIgnored private var batchGeneration = 0
    /// Downloads que já chegaram e ainda estão sendo lidos e gravados na biblioteca.
    @ObservationIgnored private var finishingDownloads = 0
    /// Transferências de uma abertura anterior do app que já terminaram.
    @ObservationIgnored private var finishedOrphanTasks: Set<Int> = []
    @ObservationIgnored private var rewrittenArtwork: Set<String> = []
    /// Cache limitado de capas com decodificação assíncrona fora da main thread
    /// e limpeza automática em avisos de memória.
    @ObservationIgnored private(set) lazy var artworkStore = ArtworkStore(directory: artworkDirURL)
    /// Varreduras em fila: duas varreduras ao mesmo tempo (ex.: vários envios Wi-Fi
    /// terminando juntos) liam a mesma lista antiga e a última apagava o que a outra achou.
    @ObservationIgnored private var scanChain: Task<Void, Never>?
    @ObservationIgnored private var pendingScan: Task<Void, Never>?

    /// Transferências simultâneas ao baixar uma pasta inteira. São também as que seguem com o
    /// app suspenso: o iOS só o acorda para abrir as próximas quando estas terminam.
    static let maxConcurrentFolderDownloads = 6

    /// Sessão de segundo plano: o sistema continua baixando com o app suspenso.
    nonisolated static let downloadSessionID = "octo.drive-downloads"

    private let sessionConfiguration: URLSessionConfiguration?
    private let customDocumentsDir: URL?
    private let customAppSupportDir: URL?
    private let accessTokenProvider: (@MainActor () async throws -> String)?

    @ObservationIgnored private lazy var downloadSession: URLSession = {
        let config = sessionConfiguration ?? {
            let c = URLSessionConfiguration.background(withIdentifier: Self.downloadSessionID)
            // Foi a pessoa que pediu: não esperar carregador nem rede ociosa.
            c.isDiscretionary = false
            c.sessionSendsLaunchEvents = true
            return c
        }()
        return URLSession(configuration: config, delegate: delegateProxy, delegateQueue: nil)
    }()

    /// Pastas do iCloud Drive / Arquivos vinculadas pelo usuário.
    @ObservationIgnored private(set) lazy var linkedFolders = LinkedFoldersManager(
        storeURL: appSupportDir.appendingPathComponent("linked-folders.json"),
        documentsDir: documentsDir
    )

    /// Documents/ is exposed to Finder (USB File Sharing) and iOS Files app ("No Meu iPhone > Drive 7.1").
    var documentsDir: URL {
        customDocumentsDir ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var driveDownloadsDir: URL {
        let dir = documentsDir.appendingPathComponent("Drive", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            Self.excludeFromBackup(dir)
        }
        return dir
    }

    /// Fora do backup do iCloud: o que veio do Drive dá para baixar de novo, e faixas
    /// multicanal ocupam GBs (a Apple pede para não copiar conteúdo que pode ser baixado).
    /// Vale para a pasta e tudo dentro dela; continua visível no app Arquivos.
    /// As importadas (Documents/Importadas) seguem no backup: podem não existir em outro lugar.
    private static func excludeFromBackup(_ dir: URL) {
        var url = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Só o caminho, sem tocar no disco (para quem apenas lê, como o cache de capas).
    private var appSupportDirURL: URL {
        if let customAppSupportDir { return customAppSupportDir }
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Drive71Library", isDirectory: true)
    }

    private var appSupportDir: URL {
        let dir = appSupportDirURL
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// Caminho da pasta de capas sem `fileExists`/criação: o `ArtworkStore` só lê dela e
    /// quem grava usa `artworkDir`, que cria a pasta. Assim a primeira consulta ao cache
    /// (ex.: `restoreSession()` na abertura) não faz I/O síncrono na thread principal.
    private var artworkDirURL: URL {
        appSupportDirURL.appendingPathComponent("Artwork", isDirectory: true)
    }

    private var artworkDir: URL {
        let dir = artworkDirURL
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var metadataURL: URL {
        appSupportDir.appendingPathComponent("library_index.json")
    }

    /// As playlists ficam ao lado do índice da biblioteca (ver `PlaylistStore`).
    var playlistsURL: URL {
        appSupportDir.appendingPathComponent("playlists.json")
    }

    init(
        sessionConfiguration: URLSessionConfiguration? = nil,
        documentsDir: URL? = nil,
        appSupportDir: URL? = nil,
        scanOnInit: Bool = true,
        accessTokenProvider: (@MainActor () async throws -> String)? = nil,
        fileManager: FileManager = .default,
        shortcutUpdater: @escaping @MainActor () -> Void = { OctoShortcuts.updateAppShortcutParameters() }
    ) {
        self.sessionConfiguration = sessionConfiguration
        self.customDocumentsDir = documentsDir
        self.customAppSupportDir = appSupportDir
        self.accessTokenProvider = accessTokenProvider
        self.fileManager = fileManager
        self.shortcutUpdater = shortcutUpdater
        // Instalações antigas já têm a pasta: marca aqui também.
        Self.excludeFromBackup(driveDownloadsDir)
        loadIndex()
        if scanOnInit {
            Task {
                await scanDocumentsFolder()
            }
        }
    }

    // MARK: - Grouped Views (Albums & Artists)

    private func rebuildDerivedData() {
        relativePathByDriveID = Dictionary(
            downloadedTracks.compactMap { t in t.localRelativePath.map { (t.id, $0) } },
            uniquingKeysWith: { a, _ in a }
        )
        // A mesma música que entrou por outro caminho também conta (e toca) como baixada.
        for track in downloadedTracks {
            guard let path = track.localRelativePath else { continue }
            for id in track.linkedDriveIDs ?? [] where relativePathByDriveID[id] == nil {
                relativePathByDriveID[id] = path
            }
        }
        driveIndexCache = nil
        let albumCovers = Self.albumCovers(downloadedTracks)
        stemsTracks = StemsLibrary.tracks(from: downloadedTracks.map { Self.withAlbumCover($0, albumCovers) })
        stemsAlbums = StemsLibrary.albums(from: stemsTracks)
        let surround = Surround714Library.pairs(from: downloadedTracks)
        surroundPairs = surround.pairs
        surroundOrphans = surround.orphans
        surroundAlbums = Surround714Library.albums(from: surround.pairs)
        surroundPairByBaseID = Dictionary(uniqueKeysWithValues: surround.pairs.map { ($0.base.id, $0) })
        // Pares 7.1.4 entram naturalmente na Biblioteca usando o arquivo base como faixa de 12 canais;
        // só Stems ficam no Estúdio.
        let regularTracks = downloadedTracks.filter {
            !Surround714Library.isPairFile($0) && !StemsLibrary.isStemsFile($0) && !hiddenTrackIDs.contains($0.id)
        }
        let surroundLibraryTracks: [DriveItem] = surround.pairs.compactMap { pair in
            guard !hiddenTrackIDs.contains(pair.base.id) else { return nil }
            var item = pair.base
            item.channelCount = 12
            if item.metaTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                item.metaTitle = pair.key
            }
            return item
        }
        libraryTracks = (regularTracks + surroundLibraryTracks).map { Self.withAlbumCover($0, albumCovers) }
        duplicateCache = nil
        albumArtistByTrackID = LibraryGrouping.albumArtists(for: libraryTracks)
        albums = LibraryGrouping.buildAlbums(from: libraryTracks, albumArtists: albumArtistByTrackID) {
            separateAtmosByAlbum[$0] ?? separateAtmos
        }
        albumIDByTrackID = Dictionary(
            albums.flatMap { album in album.tracks.map { ($0.id, album.id) } },
            uniquingKeysWith: { a, _ in a }
        )
        artists = LibraryGrouping.buildArtists(from: libraryTracks, albums: albums, albumArtists: albumArtistByTrackID)
        twinLabels = TwinLabels.build(for: libraryTracks)
        untaggedCount = libraryTracks.filter(needsInfo).count
        rebuildVersionGroups()
        libraryRevision &+= 1
        // Uma gêmea pode ter chegado (ou saído) com a faixa atual tocando.
        player?.refreshTwinLabel()
        // Usa apenas o tamanho já conhecido em memória (sem I/O síncrono no disco);
        // faixas sem tamanho preenchido são atualizadas na varredura em segundo plano.
        totalStorageBytes = downloadedTracks.reduce(0) { sum, item in
            sum + max(item.size ?? 0, 0)
        }
        // Agenda a atualização dos parâmetros da Siri fora do caminho crítico de abertura.
        syncAppShortcutsIfNeeded()
    }

    /// Uma capa por álbum (álbum + artista), das faixas que têm.
    private static func albumCovers(_ tracks: [DriveItem]) -> [String: String] {
        var covers: [String: String] = [:]
        for track in tracks {
            guard let art = track.artworkFilename, let key = albumCoverKey(track), covers[key] == nil else { continue }
            covers[key] = art
        }
        return covers
    }

    private static func albumCoverKey(_ track: DriveItem) -> String? {
        guard let album = track.metaAlbum?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty else { return nil }
        let artist = track.metaAlbumArtist ?? LibraryGrouping.primaryArtist(track.displayArtist)
        return LibraryGrouping.albumKey(album: album, artist: artist)
    }

    /// Arquivo sem capa mostra a de outra música do mesmo álbum (comum nos stems, que nem sempre trazem a
    /// capa da original). Só na lista: o que está gravado da faixa não muda.
    private static func withAlbumCover(_ track: DriveItem, _ covers: [String: String]) -> DriveItem {
        guard track.artworkFilename == nil, let key = albumCoverKey(track), let art = covers[key] else { return track }
        var copy = track
        copy.artworkFilename = art
        return copy
    }

    /// Atualiza os parâmetros da Siri de forma assíncrona apenas quando a lista de álbuns
    /// mudou ou ainda não foi enviada nesta sessão. Chamadas repetidas antes da execução
    /// (ex.: `OfflineManager.init` + `OctoApp.onAppear`) são coalescidas em uma única chamada.
    func syncAppShortcutsIfNeeded() {
        let signature = currentShortcutAlbumSignature()
        guard signature != lastShortcutAlbumSignature else { return }
        guard shortcutSyncTask == nil else { return }
        shortcutSyncTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.shortcutSyncTask = nil
            let latest = self.currentShortcutAlbumSignature()
            guard latest != self.lastShortcutAlbumSignature else { return }
            self.lastShortcutAlbumSignature = latest
            self.shortcutUpdater()
        }
    }

    private func currentShortcutAlbumSignature() -> [String: String] {
        Dictionary(albums.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Artwork Lookup

    /// Consulta síncrona apenas no cache em memória (sem I/O de disco nem decodificação).
    func cachedArtworkImage(for filename: String?, size: ArtworkSize = .full) -> UIImage? {
        artworkStore.cachedImage(for: filename, size: size)
    }

    /// Qualquer tamanho da capa que já esteja em memória (o maior deles).
    func cachedArtworkPreview(for filename: String?) -> UIImage? {
        artworkStore.cachedPreview(for: filename)
    }

    /// Decodifica a capa em segundo plano com downsampling para a faixa de tamanho pedida.
    func loadArtworkImage(for filename: String?, size: ArtworkSize = .full) async -> UIImage? {
        await artworkStore.loadImage(for: filename, size: size)
    }

    /// Leitura síncrona para fluxos imperativos fora de `body` (ex.: `AudioPlayerManager`
    /// para `NowPlayingView` e `MPNowPlayingInfoCenter`).
    func artworkImage(for filename: String?, size: ArtworkSize = .full) -> UIImage? {
        artworkStore.imageSync(for: filename, size: size)
    }

    /// Cor da página do álbum, se já foi calculada (sem ler o disco).
    func cachedAlbumTint(for filename: String?) -> UIColor? {
        guard let filename, !filename.isEmpty else { return nil }
        return albumTintCache.object(forKey: filename as NSString)
    }

    /// Calcula a cor da capa a partir da miniatura, fora da thread da tela.
    func loadAlbumTint(for filename: String?) async -> UIColor? {
        guard let filename, !filename.isEmpty else { return nil }
        if let ready = cachedAlbumTint(for: filename) { return ready }
        guard let thumb = await loadArtworkImage(for: filename, size: .thumb) else { return nil }
        guard let tint = await Task.detached(priority: .userInitiated, operation: {
            ArtworkTint.color(from: thumb)
        }).value else { return nil }
        albumTintCache.setObject(tint, forKey: filename as NSString)
        return tint
    }

    /// Tira do cache todas as versões de uma capa apagada ou regravada.
    private func forgetArtwork(_ filename: String) {
        artworkStore.remove(filename: filename)
        albumTintCache.removeObject(forKey: filename as NSString)
    }

    @ObservationIgnored private let albumTintCache = NSCache<NSString, UIColor>()

    // MARK: - File Path Resolution

    func localURL(for item: DriveItem) -> URL? {
        if let rel = item.localRelativePath ?? relativePathByDriveID[item.id] {
            let url = documentsDir.appendingPathComponent(rel)
            if fileManager.fileExists(atPath: url.path) {
                return url
            }
        }
        // Fallback: legacy Application Support path (from v1.0)
        guard hasLegacyFolder else { return nil }
        let ext = item.fileExtension.isEmpty ? "flac" : item.fileExtension
        let legacy = legacyFolder.appendingPathComponent("\(item.id).\(ext)")
        if fileManager.fileExists(atPath: legacy.path) {
            return legacy
        }
        return nil
    }

    private var legacyFolder: URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OfflineMusic", isDirectory: true)
    }

    /// Pasta da v1.0: verificada uma vez (antes, cada linha da lista do Drive consultava o disco).
    @ObservationIgnored private lazy var hasLegacyFolder: Bool = fileManager.fileExists(atPath: legacyFolder.path)

    private struct LocalImportCandidate: Sendable {
        let id: String
        let relativePath: String?
        let fileExtension: String
    }

    /// Verifica fora da thread principal quais importações locais ainda existem no disco.
    /// Devolve os IDs cujos arquivos sumiram (usado para limpar a fila restaurada após o launch).
    func missingLocalImportIDs(in items: [DriveItem]) async -> Set<String> {
        var seen = Set<String>()
        var candidates: [LocalImportCandidate] = []
        for item in items where item.isLocalImport && seen.insert(item.id).inserted {
            let rel = item.localRelativePath ?? relativePathByDriveID[item.id]
            let ext = item.fileExtension.isEmpty ? "flac" : item.fileExtension
            candidates.append(LocalImportCandidate(id: item.id, relativePath: rel, fileExtension: ext))
        }
        guard !candidates.isEmpty else { return [] }
        let docsDir = documentsDir
        let legacyDir = legacyFolder
        return await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let checkLegacy = fm.fileExists(atPath: legacyDir.path)
            var missing = Set<String>()
            for entry in candidates {
                if let rel = entry.relativePath {
                    let url = docsDir.appendingPathComponent(rel)
                    if fm.fileExists(atPath: url.path) { continue }
                }
                if checkLegacy {
                    let legacy = legacyDir.appendingPathComponent("\(entry.id).\(entry.fileExtension)")
                    if fm.fileExists(atPath: legacy.path) { continue }
                }
                missing.insert(entry.id)
            }
            return missing
        }.value
    }

    /// Consulta o índice em memória (sem disco). Chamado para cada linha da lista do Drive
    /// a cada redesenho; o índice é conferido com o disco ao abrir o app e em cada varredura.
    func isDownloaded(_ item: DriveItem) -> Bool {
        _ = libraryRevision
        if item.localRelativePath != nil || relativePathByDriveID[item.id] != nil { return true }
        return hasLegacyFolder && localURL(for: item) != nil
    }

    // MARK: - Drive × biblioteca

    private var driveIndex: DriveLibraryIndex {
        _ = libraryRevision
        if let driveIndexCache { return driveIndexCache }
        let index = DriveLibraryIndex(tracks: downloadedTracks, names: driveNameKeys)
        driveIndexCache = index
        return index
    }

    func driveStatus(of item: DriveItem) -> DriveTrackStatus {
        // Músicas da v1.0 ficam fora do índice de caminhos.
        let status = driveIndex.status(of: item)
        return status == .missing && isDownloaded(item) ? .onPhone : status
    }

    /// Os stems do iPhone que são este arquivo (do Drive ou da biblioteca). Só com certeza: um "talvez"
    /// tocaria outra música.
    func stemsTrack(for item: DriveItem) -> StemsTrack? {
        guard StemsLibrary.isStemsFile(item), driveStatus(of: item).isOnPhone,
              let track = libraryTrack(for: item) else { return nil }
        return stemsTracks.first { $0.id == track.id }
    }

    func libraryTrack(for item: DriveItem) -> DriveItem? {
        driveIndex.track(for: item)
    }

    /// A música foi enviada (ou já estava) no Drive: a tela do Drive passa a mostrá-la como "No iPhone".
    func recordDriveCopy(of trackID: String, driveID: String, md5: String, size: Int64) {
        guard let idx = downloadedTracks.firstIndex(where: { $0.id == trackID }) else { return }
        var track = downloadedTracks[idx]
        // O arquivo pode ter sido trocado durante o envio.
        guard track.size == nil || track.size == size else { return }
        track.contentMD5 = md5
        if track.id != driveID, !(track.linkedDriveIDs ?? []).contains(driveID) {
            track.linkedDriveIDs = (track.linkedDriveIDs ?? []) + [driveID]
        }
        guard track != downloadedTracks[idx] else { return }
        downloadedTracks[idx] = track
        saveIndex()
    }

    func driveSummary(of items: [DriveItem]) -> DriveDownloadSummary {
        driveIndex.summary(of: items)
    }

    /// Reconhece, pelo conteúdo, músicas do Drive que já estão no iPhone por outro caminho.
    /// Só lê os arquivos com o mesmo tamanho de algum do Drive, e cada um uma vez só.
    /// - Parameter onProgress: ids ainda não lidos e o total a ler. Grava aos poucos: são centenas
    ///   de megas por música, e fechar o app no meio não pode perder o que já foi lido.
    func linkDriveCopies(
        _ driveItems: [DriveItem], includingCopies: Bool = false,
        onProgress: ((_ unread: Set<String>, _ total: Int) -> Void)? = nil
    ) async {
        let unread = DriveLibraryIndex.needingMD5(
            tracks: downloadedTracks, driveItems: driveItems, includingCopies: includingCopies
        )
        var left = Set(unread.map(\.id))
        onProgress?(left, unread.count)
        var found: [String: (md5: String, path: String, size: Int64?)] = [:]
        for track in unread {
            guard !Task.isCancelled else { break }
            if let path = track.localRelativePath, let url = localURL(for: track) {
                let md5 = await Task.detached(priority: .userInitiated) { DriveLibraryIndex.md5(of: url) }.value
                if let md5 { found[track.id] = (md5, path, track.size) }
            }
            left.remove(track.id)
            if found.count >= 25 {
                applyDriveLinks(found, driveItems)
                found = [:]
            }
            onProgress?(left, unread.count)
        }
        applyDriveLinks(found, driveItems)
    }

    private func applyDriveLinks(_ found: [String: (md5: String, path: String, size: Int64?)], _ driveItems: [DriveItem]) {
        var tracks = downloadedTracks
        for idx in tracks.indices where tracks[idx].contentMD5 == nil {
            // O arquivo pode ter sido trocado enquanto era lido.
            guard let new = found[tracks[idx].id], new.path == tracks[idx].localRelativePath,
                  new.size == tracks[idx].size else { continue }
            tracks[idx].contentMD5 = new.md5
        }
        let links = DriveLibraryIndex.links(tracks: tracks, driveItems: driveItems)
        for idx in tracks.indices {
            if let ids = links[tracks[idx].id] { tracks[idx].linkedDriveIDs = ids.isEmpty ? nil : ids }
        }
        // Nada novo: não refaz as listas da biblioteca à toa.
        guard tracks != downloadedTracks else { return }
        downloadedTracks = tracks
        saveIndex()
    }

    func isDownloading(_ item: DriveItem) -> Bool {
        downloadProgressStore.isDownloading(item.id)
    }

    /// Músicas no iPhone: um par 7.1.4 são dois arquivos e uma música só. O mesmo número em todas as
    /// telas (Armazenamento contava arquivos e "Buscar e apagar", músicas: 973 × 962).
    var songCount: Int { downloadedTracks.count - surroundPairs.count }

    var formattedTotalStorage: String {
        ByteCountFormatter.string(fromByteCount: totalStorageBytes, countStyle: .file)
    }

    // MARK: - Scan Documents/ (Finder USB, Files App, Wi-Fi Uploads)

    func scanDocumentsFolder() async {
        // Já há uma varredura na fila que ainda não começou: ela vai ver tudo o que
        // existe agora, então espera por ela em vez de enfileirar outra (vários
        // envios Wi-Fi seguidos disparavam uma varredura completa por arquivo).
        if let pending = pendingScan {
            await pending.value
            return
        }
        let previous = scanChain
        let task = Task { @MainActor in
            await previous?.value
            self.pendingScan = nil
            await self.performScan()
        }
        pendingScan = task
        scanChain = task
        await task.value
    }

    private struct ScanEntry: Sendable {
        let url: URL
        let relativePath: String
        let parentFolder: String
        let size: Int64
        let created: Date?
    }

    /// Percorre Documents/ fora da thread principal (pastas grandes travavam a interface).
    private nonisolated static func enumerateAudioFiles(in docsDir: URL) -> [ScanEntry] {
        let fm = FileManager.default
        let docsPath = docsDir.standardizedFileURL.path
        guard let enumerator = fm.enumerator(
            at: docsDir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        removeStalePartFiles(in: docsDir)

        var entries: [ScanEntry] = []
        while let fileURL = enumerator.nextObject() as? URL {
            // Documents/Inbox é a área de chegada do iOS (AirDrop, "Copiar para"); o app move daí.
            if fileURL.lastPathComponent == "Inbox", fileURL.deletingLastPathComponent().standardizedFileURL.path == docsDir.standardizedFileURL.path {
                enumerator.skipDescendants()
                continue
            }
            let ext = fileURL.pathExtension.lowercased()
            guard DriveItem.supportedAudioExtensions.contains(ext) else { continue }
            let stdPath = fileURL.standardizedFileURL.path
            guard stdPath.hasPrefix(docsPath) else { continue }
            var rel = String(stdPath.dropFirst(docsPath.count))
            if rel.hasPrefix("/") { rel.removeFirst() }

            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
            let size = values?.fileSize.map { Int64($0) } ?? 0
            let parentName = fileURL.deletingLastPathComponent().lastPathComponent
            let cleanFolder = (parentName == "Documents" || parentName == "Drive" || parentName == "Importadas") ? "" : parentName
            entries.append(ScanEntry(url: fileURL, relativePath: rel, parentFolder: cleanFolder, size: size, created: values?.creationDate))
        }
        return entries
    }

    /// Envios Wi-Fi interrompidos (app fechado no meio) deixavam ".xxxx.part" ocultos para
    /// sempre, ocupando espaço sem aparecer em lugar nenhum. Só apaga os parados há 1 hora.
    private nonisolated static func removeStalePartFiles(in docsDir: URL) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: docsDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let limit = Date().addingTimeInterval(-3600)
        while let url = enumerator.nextObject() as? URL {
            let name = url.lastPathComponent
            guard name.hasPrefix("."), name.hasSuffix(".part") else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < limit { try? fm.removeItem(at: url) }
        }
    }

    private func performScan() async {
        isScanningLocal = true
        defer { isScanningLocal = false }

        let docsDir = documentsDir
        let filesToIndex = await Task.detached(priority: .userInitiated) {
            Self.enumerateAudioFiles(in: docsDir)
        }.value
        let foundRelativePaths = Set(filesToIndex.map(\.relativePath))

        // Keep existing tracks that still exist on disk
        let snapshot = downloadedTracks
        var updated = snapshot.filter { track in
            if let rel = track.localRelativePath {
                return foundRelativePaths.contains(rel)
            }
            return localURL(for: track) != nil
        }

        let existingRelPaths = Set(updated.compactMap(\.localRelativePath))

        for entry in filesToIndex where !existingRelPaths.contains(entry.relativePath) {
            // hashValue muda a cada abertura do app: usa um hash estável.
            let itemId = "local-\(Self.stableHash(entry.relativePath))"
            var item = DriveItem(
                id: itemId,
                name: entry.url.lastPathComponent,
                mimeType: "audio/\(entry.url.pathExtension.lowercased())",
                size: entry.size,
                folderName: entry.parentFolder.isEmpty ? nil : entry.parentFolder,
                localRelativePath: entry.relativePath,
                isLocalImport: true
            )
            item.addedAt = entry.created ?? Date()
            item = await enrichWithMetadata(item: item, fileURL: entry.url)
            updated.append(item)
        }

        // Relê as faixas lidas por um extrator mais antigo (uma vez só: grava a versão) e as
        // que mudaram de tamanho: o mesmo nome enviado de novo pelo Wi-Fi (ou pelo Finder)
        // substitui o arquivo, e a biblioteca mostrava as tags e a duração do antigo.
        let sizeByPath = Dictionary(filesToIndex.map { ($0.relativePath, $0.size) }, uniquingKeysWith: { a, _ in a })
        // Biblioteca de antes da data de entrada: usa a data de criação do arquivo.
        let createdByPath = Dictionary(filesToIndex.compactMap { e in e.created.map { (e.relativePath, $0) } }, uniquingKeysWith: { a, _ in a })
        for idx in updated.indices where updated[idx].addedAt == nil {
            updated[idx].addedAt = updated[idx].localRelativePath.flatMap { createdByPath[$0] } ?? Date.distantPast
        }
        for idx in updated.indices {
            let stored = updated[idx].size ?? 0
            let onDisk = updated[idx].localRelativePath.flatMap { sizeByPath[$0] } ?? 0
            if stored <= 0, onDisk > 0 {
                updated[idx].size = onDisk
            }
            let replaced = stored > 0 && onDisk > 0 && stored != onDisk
            if replaced {
                // Outro conteúdo no mesmo caminho: o que se sabia dele não vale mais.
                updated[idx].contentMD5 = nil
                updated[idx].linkedDriveIDs = nil
            }
            if (updated[idx].metadataVersion ?? 0) < Self.currentMetadataVersion || replaced,
               let url = localURL(for: updated[idx]) {
                updated[idx] = await enrichWithMetadata(item: updated[idx], fileURL: url)
                // O tamanho guardado também pode ser o do arquivo ainda pela metade.
                if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                    updated[idx].size = Int64(size)
                }
            }
        }

        // Biblioteca antiga: preenche canais e Atmos das faixas que ainda não têm
        for idx in updated.indices where updated[idx].channelCount == nil || updated[idx].isAtmos == nil {
            if let url = localURL(for: updated[idx]) {
                let format = await MetadataExtractor.formatSummary(for: url)
                if updated[idx].channelCount == nil { updated[idx].channelCount = format.channels }
                // false quando não deu para ler, para não reler a cada varredura.
                updated[idx].isAtmos = format.isAtmos ?? false
            }
        }

        // Durante os `await` acima a lista pode ter mudado: mantém downloads que
        // terminaram no meio da varredura e não ressuscita faixas apagadas nesse tempo.
        let currentIDs = Set(downloadedTracks.map(\.id))
        let snapshotIDs = Set(snapshot.map(\.id))
        updated.removeAll { snapshotIDs.contains($0.id) && !currentIDs.contains($0.id) }
        // Edições feitas no app (ou "Restaurar") durante a varredura: valem as atuais.
        let currentByID = Dictionary(downloadedTracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let snapshotByID = Dictionary(snapshot.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for idx in updated.indices {
            let id = updated[idx].id
            guard let now = currentByID[id], let before = snapshotByID[id] else { continue }
            // Reconhecida no Drive ou baixada de novo durante a varredura.
            if now.contentMD5 != before.contentMD5 || now.linkedDriveIDs != before.linkedDriveIDs {
                updated[idx] = now
                continue
            }
            guard now.userEdits != before.userEdits else { continue }
            if now.userEdits == nil {
                updated[idx] = now
            } else {
                updated[idx].userEdits = now.userEdits
                updated[idx].applyUserEdits()
            }
        }
        let updatedIDs = Set(updated.map(\.id))
        let updatedPaths = Set(updated.compactMap(\.localRelativePath))
        for track in downloadedTracks where !snapshotIDs.contains(track.id) && !updatedIDs.contains(track.id) {
            if let rel = track.localRelativePath, updatedPaths.contains(rel) {
                // A varredura indexou o mesmo arquivo como "local"; fica a versão do Drive.
                updated.removeAll { $0.localRelativePath == rel }
            }
            updated.append(track)
        }

        // Faixas que sumiram do disco por fora do app (Arquivos, Finder): a fila do player
        // também precisa saber, senão ao chegar nelas a reprodução parava com erro.
        let finalIDs = Set(updated.map(\.id))
        let vanished = downloadedTracks.filter { !finalIDs.contains($0.id) }

        downloadedTracks = updated.sorted {
            $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
        }
        saveIndex()
        if !vanished.isEmpty { player?.tracksDeleted(vanished) }
    }

    // MARK: - Import from iOS Files Picker

    func importExternalFiles(_ urls: [URL]) async {
        errorMessage = nil
        let importDir = documentsDir.appendingPathComponent("Importadas", isDirectory: true)
        if !fileManager.fileExists(atPath: importDir.path) {
            try? fileManager.createDirectory(at: importDir, withIntermediateDirectories: true)
        }
        // Para o aviso: o que entrou, o que já existia e o que falhou (caminhos em Documents).
        var added: [URL] = []
        var existing: [URL] = []
        var failed = 0
        let firstName = urls.first.map { ($0.lastPathComponent as NSString).deletingPathExtension } ?? ""
        importNotice = ImportNotice(kind: .importing, title: "Importando…", detail: urls.count == 1 ? firstName : "\(urls.count) itens")

        let docsPath = documentsDir.standardizedFileURL.path
        for url in urls {
            // Já está dentro do app: AirDrop/Mail/"Copiar para" deixam em Documents/Inbox.
            // Move para Importadas (senão a faixa aparecia duas vezes e o Inbox nunca era limpo);
            // fora do Inbox, basta a varredura.
            let path = url.standardizedFileURL.path
            if path.hasPrefix(docsPath + "/") {
                if path.hasPrefix(docsPath + "/Inbox/") {
                    let isAudio = DriveItem.supportedAudioExtensions.contains(url.pathExtension.lowercased())
                    if isAudio, let dest = importDestination(for: url, in: importDir) {
                        if (try? fileManager.moveItem(at: url, to: dest)) != nil { added.append(dest) } else { failed += 1 }
                    } else {
                        // Não é áudio, ou é o mesmo arquivo que já foi importado.
                        if isAudio { existing.append(importDir.appendingPathComponent(sanitizeFilename(url.lastPathComponent))) }
                        try? fileManager.removeItem(at: url)
                    }
                } else {
                    existing.append(url)
                }
                continue
            }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                // Pasta: entra com as subpastas (ex.: "Álbum/CD 1", "Álbum/CD 2"), até 6 níveis.
                // Antes só o primeiro nível era copiado e um álbum duplo chegava vazio.
                let folderName = sanitizeFilename(url.lastPathComponent)
                let destRoot = importDir.appendingPathComponent(folderName, isDirectory: true)
                for (child, relativeDir) in audioFiles(in: url, depth: 0, relativeDir: "") {
                    var destFolder = destRoot
                    for part in relativeDir.split(separator: "/") {
                        destFolder.appendPathComponent(sanitizeFilename(String(part)), isDirectory: true)
                    }
                    if let dest = importDestination(for: child, in: destFolder) {
                        if await copyInBackground(from: child, to: dest) { added.append(dest) } else { failed += 1 }
                    } else {
                        existing.append(destFolder.appendingPathComponent(sanitizeFilename(child.lastPathComponent)))
                    }
                }
            } else if DriveItem.supportedAudioExtensions.contains(url.pathExtension.lowercased()) {
                if let dest = importDestination(for: url, in: importDir) {
                    if await copyInBackground(from: url, to: dest) { added.append(dest) } else { failed += 1 }
                } else {
                    existing.append(importDir.appendingPathComponent(sanitizeFilename(url.lastPathComponent)))
                }
            }
        }

        await scanDocumentsFolder()
        importNotice = makeImportNotice(added: added, existing: existing, failed: failed)
    }

    /// Monta o aviso a partir dos arquivos e das faixas que a varredura criou para eles.
    private func makeImportNotice(added: [URL], existing: [URL], failed: Int) -> ImportNotice {
        let docsPath = documentsDir.standardizedFileURL.path + "/"
        func tracks(for urls: [URL]) -> [DriveItem] {
            let rels = Set(urls.map { $0.standardizedFileURL.path.replacingOccurrences(of: docsPath, with: "") })
            return downloadedTracks.filter { rels.contains($0.localRelativePath ?? "") }
        }
        let new = tracks(for: added)
        let old = tracks(for: existing)
        let describe: (DriveItem) -> String = { t in
            t.metaArtist != nil ? "\(t.displayTitle) · \(t.displayArtist)" : t.displayTitle
        }

        if !new.isEmpty || !added.isEmpty {
            let count = max(new.count, added.count)
            var detail = count == 1 ? new.first.map(describe) : "Estão na Biblioteca"
            if failed > 0 { detail = "\(failed) não puderam ser importadas" }
            return ImportNotice(
                kind: .done,
                title: count == 1 ? "Música importada" : "\(count) músicas importadas",
                detail: detail,
                tracks: new,
                artworkFilename: new.first?.artworkFilename
            )
        }
        if !existing.isEmpty {
            return ImportNotice(
                kind: .already,
                title: existing.count == 1 ? "Já estava na Biblioteca" : "Já estavam na Biblioteca",
                detail: old.count == 1 ? old.first.map(describe) : nil,
                tracks: old,
                artworkFilename: old.first?.artworkFilename
            )
        }
        if failed > 0 {
            return ImportNotice(kind: .failed, title: "Não foi possível importar", detail: errorMessage)
        }
        return ImportNotice(kind: .failed, title: "Nenhuma música encontrada", detail: "Formatos aceitos: FLAC, WAV, M4A, MP3 e outros de áudio.")
    }

    /// Arquivos de áudio de uma pasta escolhida no app Arquivos, com o caminho da subpasta.
    private func audioFiles(in folder: URL, depth: Int, relativeDir: String) -> [(URL, String)] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [(URL, String)] = []
        for child in contents.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDir {
                if depth < 6 {
                    let sub = relativeDir.isEmpty ? child.lastPathComponent : "\(relativeDir)/\(child.lastPathComponent)"
                    result += audioFiles(in: child, depth: depth + 1, relativeDir: sub)
                }
            } else if DriveItem.supportedAudioExtensions.contains(child.pathExtension.lowercased()) {
                result.append((child, relativeDir))
            }
        }
        return result
    }

    /// Onde gravar um arquivo importado sem apagar outro de mesmo nome: "Nome (2).flac"…
    /// nil = já existe um arquivo igual (mesmo nome e tamanho), não precisa importar de novo.
    private func importDestination(for source: URL, in folder: URL) -> URL? {
        let name = sanitizeFilename(source.lastPathComponent)
        var dest = folder.appendingPathComponent(name)
        guard fileManager.fileExists(atPath: dest.path) else { return dest }
        let size = { (u: URL) in (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }
        if let a = size(source), a == size(dest) { return nil }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var copy = 2
        repeat {
            dest = folder.appendingPathComponent(ext.isEmpty ? "\(stem) (\(copy))" : "\(stem) (\(copy)).\(ext)")
            copy += 1
        } while fileManager.fileExists(atPath: dest.path)
        return dest
    }

    /// Copia fora da thread principal (arquivos 7.1 grandes travavam a tela) e com
    /// coordenação: se o arquivo estiver só no iCloud, o iOS baixa antes.
    @discardableResult
    private func copyInBackground(from src: URL, to dst: URL) async -> Bool {
        let failed: Bool = await Task.detached(priority: .userInitiated) {
            do {
                try LinkedFoldersManager.coordinatedCopy(from: src, to: dst)
                return false
            } catch {
                return true
            }
        }.value
        if failed {
            errorMessage = "Não foi possível importar \(src.lastPathComponent)."
        }
        return !failed
    }

    // MARK: - Download from Google Drive

    /// O que acompanha cada transferência, para terminá-la mesmo se o iOS fechar o app no meio.
    private struct DownloadTicket: Codable {
        let item: DriveItem
        let relativePath: String
    }

    /// - Parameter replacing: troca a cópia do iPhone pela versão nova do Drive. A antiga só sai
    ///   depois que a nova chegou inteira.
    func download(item: DriveItem, auth: GoogleAuthService, drive: GoogleDriveService, replacing: Bool = false) async {
        guard !item.isFolder, replacing || !isDownloaded(item), !isDownloading(item) else { return }
        // O erro anterior não é apagado aqui: em "baixar pasta inteira" a falha de uma faixa
        // sumia quando a seguinte começava. Ele sai quando a pessoa fecha o aviso.
        downloadProgressStore.setProgress(0.01, for: item.id)
        let downloadToken = UUID()
        downloadTokens[item.id] = downloadToken
        /// Este download ainda é o atual desta faixa (não foi cancelado nem substituído)?
        func isCurrentDownload() -> Bool { downloadTokens[item.id] == downloadToken }

        do {
            let token = try await resolveAccessToken(auth: auth)
            // Cancelado enquanto renovava o token: nem começa a transferência.
            guard isCurrentDownload() else { return }

            let relativePath = downloadPath(for: item)
            let destURL = documentsDir.appendingPathComponent(relativePath)
            try? fileManager.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            reservedPaths.insert(relativePath)
            defer { reservedPaths.remove(relativePath) }

            let ticket = DownloadTicket(item: item, relativePath: relativePath)
            let url = drive.mediaURL(for: item.id)
            do {
                try await transfer(ticket, from: url, token: token, to: destURL, downloadToken: downloadToken)
            } catch let error as NSError where error.domain == Self.downloadErrorDomain && error.code == 401 {
                // O token vale 1 hora e venceu com o download na fila: tenta uma vez com outro.
                let fresh = try await resolveAccessToken(auth: auth)
                guard isCurrentDownload() else { return }
                try await transfer(ticket, from: url, token: fresh, to: destURL, downloadToken: downloadToken)
            }
            await addToLibrary(ticket, isWanted: isCurrentDownload)
        } catch {
            if (error as NSError).code != NSURLErrorCancelled, isCurrentDownload() {
                errorMessage = "Falha ao baixar \(item.displayTitle): \(error.localizedDescription)"
            }
        }

        // Só limpa se ainda for o download atual: senão apagaria o de um novo pedido.
        guard isCurrentDownload() else { return }
        clearDownloadState(item.id)
    }

    private func clearDownloadState(_ id: String) {
        downloadTokens.removeValue(forKey: id)
        activeTasks.removeValue(forKey: id)
        downloadProgressStore.clearProgress(for: id)
    }

    private nonisolated static let downloadErrorDomain = "OfflineDownload"

    /// Caminho em Documents para um arquivo do Drive. Baixar de novo reaproveita o que já é dele.
    private func downloadPath(for item: DriveItem) -> String {
        if let current = downloadedTracks.first(where: { $0.id == item.id })?.localRelativePath,
           (current as NSString).pathExtension.lowercased() == item.fileExtension {
            return current
        }
        let folder = driveDownloadsDir.lastPathComponent + "/" + sanitizeFilename(item.folderName ?? "Drive")
        // Duas pastas do Drive com o mesmo nome (ex.: "CD1" de álbuns diferentes) caíam no
        // mesmo arquivo: um download apagava o outro. Se o nome já é de OUTRA faixa, usa
        // "Nome (2).flac", "Nome (3).flac"… Vale também para um arquivo que está na pasta e
        // ainda não entrou na biblioteca.
        let baseName = sanitizeFilename(item.name)
        let ext = (baseName as NSString).pathExtension
        let stem = (baseName as NSString).deletingPathExtension
        var path = "\(folder)/\(baseName)"
        var copy = 2
        while reservedPaths.contains(path)
            || fileManager.fileExists(atPath: documentsDir.appendingPathComponent(path).path) {
            path = "\(folder)/" + (ext.isEmpty ? "\(stem) (\(copy))" : "\(stem) (\(copy)).\(ext)")
            copy += 1
        }
        return path
    }

    /// Baixa o arquivo e o coloca em `destURL`.
    private func transfer(
        _ ticket: DownloadTicket, from url: URL, token: String, to destURL: URL, downloadToken: UUID
    ) async throws {
        let id = ticket.item.id
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let task = downloadSession.downloadTask(with: request)
            task.taskDescription = (try? JSONEncoder().encode(ticket)).map { String(decoding: $0, as: UTF8.self) }
            activeTasks[id] = task
            delegateProxy.register(
                taskId: task.taskIdentifier,
                onProgress: { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.downloadTokens[id] == downloadToken else { return }
                        self.downloadProgressStore.setProgress(fraction, for: id)
                    }
                },
                onFinish: { tempURL, response, error in
                    continuation.resume(with: Result {
                        try Self.place(tempURL, response: response, error: error, at: destURL)
                    })
                }
            )
            task.resume()
        }
    }

    /// Confere a resposta e move o arquivo recebido para o lugar dele.
    private nonisolated static func place(_ tempURL: URL?, response: URLResponse?, error: Error?, at destURL: URL) throws {
        let fm = FileManager.default
        do {
            if let error { throw error }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw NSError(domain: downloadErrorDomain, code: http.statusCode, userInfo: [
                    NSLocalizedDescriptionKey: GoogleDriveService.httpMessage(http.statusCode)
                ])
            }
            guard let tempURL else {
                throw NSError(domain: downloadErrorDomain, code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "Arquivo temporário ausente."
                ])
            }
            // Troca de uma vez só: antes apagava o arquivo que já estava ali e,
            // se mover o novo falhasse, ficava sem nenhum dos dois.
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destURL)
            }
        } catch {
            // Em erro, o arquivo temporário (às vezes o corpo do erro HTTP) sobraria.
            if let tempURL { try? fm.removeItem(at: tempURL) }
            throw error
        }
    }

    /// Lê as tags do arquivo recebido e o coloca na biblioteca.
    private func addToLibrary(_ ticket: DownloadTicket, isWanted: () -> Bool) async {
        finishingDownloads += 1
        defer { finishingDownloads -= 1 }
        let id = ticket.item.id
        let relativePath = ticket.relativePath
        let destURL = documentsDir.appendingPathComponent(relativePath)

        var enriched = ticket.item
        enriched.localRelativePath = relativePath
        enriched.isLocalImport = false
        enriched.addedAt = Date()
        enriched.contentMD5 = await Task.detached(priority: .utility) { DriveLibraryIndex.md5(of: destURL) }.value
        // O tamanho da lista pode ser de antes de o arquivo mudar no Drive.
        if let size = (try? destURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
            enriched.size = Int64(size)
        }
        enriched = await enrichWithMetadata(item: enriched, fileURL: destURL)

        let previous = downloadedTracks.first { $0.id == id }
        // Cancelado (ou "apagar tudo") enquanto lia os metadados: não devolve a faixa à
        // biblioteca. Numa troca a versão nova já está no lugar da antiga, então ela fica.
        guard isWanted() || previous?.localRelativePath == relativePath else {
            try? fileManager.removeItem(at: destURL)
            return
        }
        if let previous {
            // Baixando de novo uma faixa que já foi editada no app: mantém as edições.
            enriched.userEdits = previous.userEdits
            enriched.applyUserEdits()
            enriched.addedAt = previous.addedAt
            if let old = previous.localRelativePath, old != relativePath {
                try? fileManager.removeItem(at: documentsDir.appendingPathComponent(old))
            }
        }

        // Agrupa remoção, inserção e ordenação numa única atribuição para que
        // `didSet { rebuildDerivedData() }` rode só uma vez por faixa baixada.
        var updatedTracks = downloadedTracks
        updatedTracks.removeAll { $0.id == id || $0.localRelativePath == relativePath }
        updatedTracks.append(enriched)
        updatedTracks.sort { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        downloadedTracks = updatedTracks
        saveIndex()
    }

    // MARK: - Downloads de uma abertura anterior

    /// Retoma o que continuou baixando depois que o iOS fechou o app. Chamado na abertura.
    func resumeBackgroundDownloads() {
        guard sessionConfiguration == nil else { return }
        // Antes de criar a sessão: ela entrega na hora o que terminou com o app fechado.
        delegateProxy.setOrphanHandlers(
            onProgress: { [weak self] task, fraction in
                Task { @MainActor in
                    guard let self, let ticket = Self.ticket(of: task),
                          self.activeTasks[ticket.item.id]?.taskIdentifier == task.taskIdentifier else { return }
                    self.downloadProgressStore.setProgress(fraction, for: ticket.item.id)
                }
            },
            onFinish: { [weak self] task, tempURL, error in
                Task { @MainActor in await self?.finishOrphan(task, tempURL: tempURL, error: error) }
            }
        )
        downloadSession.getAllTasks { [weak self] tasks in
            Task { @MainActor in
                for case let task as URLSessionDownloadTask in tasks { self?.adopt(task) }
            }
        }
    }

    private nonisolated static func ticket(of task: URLSessionTask) -> DownloadTicket? {
        task.taskDescription.flatMap { try? JSONDecoder().decode(DownloadTicket.self, from: Data($0.utf8)) }
    }

    /// Mostra (e deixa cancelar) uma transferência que já estava em andamento.
    private func adopt(_ task: URLSessionDownloadTask) {
        guard let ticket = Self.ticket(of: task), activeTasks[ticket.item.id] == nil,
              downloadTokens[ticket.item.id] == nil,
              !finishedOrphanTasks.contains(task.taskIdentifier) else { return }
        activeTasks[ticket.item.id] = task
        downloadTokens[ticket.item.id] = UUID()
        reservedPaths.insert(ticket.relativePath)
        downloadProgressStore.setProgress(0.01, for: ticket.item.id)
    }

    private func finishOrphan(_ task: URLSessionTask, tempURL: URL?, error: Error?) async {
        finishedOrphanTasks.insert(task.taskIdentifier)
        guard let ticket = Self.ticket(of: task) else {
            if let tempURL { try? fileManager.removeItem(at: tempURL) }
            return
        }
        let id = ticket.item.id
        let isAdopted = activeTasks[id]?.taskIdentifier == task.taskIdentifier
        // A mesma música foi pedida de novo nesta abertura: vale o pedido novo.
        guard isAdopted || downloadTokens[id] == nil else {
            if let tempURL { try? fileManager.removeItem(at: tempURL) }
            return
        }
        let token = downloadTokens[id] ?? UUID()
        downloadTokens[id] = token
        defer {
            reservedPaths.remove(ticket.relativePath)
            if downloadTokens[id] == token { clearDownloadState(id) }
        }
        do {
            // O caminho pode ter sido ocupado por outra música nesse meio-tempo.
            reservedPaths.remove(ticket.relativePath)
            let isFree = !fileManager.fileExists(atPath: documentsDir.appendingPathComponent(ticket.relativePath).path)
            let final = isFree ? ticket : DownloadTicket(item: ticket.item, relativePath: downloadPath(for: ticket.item))
            let destURL = documentsDir.appendingPathComponent(final.relativePath)
            try? fileManager.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.place(tempURL, response: task.response, error: error, at: destURL)
            await addToLibrary(final) { downloadTokens[id] == token }
        } catch {
            if (error as NSError).code != NSURLErrorCancelled {
                errorMessage = "Falha ao baixar \(ticket.item.displayTitle): \(error.localizedDescription)"
            }
        }
    }

    /// O iOS acordou o app porque os downloads terminaram: espera gravar o que chegou (e abrir
    /// os próximos da pasta) antes de deixá-lo dormir de novo.
    func finishBackgroundDownloads() async {
        _ = downloadSession
        // Os avisos da sessão chegam logo depois de acordar; o iOS dá só alguns segundos.
        for round in 0..<40 {
            try? await Task.sleep(for: .milliseconds(500))
            if round >= 3, finishingDownloads == 0 { break }
        }
        flushIndex()
    }

    private func resolveAccessToken(auth: GoogleAuthService) async throws -> String {
        if let accessTokenProvider {
            return try await accessTokenProvider()
        }
        return try await auth.validAccessToken()
    }

    func downloadAll(_ items: [DriveItem], auth: GoogleAuthService, drive: GoogleDriveService) async {
        var seen = Set<String>()
        let pending = items.filter { item in
            !item.isFolder && !isDownloaded(item) && !isDownloading(item) && seen.insert(item.id).inserted
        }
        guard !pending.isEmpty, !Task.isCancelled else { return }
        if let missing = missingSpace(for: pending) {
            errorMessage = "Falta espaço no iPhone: libere cerca de \(ByteCountFormatter.string(fromByteCount: missing, countStyle: .file)) para baixar estas músicas."
            return
        }
        let generation = batchGeneration

        // Aquece o token OAuth uma única vez antes de abrir downloads em paralelo,
        // evitando várias renovações simultâneas quando o token está vencido.
        do {
            _ = try await resolveAccessToken(auth: auth)
        } catch {
            if (error as NSError).code != NSURLErrorCancelled {
                errorMessage = error.localizedDescription
            }
            return
        }
        guard !Task.isCancelled, generation == batchGeneration else { return }

        let maxConcurrent = Self.maxConcurrentFolderDownloads
        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            let initialCount = min(maxConcurrent, pending.count)
            while nextIndex < initialCount {
                let item = pending[nextIndex]
                nextIndex += 1
                group.addTask {
                    await self.download(item: item, auth: auth, drive: drive)
                }
            }

            while await group.next() != nil {
                guard !Task.isCancelled, generation == batchGeneration, nextIndex < pending.count else { continue }
                let item = pending[nextIndex]
                nextIndex += 1
                group.addTask {
                    await self.download(item: item, auth: auth, drive: drive)
                }
            }
        }
    }

    /// Quanto falta liberar para baixar tudo, com 500 MB de folga para o iPhone seguir
    /// funcionando. nil = cabe (ou não deu para saber).
    private func missingSpace(for items: [DriveItem]) -> Int64? {
        let needed = items.reduce(Int64(500_000_000)) { $0 + max($1.size ?? 0, 0) }
        let values = try? documentsDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, free > 0, free < needed else { return nil }
        return needed - free
    }

    func cancelDownload(for item: DriveItem) {
        activeTasks[item.id]?.cancel()
        clearDownloadState(item.id)
    }

    /// Para tudo, inclusive o que ainda não começou de "baixar as que faltam".
    func cancelAllDownloads() {
        batchGeneration += 1
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()
        downloadTokens.removeAll()
        downloadProgressStore.clearAll()
    }

    func delete(_ requested: DriveItem) {
        delete([requested])
    }

    /// Apaga cópias (arquivo comum, par 7.1.4 ou stems) soltando antes os players que as usam.
    func deleteCopies(_ copies: [DuplicateCopy], surround714: Surround714Player, stems: StemsPlayer) {
        for pair in copies.compactMap(\.pair) { surround714.forget(pair) }
        let files = copies.flatMap(\.files)
        for track in StemsLibrary.tracks(from: files) { stems.forget(track) }
        delete(files)
    }

    /// As faixas da Biblioteca como cópias: a faixa base de um 7.1.4 vira o par inteiro.
    func copies(of tracks: [DriveItem]) -> [DuplicateCopy] {
        tracks.map { track in
            surroundPairByBaseID[track.id].map { DuplicateFinder.copy(of: $0) } ?? DuplicateFinder.copy(of: track)
        }
    }

    /// Apaga vários de uma vez: a biblioteca é reagrupada e gravada uma vez só
    /// (apagar as cópias repetidas uma a uma refazia tudo a cada arquivo).
    func delete(_ requested: [DriveItem]) {
        guard !requested.isEmpty else { return }
        // A lista do Drive passa o item "cru" (sem capa/caminho): usa o registro da biblioteca.
        // Se for a faixa base de um par 7.1.4, apaga também o arquivo de alturas.
        var expanded = requested
        for r in requested {
            if let pair = surroundPairByBaseID[r.id], !expanded.contains(where: { $0.id == pair.heights.id }) {
                expanded.append(pair.heights)
            }
        }
        let items = expanded.map { r in downloadedTracks.first(where: { $0.id == r.id }) ?? r }
        let ids = Set(items.map(\.id))
        for item in items {
            // Trocando pela versão nova do Drive: sem isto ela voltaria à biblioteca.
            if isDownloading(item) { cancelDownload(for: item) }
            if let url = localURL(for: item) {
                try? fileManager.removeItem(at: url)
            }
        }
        for art in Set(items.compactMap(\.artworkFilename)) {
            let otherUsesArt = downloadedTracks.contains { !ids.contains($0.id) && $0.artworkFilename == art }
            if !otherUsesArt {
                try? fileManager.removeItem(at: artworkDir.appendingPathComponent(art))
                forgetArtwork(art)
            }
        }
        downloadedTracks.removeAll { ids.contains($0.id) }
        forgetTrackState(ids)
        saveIndex()
        player?.tracksDeleted(items)
    }

    /// Faixa apagada: esquece "oculta" e o agrupamento manual. O id volta igual ao baixar de
    /// novo (id do Drive) ou copiar de novo (caminho do arquivo), e a música voltava oculta.
    private func forgetTrackState(_ ids: Set<String>) {
        if !hiddenTrackIDs.isDisjoint(with: ids) {
            hiddenTrackIDs.subtract(ids)
            UserDefaults.standard.set(Array(hiddenTrackIDs), forKey: Self.hiddenTracksKey)
        }
        if manualVersionGroups.keys.contains(where: ids.contains) {
            for id in ids { manualVersionGroups[id] = nil }
            UserDefaults.standard.set(manualVersionGroups, forKey: Self.manualVersionsKey)
            let liveGroups = Set(manualVersionGroups.values)
            manualVersionNames = manualVersionNames.filter { liveGroups.contains($0.key) || !$0.key.hasPrefix("manual:") }
            UserDefaults.standard.set(manualVersionNames, forKey: Self.manualVersionNamesKey)
        }
    }

    /// Apaga o aviso de erro (o "x" do aviso).
    func clearError() { errorMessage = nil }

    func deleteAll() {
        // Downloads em andamento terminariam depois e devolveriam faixas à biblioteca zerada.
        cancelAllDownloads()
        player?.tracksDeleted(downloadedTracks)
        for item in downloadedTracks {
            if let url = localURL(for: item) {
                try? fileManager.removeItem(at: url)
            }
        }
        try? fileManager.removeItem(at: artworkDir)
        artworkStore.removeAll()
        albumTintCache.removeAllObjects()
        rewrittenArtwork.removeAll()
        forgetTrackState(Set(downloadedTracks.map(\.id)))
        downloadedTracks.removeAll()
        saveIndex()
    }

    // MARK: - Helpers

    func enrichWithMetadata(
        item: DriveItem,
        fileURL: URL,
        compressArtwork: @escaping @Sendable (Data) -> Data = MetadataExtractor.compressArtwork
    ) async -> DriveItem {
        var copy = item
        let meta = await MetadataExtractor.extract(from: fileURL)
        copy.metaTitle = meta.title
        copy.metaArtist = meta.artist
        copy.metaAlbum = meta.album
        copy.metaAlbumArtist = meta.albumArtist
        copy.trackNumber = meta.trackNumber
        copy.discNumber = meta.discNumber
        copy.metadataVersion = Self.currentMetadataVersion
        copy.durationSeconds = meta.durationSeconds
        copy.channelCount = meta.channelCount
        copy.isAtmos = meta.isAtmos ?? false

        if let artData = meta.artworkData {
            // Hash estável: com hashValue a chave mudava a cada abertura e a mesma capa
            // era gravada de novo em outro arquivo.
            let albumKey = Self.artworkHashKey(for: copy)
            let artKey = "\(Self.stableHash(albumKey)).jpg"
            let artURL = artworkDir.appendingPathComponent(artKey)
            // Reserva a chave na @MainActor para não recomprimir a mesma capa em faixas
            // paralelas, mas faz a compressão e escrita em disco fora da thread principal.
            if rewrittenArtwork.insert(artKey).inserted || !fileManager.fileExists(atPath: artURL.path) {
                let wrote = await Task.detached(priority: .utility) {
                    Self.writeArtworkData(artData, to: artURL, compress: compressArtwork)
                }.value
                if wrote {
                    forgetArtwork(artKey)
                } else {
                    rewrittenArtwork.remove(artKey)
                }
            }
            copy.artworkFilename = fileManager.fileExists(atPath: artURL.path) ? artKey : nil
        }
        // Edições feitas no app ficam por cima das tags recém-lidas.
        copy.applyUserEdits()
        return copy
    }

    /// Chave de hash da capa: álbuns compartilham uma capa por álbum+artista, mas faixas
    /// sem álbum ("Sem Álbum") incluem a identidade da faixa para que singles do mesmo
    /// artista mantenham cada um a sua própria capa.
    nonisolated static func artworkHashKey(for item: DriveItem) -> String {
        let album = item.displayAlbum
        let artist = item.metaAlbumArtist ?? item.displayArtist
        if album == DriveItem.noAlbumTitle {
            return "\(album)|\(artist)|\(item.id)"
        }
        return album + artist
    }

    /// Comprime e grava os bytes da capa de forma atômica, devolvendo `false` se a escrita falhar.
    nonisolated static func writeArtworkData(
        _ artData: Data,
        to artURL: URL,
        compress: (Data) -> Data = MetadataExtractor.compressArtwork
    ) -> Bool {
        let compressed = compress(artData)
        do {
            try compressed.write(to: artURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Edição de informações (nome, álbum, capa)

    /// Aplica edições a várias faixas de uma vez (ex.: um álbum inteiro).
    /// `artwork`: nova capa (fica salva no app; o arquivo de música não muda).
    func applyEdits(_ changes: TrackEdits, to trackIDs: Set<String>, artwork: UIImage? = nil) {
        var changes = changes
        if let artwork, let filename = saveCustomArtwork(artwork) {
            changes.artworkFilename = filename
        }
        var updated = downloadedTracks
        var touched: [DriveItem] = []
        for idx in updated.indices where trackIDs.contains(updated[idx].id) {
            let current = updated[idx].userEdits ?? TrackEdits()
            updated[idx].userEdits = current.merged(with: changes)
            updated[idx].applyUserEdits()
            touched.append(updated[idx])
        }
        guard !touched.isEmpty else { return }
        downloadedTracks = updated
        saveIndex()
        player?.refreshTrackInfo(touched)
        removeUnusedCustomArtwork()
    }

    /// Edições diferentes por faixa numa passada só (ex.: numerar 1, 2, 3…).
    func applyEdits(perTrack changes: [String: TrackEdits]) {
        guard !changes.isEmpty else { return }
        var updated = downloadedTracks
        var touched: [DriveItem] = []
        for idx in updated.indices {
            guard let change = changes[updated[idx].id] else { continue }
            updated[idx].userEdits = (updated[idx].userEdits ?? TrackEdits()).merged(with: change)
            updated[idx].applyUserEdits()
            touched.append(updated[idx])
        }
        guard !touched.isEmpty else { return }
        downloadedTracks = updated
        saveIndex()
        player?.refreshTrackInfo(touched)
    }

    /// Desfaz as edições e relê as tags originais do arquivo.
    func resetEdits(for trackIDs: Set<String>) async {
        var restored: [DriveItem] = []
        for track in downloadedTracks where trackIDs.contains(track.id) {
            var clean = track
            clean.userEdits = nil
            if track.userEdits?.artworkFilename != nil {
                clean.artworkFilename = nil
            }
            if let url = localURL(for: clean) {
                clean = await enrichWithMetadata(item: clean, fileURL: url)
            }
            restored.append(clean)
        }
        guard !restored.isEmpty else { return }
        let byID = Dictionary(restored.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        downloadedTracks = downloadedTracks.map { byID[$0.id] ?? $0 }
        saveIndex()
        player?.refreshTrackInfo(restored)
        removeUnusedCustomArtwork()
    }

    /// Capas escolhidas no app que nenhuma faixa usa mais (trocadas ou restauradas).
    private func removeUnusedCustomArtwork() {
        let inUse = Set(downloadedTracks.compactMap(\.artworkFilename))
        guard let files = try? fileManager.contentsOfDirectory(atPath: artworkDir.path) else { return }
        for file in files where file.hasPrefix("custom-") && !inUse.contains(file) {
            try? fileManager.removeItem(at: artworkDir.appendingPathComponent(file))
            forgetArtwork(file)
        }
    }

    /// Grava a capa escolhida (até 1400 px, JPEG) e devolve o nome do arquivo.
    private func saveCustomArtwork(_ image: UIImage) -> String? {
        let maxSide = CGFloat(ArtworkSize.full.rawValue)
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height, 1))
        let target = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let data = resized.jpegData(compressionQuality: 0.9) else { return nil }
        let filename = "custom-\(UUID().uuidString.prefix(12)).jpg"
        do {
            try data.write(to: artworkDir.appendingPathComponent(filename), options: .atomic)
            return filename
        } catch {
            errorMessage = "Não foi possível salvar a capa: \(error.localizedDescription)"
            return nil
        }
    }

    nonisolated private static func stableHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func sanitizeFilename(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        var cleaned = name.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Pasta do Drive chamada "." ou ".." escaparia da pasta de downloads
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? "SemNome" : cleaned
    }

    private func loadIndex() {
        let url = metadataURL
        let loaded = LibraryIndexStore.load(from: url)
        if !loaded.isHealthy, !loaded.tracks.isEmpty {
            Logger.storage.error("Índice da biblioteca com defeito: recuperadas \(loaded.tracks.count) faixas")
        }
        // Não checa `fileExists` por faixa na abertura: a reconciliação assíncrona em
        // `scanDocumentsFolder()` remove arquivos apagados fora do app após o primeiro frame.
        downloadedTracks = loaded.tracks.map { item in
            // Reaplica as edições: corrige faixas gravadas antes com número "0".
            var fixed = item
            fixed.applyUserEdits()
            return fixed
        }
        if loaded.isHealthy {
            Task.detached(priority: .utility) {
                do {
                    try LibraryIndexStore.saveBackup(of: loaded.tracks, for: url)
                } catch {
                    Logger.storage.error("Falha ao gravar a cópia do índice: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    /// Grava o índice fora da thread principal. Antes o JSON da biblioteca inteira era
    /// montado e gravado na thread principal a cada mudança (com milhares de faixas, um
    /// soluço na interface a cada download, edição ou exclusão).
    #if DEBUG
    /// Quando ativo (`-uiTestDemoLibrary`), impede que a biblioteca sintética seja gravada em disco.
    private var isUITestDemoMode = false
    #endif

    private func saveIndex() {
        #if DEBUG
        if isUITestDemoMode { return }
        #endif
        indexWriter.save(downloadedTracks, to: metadataURL)
    }

    /// Espera a última gravação do índice terminar (antes de o app ir para o fundo).
    func flushIndex() {
        #if DEBUG
        if isUITestDemoMode { return }
        #endif
        indexWriter.flush()
    }

    #if DEBUG
    func waitForShortcutSyncForTesting() async {
        await shortcutSyncTask?.value
    }

    /// Popula uma biblioteca sintética em memória com capas geradas por código (apenas para
    /// screenshots e hierarquias no Simulador via `-uiTestDemoLibrary`).
    func loadUITestDemoLibrary() {
        isUITestDemoMode = true

        let palette: [(String, UIColor, UIColor)] = [
            ("ui-demo-art-1.png", UIColor(red: 0x3B / 255.0, green: 0x4C / 255.0, blue: 0xCA / 255.0, alpha: 1), UIColor(red: 0x7C / 255.0, green: 0x3A / 255.0, blue: 0xED / 255.0, alpha: 1)),
            ("ui-demo-art-2.png", UIColor(red: 0xD9 / 255.0, green: 0x77 / 255.0, blue: 0x06 / 255.0, alpha: 1), UIColor(red: 0x9A / 255.0, green: 0x34 / 255.0, blue: 0x12 / 255.0, alpha: 1)),
            ("ui-demo-art-3.png", UIColor(red: 0x0D / 255.0, green: 0x94 / 255.0, blue: 0x88 / 255.0, alpha: 1), UIColor(red: 0x06 / 255.0, green: 0x4E / 255.0, blue: 0x3B / 255.0, alpha: 1)),
            ("ui-demo-art-4.png", UIColor(red: 0xDB / 255.0, green: 0x27 / 255.0, blue: 0x77 / 255.0, alpha: 1), UIColor(red: 0x4C / 255.0, green: 0x1D / 255.0, blue: 0x95 / 255.0, alpha: 1)),
            ("ui-demo-art-5.png", UIColor(red: 0x02 / 255.0, green: 0x84 / 255.0, blue: 0xC7 / 255.0, alpha: 1), UIColor(red: 0x0F / 255.0, green: 0x17 / 255.0, blue: 0x2A / 255.0, alpha: 1)),
            ("ui-demo-art-6.png", UIColor(red: 0xCA / 255.0, green: 0x8A / 255.0, blue: 0x04 / 255.0, alpha: 1), UIColor(red: 0x1E / 255.0, green: 0x29 / 255.0, blue: 0x3B / 255.0, alpha: 1)),
        ]

        let artDir = artworkDir
        try? fileManager.createDirectory(at: artDir, withIntermediateDirectories: true)
        for (index, entry) in palette.enumerated() {
            let (filename, topColor, bottomColor) = entry
            let size = CGSize(width: 300, height: 300)
            let renderer = UIGraphicsImageRenderer(size: size)
            let image = renderer.image { ctx in
                let cg = ctx.cgContext
                let space = CGColorSpaceCreateDeviceRGB()
                if let gradient = CGGradient(
                    colorsSpace: space,
                    colors: [topColor.cgColor, bottomColor.cgColor] as CFArray,
                    locations: [0, 1]
                ) {
                    cg.drawLinearGradient(
                        gradient,
                        start: .zero,
                        end: CGPoint(x: size.width, y: size.height),
                        options: []
                    )
                }
                // Anéis e arcos sutis para diferenciar visualmente cada capa sem usar texto.
                let ringCenter = CGPoint(
                    x: 90 + CGFloat((index * 37) % 120),
                    y: 90 + CGFloat((index * 53) % 120)
                )
                UIColor.white.withAlphaComponent(0.14).setFill()
                UIBezierPath(arcCenter: ringCenter, radius: 92, startAngle: 0, endAngle: .pi * 2, clockwise: true).fill()
                UIColor.white.withAlphaComponent(0.18).setStroke()
                let ring = UIBezierPath(arcCenter: CGPoint(x: 150, y: 150), radius: 74 + CGFloat(index % 3) * 14, startAngle: 0, endAngle: .pi * 2, clockwise: true)
                ring.lineWidth = 3
                ring.stroke()
                let wave = UIBezierPath()
                wave.move(to: CGPoint(x: 0, y: 220))
                wave.addCurve(to: CGPoint(x: 300, y: 205), controlPoint1: CGPoint(x: 95, y: 170), controlPoint2: CGPoint(x: 205, y: 265))
                wave.addLine(to: CGPoint(x: 300, y: 300))
                wave.addLine(to: CGPoint(x: 0, y: 300))
                wave.close()
                UIColor.black.withAlphaComponent(0.16).setFill()
                wave.fill()
            }
            if let data = image.pngData() {
                try? data.write(to: artDir.appendingPathComponent(filename), options: .atomic)
            }
            forgetArtwork(filename)
        }

        let now = Date()
        func track(
            id: String,
            name: String,
            mimeType: String,
            size: Int64,
            folderName: String,
            title: String,
            artist: String,
            album: String,
            trackNumber: Int,
            duration: Double,
            artwork: String,
            channels: Int,
            isAtmos: Bool,
            hoursAgo: Double
        ) -> DriveItem {
            var item = DriveItem(id: id, name: name, mimeType: mimeType, size: size, folderName: folderName)
            item.metaTitle = title
            item.metaArtist = artist
            item.metaAlbum = album
            item.metaAlbumArtist = artist
            item.trackNumber = trackNumber
            item.discNumber = 1
            item.durationSeconds = duration
            item.artworkFilename = artwork
            item.channelCount = channels
            item.isAtmos = isAtmos
            item.isLocalImport = true
            item.addedAt = now.addingTimeInterval(-hoursAgo * 3600)
            return item
        }

        downloadedTracks = [
            // Biblioteca: Horizonte Espacial (Octo Lab, Atmos)
            track(id: "demo-h-1", name: "01 Abertura Espacial.m4a", mimeType: "audio/mp4", size: 28_000_000, folderName: "Horizonte Espacial", title: "Abertura Espacial", artist: "Octo Lab", album: "Horizonte Espacial", trackNumber: 1, duration: 214, artwork: "ui-demo-art-1.png", channels: 6, isAtmos: true, hoursAgo: 1),
            track(id: "demo-h-2", name: "02 Horizonte Azul.m4a", mimeType: "audio/mp4", size: 26_500_000, folderName: "Horizonte Espacial", title: "Horizonte Azul", artist: "Octo Lab", album: "Horizonte Espacial", trackNumber: 2, duration: 198, artwork: "ui-demo-art-1.png", channels: 6, isAtmos: true, hoursAgo: 2),
            track(id: "demo-h-3", name: "03 Pulso em Órbita.m4a", mimeType: "audio/mp4", size: 31_200_000, folderName: "Horizonte Espacial", title: "Pulso em Órbita", artist: "Octo Lab", album: "Horizonte Espacial", trackNumber: 3, duration: 246, artwork: "ui-demo-art-1.png", channels: 6, isAtmos: true, hoursAgo: 3),

            // Biblioteca: Sala de Escuta (Coletivo Sul, 7.1)
            track(id: "demo-s-1", name: "01 Sala Aberta.flac", mimeType: "audio/flac", size: 92_000_000, folderName: "Sala de Escuta", title: "Sala Aberta", artist: "Coletivo Sul", album: "Sala de Escuta", trackNumber: 1, duration: 230, artwork: "ui-demo-art-2.png", channels: 8, isAtmos: false, hoursAgo: 10),
            track(id: "demo-s-2", name: "02 Oito Canais.flac", mimeType: "audio/flac", size: 84_500_000, folderName: "Sala de Escuta", title: "Oito Canais", artist: "Coletivo Sul", album: "Sala de Escuta", trackNumber: 2, duration: 185, artwork: "ui-demo-art-2.png", channels: 8, isAtmos: false, hoursAgo: 11),
            track(id: "demo-s-3", name: "03 Eco da Madeira.flac", mimeType: "audio/flac", size: 98_400_000, folderName: "Sala de Escuta", title: "Eco da Madeira", artist: "Coletivo Sul", album: "Sala de Escuta", trackNumber: 3, duration: 260, artwork: "ui-demo-art-2.png", channels: 8, isAtmos: false, hoursAgo: 12),

            // Biblioteca: Sessão Noturna (Marina Luz, 5.1)
            track(id: "demo-n-1", name: "01 Meia-Noite.flac", mimeType: "audio/flac", size: 68_000_000, folderName: "Sessão Noturna", title: "Meia-Noite", artist: "Marina Luz", album: "Sessão Noturna", trackNumber: 1, duration: 205, artwork: "ui-demo-art-3.png", channels: 6, isAtmos: false, hoursAgo: 20),
            track(id: "demo-n-2", name: "02 Vento Fino.flac", mimeType: "audio/flac", size: 73_200_000, folderName: "Sessão Noturna", title: "Vento Fino", artist: "Marina Luz", album: "Sessão Noturna", trackNumber: 2, duration: 242, artwork: "ui-demo-art-3.png", channels: 6, isAtmos: false, hoursAgo: 21),

            // Biblioteca: Acústico no Estúdio (Trio Prisma, estéreo)
            track(id: "demo-a-1", name: "01 Corda Solta.flac", mimeType: "audio/flac", size: 34_000_000, folderName: "Acústico no Estúdio", title: "Corda Solta", artist: "Trio Prisma", album: "Acústico no Estúdio", trackNumber: 1, duration: 190, artwork: "ui-demo-art-4.png", channels: 2, isAtmos: false, hoursAgo: 30),
            track(id: "demo-a-2", name: "02 Final Claro.flac", mimeType: "audio/flac", size: 38_100_000, folderName: "Acústico no Estúdio", title: "Final Claro", artist: "Trio Prisma", album: "Acústico no Estúdio", trackNumber: 2, duration: 218, artwork: "ui-demo-art-4.png", channels: 2, isAtmos: false, hoursAgo: 31),

            // Estúdio: Arquitetura 7.1.4 (Octo Lab, 2 pares)
            track(id: "demo-714-1-base", name: "01 Abertura [7.1.4 base].flac", mimeType: "audio/flac", size: 112_000_000, folderName: "Arquitetura 7.1.4", title: "Abertura", artist: "Octo Lab", album: "Arquitetura 7.1.4", trackNumber: 1, duration: 224, artwork: "ui-demo-art-5.png", channels: 8, isAtmos: false, hoursAgo: 4),
            track(id: "demo-714-1-alt", name: "01 Abertura [7.1.4 alturas].flac", mimeType: "audio/flac", size: 58_000_000, folderName: "Arquitetura 7.1.4", title: "Abertura", artist: "Octo Lab", album: "Arquitetura 7.1.4", trackNumber: 1, duration: 224, artwork: "ui-demo-art-5.png", channels: 4, isAtmos: false, hoursAgo: 4),
            track(id: "demo-714-2-base", name: "02 Reflexões [7.1.4 base].flac", mimeType: "audio/flac", size: 124_000_000, folderName: "Arquitetura 7.1.4", title: "Reflexões", artist: "Octo Lab", album: "Arquitetura 7.1.4", trackNumber: 2, duration: 251, artwork: "ui-demo-art-5.png", channels: 8, isAtmos: false, hoursAgo: 5),
            track(id: "demo-714-2-alt", name: "02 Reflexões [7.1.4 alturas].flac", mimeType: "audio/flac", size: 64_000_000, folderName: "Arquitetura 7.1.4", title: "Reflexões", artist: "Octo Lab", album: "Arquitetura 7.1.4", trackNumber: 2, duration: 251, artwork: "ui-demo-art-5.png", channels: 4, isAtmos: false, hoursAgo: 5),

            // Estúdio: Sessão em Stems (Coletivo Sul, 2 faixas)
            track(id: "demo-stems-1", name: "01 Pulso [stems].m4a", mimeType: "audio/mp4", size: 54_000_000, folderName: "Sessão em Stems", title: "Pulso", artist: "Coletivo Sul", album: "Sessão em Stems", trackNumber: 1, duration: 210, artwork: "ui-demo-art-6.png", channels: 2, isAtmos: false, hoursAgo: 6),
            track(id: "demo-stems-2", name: "02 Brisa [stems].m4a", mimeType: "audio/mp4", size: 49_000_000, folderName: "Sessão em Stems", title: "Brisa", artist: "Coletivo Sul", album: "Sessão em Stems", trackNumber: 2, duration: 196, artwork: "ui-demo-art-6.png", channels: 2, isAtmos: false, hoursAgo: 7),
        ]
    }
    #endif
}

/// Grava o índice numa fila própria, em ordem. Pedidos seguidos enquanto uma gravação
/// espera viram uma só (vale a lista mais recente).
private final class LibraryIndexWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "octo.library-index", qos: .utility)
    private let lock = NSLock()
    private var pending: (tracks: [DriveItem], url: URL)?

    func save(_ tracks: [DriveItem], to url: URL) {
        lock.lock()
        let alreadyScheduled = pending != nil
        pending = (tracks, url)
        lock.unlock()
        guard !alreadyScheduled else { return }
        queue.async { [self] in
            lock.lock()
            let job = pending
            pending = nil
            lock.unlock()
            guard let job else { return }
            // Sem o índice a biblioteca reabre sem as edições e faixas novas: falha
            // (ex.: disco cheio) precisa ficar registrada, não sumir num `try?`.
            do {
                let data = try JSONEncoder().encode(job.tracks)
                try data.write(to: job.url, options: .atomic)
            } catch {
                Logger.storage.error("Falha ao gravar o índice da biblioteca: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func flush() {
        queue.sync {}
    }
}

private final class DownloadDelegateProxy: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct Handlers {
        let onProgress: (Double) -> Void
        let onFinish: (URL?, URLResponse?, Error?) -> Void
    }

    private let lock = NSLock()
    private var map: [Int: Handlers] = [:]
    private var completedTempFiles: [Int: URL] = [:]
    private var lastReported: [Int: Double] = [:]
    private var onOrphanProgress: ((URLSessionTask, Double) -> Void)?
    private var onOrphanFinish: ((URLSessionTask, URL?, Error?) -> Void)?

    /// Transferências iniciadas numa abertura anterior do app: ninguém daqui espera por elas.
    func setOrphanHandlers(
        onProgress: @escaping (URLSessionTask, Double) -> Void,
        onFinish: @escaping (URLSessionTask, URL?, Error?) -> Void
    ) {
        lock.lock()
        onOrphanProgress = onProgress
        onOrphanFinish = onFinish
        lock.unlock()
    }

    func register(
        taskId: Int,
        onProgress: @escaping (Double) -> Void,
        onFinish: @escaping (URL?, URLResponse?, Error?) -> Void
    ) {
        lock.lock()
        map[taskId] = Handlers(onProgress: onProgress, onFinish: onFinish)
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0.01), 0.99)
        // Este callback chega centenas de vezes por segundo; cada repasse publica uma
        // mudança que redesenha todas as telas da biblioteca. Só repassa a cada 1%.
        lock.lock()
        let id = downloadTask.taskIdentifier
        let previous = lastReported[id] ?? 0
        let shouldReport = fraction - previous >= 0.01
        if shouldReport { lastReported[id] = fraction }
        let handler = shouldReport ? map[id]?.onProgress : nil
        let orphan = shouldReport && map[id] == nil ? onOrphanProgress : nil
        lock.unlock()
        handler?(fraction)
        orphan?(downloadTask, fraction)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let stableTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try? FileManager.default.moveItem(at: location, to: stableTemp)
        lock.lock()
        completedTempFiles[downloadTask.taskIdentifier] = stableTemp
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let handlers = map.removeValue(forKey: task.taskIdentifier)
        let tempFile = completedTempFiles.removeValue(forKey: task.taskIdentifier)
        lastReported.removeValue(forKey: task.taskIdentifier)
        let orphan = handlers == nil ? onOrphanFinish : nil
        lock.unlock()
        handlers?.onFinish(tempFile, task.response, error)
        orphan?(task, tempFile, error)
    }
}

/// Resultado de uma importação, para o aviso no topo da tela.
struct ImportNotice: Identifiable, Equatable {
    enum Kind { case importing, done, already, failed }

    let id = UUID()
    let kind: Kind
    let title: String
    var detail: String? = nil
    /// Faixas que o aviso pode tocar ("Tocar").
    var tracks: [DriveItem] = []
    var artworkFilename: String? = nil

    static func == (a: ImportNotice, b: ImportNotice) -> Bool { a.id == b.id }
}
