# Auditoria do código Swift — dezembro de 2026

Foco: arquitetura, simplicidade, comportamento parecido com o app **Música** do iOS 26 e
as diretrizes da Apple (Swift API Design Guidelines, Human Interface Guidelines, SwiftUI/Observation,
Swift Concurrency). Base: `main` + PRs #4, #6 e #7 já combinados na branch `claude/zealous-clarke-ndtfuk` (~22 mil linhas em `Sources/`).

Prioridades: **P1** = risco real de bug ou dívida que trava a evolução · **P2** = simplificação grande
com ganho claro · **P3** = polimento.

---

## O que já está bom (manter)

- **Observation moderno**: `@Observable` + `@Environment(Tipo.self)` em tudo; nenhum `ObservableObject`,
  `@Published` ou Combine. `@ObservationIgnored` em `currentTime` com um `PlaybackClock` separado e um
  `ChannelMeter` separado é exatamente o que a Apple recomenda para não redesenhar a árvore inteira.
- **Abas do iOS 26 nativas**: `Tab(role: .search)`, `tabViewBottomAccessory` para o mini player,
  `tabBarMinimizeBehavior(.onScrollDown)` e `@Environment(\.tabViewBottomAccessoryPlacement)` para o
  modo recolhido — igual ao Música.
- **Sessão de áudio centralizada** (`AudioSessionCoordinator`) com protocolo injetável e testes;
  não ativa a sessão no `init` (não pausa outros apps ao abrir por App Intent).
- **Proteção contra corrida** com `loadGeneration` em todo `await` do carregamento.
- **Zoom de álbum** com `@Namespace` + `navigationTransition(.zoom)`, App Intents com
  `AppDependencyManager`, TipKit, `@Entry` em `EnvironmentValues`.
- Comentários explicam o *porquê*, como pede o `CLAUDE.md`.

---

## P1 — Arquitetura e correção

### 1. `AudioPlayerManager` é um "objeto-deus" (2.930 linhas)

Ele acumula: fila/aleatório/repetir, carregamento local e streaming do Drive, renovação de token,
watchdog de stall, gapless, timer para dormir, mixer por canal, solo, presets, medidor, A/B espacial,
detecção de Atmos, Now Playing, comandos remotos, sessão salva e ganchos de teste
(`…ForTesting`, ~15 métodos). São ~60 propriedades de estado mutável, muitas com `didSet` que disparam
efeitos colaterais (`queue`/`currentIndex`/`savedMix` → `scheduleGaplessRevalidation`,
`isPlaying` → watchdog/token/medidor). Isso torna qualquer mudança arriscada.

**Proposta** (sem mudar comportamento, um passo por PR):

| Novo tipo | Sai de `AudioPlayerManager` | Tipo |
|---|---|---|
| `PlaybackQueue` | `queue`, `originalQueue`, `currentIndex`, shuffle, repeat, `upNext`, `playNext`, `addToQueue`, `expectedNextIndex` | `struct` puro, 100% testável |
| `NowPlayingController` | `configureRemoteCommands`, `updateNowPlayingInfo`, `NowPlayingCenterHelper` | classe `@MainActor` única para os 3 players |
| `DriveStreamLoader` | `streamingAsset`, token, `cachedDolbyFile`, `reloadStream`, watchdog | `actor` ou classe isolada |
| `ChannelMixer` | `mutedChannels`, `channelGains`, solo, presets, `savedMix`, `muteState` | `@Observable` próprio (a UI do Palco observa só ele) |
| `SessionStore` | `saveSession`/`restoreSession` | `struct` com arquivo em Application Support |

O `AudioPlayerManager` vira um orquestrador fino (~600 linhas) que liga esses pedaços ao `AVQueuePlayer`.
Os ganchos `…ForTesting` passam a ser desnecessários porque cada peça é testada isoladamente.

### 2. Três players coordenados por `NotificationCenter` + `remoteOverride`

Hoje `AudioPlayerManager`, `Surround714Player` e `StemsPlayer` (mais `ComparePlayer`) decidem "quem
toca" trocando notificações (`.mainPlayerWillPlay`, `.surround714WillPlay`, `.stemsWillPlay`) e
setando `mainPlayer.remoteOverride` uns nos outros (38 usos). É estado distribuído: cada player
precisa saber dos outros, e a ordem de entrega das notificações (com `Task { @MainActor }` no meio)
pode reordenar os eventos.

**Proposta**: um único `PlaybackRouter` (`@MainActor @Observable`) dono do *player ativo*:

```swift
@MainActor protocol PlaybackEngine: AnyObject {
    var nowPlaying: NowPlayingSnapshot? { get }   // título, artista, capa, tempo, duração
    func play(); func pause(); func next(); func previous(); func seek(to: TimeInterval)
    func stop()                                     // chamado quando outro motor assume
}

@MainActor @Observable final class PlaybackRouter {
    private(set) var active: (any PlaybackEngine)?
    func activate(_ engine: any PlaybackEngine) {
        guard active !== engine else { return }
        active?.stop(); active = engine
        sessionCoordinator.setActiveOwner(engine) // e o NowPlayingController passa a ler dele
    }
}
```

Com isso somem as três notificações, o `remoteOverride`, o protocolo `RemoteCommandTarget` e o
`ContentView.hasActiveTrack`/`accessory` com três ramos (`isFrontmost`) — o mini player lê
`router.active?.nowPlaying`. Os comandos da tela bloqueada são registrados **uma vez** e vão sempre
para `router.active`, como no Música (um único "Tocando agora").

### 3. Interrupções tratadas por dois caminhos

`Surround714Player` assina `AVAudioSession.interruptionNotification` diretamente
(`Surround714Engine.swift`, `observe()`), enquanto os outros players recebem pelo
`AudioSessionCoordinator`. Dois tratadores para o mesmo evento é fonte clássica de "volta a tocar
sozinho depois da ligação". Fazer `Surround714Player` adotar `AudioSessionLifecycleParticipant` como os
demais (ou, melhor, o item 2).

### 4. Comandos remotos que respondem `.success` antes de agir

Em `configureRemoteCommands`, fora da main thread `runOnMain` dispara um `Task` e devolve `.success`;
`nextTrack`/`previousTrack` sempre devolvem `.success` mesmo sem fila. O MediaRemote usa o status
para decidir se o app continua dono do "Tocando agora". Sugestões:
- Os handlers do `MPRemoteCommandCenter` já são chamados na main thread no iOS atual;
  usar `MainActor.assumeIsolated` direto e devolver o status real
  (`.noActionableNowPlayingItem` quando a fila está vazia).
- Desabilitar `nextTrackCommand`/`previousTrackCommand` (`isEnabled = false`) quando não há próxima/anterior,
  como o Música faz (o botão fica cinza na tela bloqueada).

### 5. Modo de linguagem Swift 5.9

`project.yml` usa `SWIFT_VERSION: "5.9"` e `xcodeVersion: "16.0"` com alvo iOS 26 (que exige Xcode 26).
Há 9 `@unchecked Sendable` e 3 `nonisolated(unsafe)` (`StemsPlayer.player`, `loadTask`,
`pendingAudioMixTask`) que o compilador não está verificando.
- Ativar `SWIFT_VERSION: 6` (ou ao menos `SWIFT_STRICT_CONCURRENCY: complete`) e
  `SWIFT_DEFAULT_ACTOR_ISOLATION: MainActor` (Swift 6.2, "approachable concurrency"): quase todo o app já
  é `@MainActor`, então isso elimina dezenas de anotações e torna explícito o que roda fora dela
  (`nonisolated`/`@concurrent`).
- Revisar cada `nonisolated(unsafe)` do `StemsPlayer`: se é acessado no `deinit`, a solução
  idiomática é `isolated deinit` (Swift 6.2).
- Atualizar `xcodeVersion` para `"26.0"`.

### 6. Dados grandes em `UserDefaults`

A sessão salva (`playerSession.v1`) grava até **1.000 `DriveItem` em JSON** em `UserDefaults`, e há mais
dicionários (versões manuais, presets, faixas ocultas). `UserDefaults` é carregado inteiro na memória no
arranque e a Apple o recomenda só para preferências pequenas. Mover sessão e presets para arquivos em
`Application Support` (o app já faz isso com o índice da biblioteca via `LibraryIndexWriter`). Melhor ainda:
salvar só os **ids** da fila e reidratar a partir da biblioteca.

### 7. Pequenos bugs/inconsistências encontrados

- `AudioPlayerManager.init` chama `lifecycle.register(self)` **duas vezes** (linhas 252 e 268). Inofensivo
  hoje porque `register` deduplica, mas é ruído.
- `try?` aparece 157 vezes, inclusive em gravações importantes (`LibraryIndexWriter`, capas em
  `OfflineManager`, `LinkedFolders`). Falha de disco cheio vira perda silenciosa. Usar `do/catch` com
  `Logger` (os) nos caminhos de escrita; não há nenhum `Logger` no projeto hoje.
- `toggleShuffle()` reescreve `queue = [current] + resto`, apagando o histórico: depois de ligar o
  aleatório, "Anterior" não volta para a música que tocou antes. No Música, o histórico é separado da fila.

---

## P2 — Ficar mais parecido com o app Música (e com menos código)

### 8. Player de tela cheia: manter a abertura própria (decisão já tomada)

A camada própria em `PlayerPresentation.swift` (+ `ContentView`) é **intencional** e foi validada no
aparelho depois de testar o caminho nativo (`fullScreenCover` + `navigationTransition(.zoom)`) duas vezes
(commits `bffb89b` e `69f032d`, 20–21/12/2026). O zoom do sistema tinha dois problemas que o afastam do Música:
- ignora toques até a mola parar: logo depois de abrir, puxar a capa para baixo não fechava;
- faz *zoom out* da tela de trás, coisa que o Música não faz.

**Não trocar.** Só reavaliar se uma versão futura do iOS mudar esse comportamento do zoom. Melhorias
pequenas possíveis dentro da solução atual: respeitar Reduzir Movimento
(`@Environment(\.accessibilityReduceMotion)` → transição em fade) e trocar o `GeometryReader` duplo
por `onGeometryChange` para ler as áreas seguras.

### 9. Estrutura de abas

- **Ajustes como aba** não existe no Música (fica num botão de perfil/engrenagem na barra de navegação
  da Biblioteca). Sugestão: abas `Biblioteca · Estúdio · Fontes · Buscar` e Ajustes num
  `ToolbarItem` da Biblioteca abrindo `.sheet`.
- As tags são inteiros mágicos fora de ordem (`0, 3, 2, 1, 4`) e `PendingTab` em `@AppStorage` como `Int`.
  Trocar por `enum AppTab: String, Hashable { case library, studio, sources, search }` e usar
  `@SceneStorage` para lembrar a aba (estado de cena, não preferência global).
- `.preferredColorScheme(selectedTab == 3 ? .dark : nil)` muda a aparência da **janela inteira** ao
  trocar de aba. O Música não faz isso; se o Estúdio precisa ser escuro, aplicar
  `.environment(\.colorScheme, .dark)` + fundo escuro só dentro da aba.

### 10. Now Playing e comandos da tela bloqueada incompletos

Comparado ao Música:
- Faltam `changeShuffleModeCommand` e `changeRepeatModeCommand` (o app tem aleatório e repetir,
  mas a tela bloqueada/CarPlay/Apple Watch não os controlam).
- Faltam no `nowPlayingInfo`: `MPNowPlayingInfoPropertyMediaType = .audio`,
  `MPNowPlayingInfoPropertyPlaybackQueueIndex`/`QueueCount`, `MPNowPlayingInfoPropertyDefaultPlaybackRate`.
- Recriar o `MPMediaItemArtwork` a cada `publish` (inclusive a cada seek) é desnecessário: guardar o
  artwork da faixa atual e só trocar quando a faixa muda.

### 11. "Tocar a seguir" × "Continuar tocando"

No Música a fila tem duas partes: o que o usuário pediu ("Tocar a seguir"/"Tocar por último") e o que
continua do álbum/lista. Aqui tudo vai para o mesmo `queue` e o aleatório embaralha o que o usuário
enfileirou. Com o `PlaybackQueue` do item 1 isso vira `userQueue + contextQueue + history`, e a
`QueueView` pode mostrar as seções como o app nativo.

### 12. Views muito grandes

`OfflineLibraryView.swift` (1.686), `MetadataEditView.swift` (921), `NowPlayingView.swift` (823),
`DriveBrowserView.swift` (687). A `OfflineLibraryView` serve de raiz **e** de destino de si mesma
(`OfflineLibraryView(fixedMode:)`) com 5 enums de ordenação e muitos `@State`/`@AppStorage`.
Sugestão: uma view por tela, como no Música — `LibraryHomeView` (lista Artistas/Álbuns/Músicas + "Adicionados
recentemente"), `AlbumsGridView`, `ArtistsListView`, `SongsListView`, `AlbumDetailView`, `ArtistDetailView`
— cada uma com o próprio `.toolbar { Menu { Picker("Ordenar por") } }`. Usar `NavigationLink(value:)` +
`navigationDestination(for:)` em vez de `NavigationLink { destino }` (hoje 14 + 6 usos contra 2), para
navegação por estado e deep links (App Intents → abrir álbum).

### 13. Medidor por `Timer` no modelo

`AudioPlayerManager` mantém um `Timer` de 15 Hz com contagem de clientes (`beginMetering`/`endMetering`)
para o Palco. O jeito SwiftUI é a própria view puxar o nível com `TimelineView(.animation(minimumInterval: 1/15))`
lendo `muteState.readLevels`, que para sozinho quando a view sai da tela e em segundo plano — remove
`meterTimer`, `meteringClients`, `syncMeterTimer` e parte do `PlaybackLifecycleClient`.

---

## P3 — Polimento e diretrizes

- **Nomes** (Swift API Design Guidelines): `DriveItem` representa também faixas locais importadas;
  `Track` (com `source: .drive/.local`) seria mais claro. `AudioPlayerManager` → `MusicPlayer`
  ("Manager" não diz nada). Métodos como `handleExternalTogglePlayPause` podem virar parâmetros
  (`togglePlayPause(origin:)`) ou desaparecer com o item 2.
- **Tipografia**: 17 `font(.system(size:))` fixos ignoram o Tamanho do Texto; preferir estilos
  (`.title3`, `.caption`) ou `@ScaledMetric`.
- **Feedback tátil**: não há `sensoryFeedback`; o Música dá toque leve em curtir, adicionar à fila e no
  fim do arrasto da barra de tempo. `.sensoryFeedback(.impact(weight: .light), trigger:)` resolve.
- **Logs**: nenhum `Logger`. Um `Logger(subsystem: "com.mixandmaster.octo", category: "playback")`
  por área ajuda a diagnosticar no Console sem Xcode (o caso deste projeto, que usa sideload).
- **Testes**: há bons testes de ciclo de vida; faltam testes de fila (shuffle/repeat/anterior), que ficam
  triviais com `PlaybackQueue` como `struct`. Considerar migrar para Swift Testing (`@Test`, `#expect`).
- **Strings**: texto em português direto no código está ok para um app só pt-BR, mas um
  `Localizable.xcstrings` (String Catalog) é o padrão atual e deixa o idioma do sistema consistente.

---

## Andamento

- **Feito**: `register` duplicado removido (7); próxima/anterior da tela bloqueada devolvem o status real (4);
  gravação do índice da biblioteca e das pastas vinculadas com `do/catch` + `Logger.storage` (7).
- **Feito — divisão do `AudioPlayerManager` (1)**: `PlaybackQueue` (fila, aleatório, repetir),
  `ChannelMix` (mudo, solo, volume, predefinições), `PlaybackSessionStore` (sessão salva) e
  `DriveStreamSource` (streaming do Drive). Falta: recuperação de streaming (watchdog, token, recarga).
- **Feito — sessão salva fora do `UserDefaults` (6)**: a fila vai para `Application Support/PlaybackQueue.json`,
  só quando muda e fora da thread da tela; no `UserDefaults` fica só a posição. Falta: presets, versões
  manuais e faixas ocultas.
- **Feito — chefe de reprodução (2) e tela bloqueada (10)**: `PlaybackRouter` decide qual player tem a
  vez; as notificações `.mainPlayerWillPlay`/`.surround714WillPlay`/`.stemsWillPlay` saíram. Comandos
  registrados uma vez só; próxima fica cinza sem próxima faixa; aleatório e repetir na tela bloqueada;
  tipo de mídia e posição na fila no "Tocando agora". Falta: interrupções do 7.1.4 pelo coordenador (3).
- **Adiado para a `PlaybackQueue` (1/11)**: histórico ao ligar o aleatório. Com a fila num array só, manter o
  histórico obriga a embaralhar só o que falta ou a duplicar faixas; com um histórico separado fica simples.

## Ordem sugerida

1. Itens 7 e 4 (correções pequenas, sem risco).
2. Item 1 começando por `PlaybackQueue` + testes (aproveita para corrigir o histórico do aleatório, 11).
3. Item 2 (`PlaybackRouter`) junto com 3 e 10 — um só "Tocando agora" para os quatro motores.
4. Item 9 (abas).
5. Item 5 (Swift 6) quando os tipos acima já estiverem isolados — fica muito mais barato.
6. Itens 6, 12, 13 e P3 conforme houver tempo.
