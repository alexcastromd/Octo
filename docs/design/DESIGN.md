# Design System — Octo

> Gerado automaticamente por `tools/extract-design.py`. Não edite manualmente; rode o script após alterar cores, estilos ou telas.

- **Alvo mínimo:** iOS 26.0 (APIs nativas como Liquid Glass sem checagem de versão)
- **Versão:** 1.4.0 (build 7)
- **Gerado em:** `2026-12-27T12:37:29+00:00`

## 1. Identidade visual e temas

- **Biblioteca / Estúdio / Fontes / Buscar:** seguem a aparência do sistema (Light/Dark), com destaque neutro (preto no claro, branco no escuro). Ajustes abre pela engrenagem da Biblioteca.
- **Estúdio:** mesmos componentes da Biblioteca; o que diferencia é o título em letra monoespaçada (`StudioTheme.titleFont`).
- **Players em tela cheia:** os modos *Capa desfocada* e *Cor do álbum* forçam modo escuro (`octoDarkPlayer`); apenas o modo *Simples* acompanha o sistema.

## 2. Cores

### AccentColor (Assets.xcassets)

| Aparência | Hex | RGB | Alpha |
|---|---|---|---|
| Claro | `#1C1C1C` | `rgb(28, 28, 28)` | `1.0` |
| Escuro | `#FFFFFF` | `rgb(255, 255, 255)` | `1.0` |

### StudioTheme (`Sources/Views/StudioTheme.swift`)

| Token | Valor | Descrição |
|---|---|---|

### Paleta de destaque (`AppAccent` em `Sources/Views/AppAppearance.swift`)

Opções disponíveis: .
Cor personalizada padrão: `—`.

## 3. Materiais, Liquid Glass e fundos dinâmicos

### Helpers de Liquid Glass (`Sources/Views/OctoStyle.swift`)

| Helper | Uso |
|---|---|
| `octoGlass` (L7) | Vidro do sistema (Liquid Glass). |
| `octoGlass` (L13) | Vidro que pode ser desligado sem trocar a view de lugar (evita a animação de entrada do |
| `OctoGlassContainer` (L19) | Agrupa elementos de vidro vizinhos: as bordas se fundem e a troca de estado anima. |

### Fundos do player e extração de cor da capa

- **Estilos (`PlayerBackgroundStyle`):** .
- **`ArtworkBlurBackground`** (`Sources/Views/ArtworkTint.swift:L238`): Fundo dos players: a capa ampliada e desfocada sobre o tom base da capa.

## 4. Navegação

| Ordem | Aba | SF Symbol | View raiz | Modo / Papel |
|---|---|---|---|---|
| 1 | Biblioteca | `square.stack.fill` | `OfflineLibraryView` | Sistema |
| 2 | Estúdio | `guitars.fill` | `Surround714View` | Sistema |
| 3 | Fontes | `icloud` | `DriveBrowserView` | Sistema |
| 4 | Buscar | `magnifyingglass` | `LibrarySearchView` | `role: .search` |

- **Mini player (acessório inferior):** `PlayerTabAccessoryModifier` (.tabBarMinimizeBehavior(.onScrollDown)) — `Surround714MiniBar`, `StemsMiniBar`, `MiniPlayerBar`.

## 5. Tipografia (`.font(...)` mais frequentes)

| Estilo | Ocorrências |
|---|---|
| `.caption` | 72 |
| `.title3` | 29 |
| `.footnote` | 26 |
| `.subheadline` | 20 |
| `.subheadline.weight(.semibold)` | 16 |
| `.caption.weight(.semibold)` | 14 |
| `.headline` | 13 |
| `.body.weight(.medium)` | 11 |
| `.caption2.weight(.bold)` | 8 |
| `.caption2` | 7 |
| `.body.weight(isCurrent ? .semibold : .regular)` | 7 |
| `.title2.weight(.bold)` | 6 |
| `.caption.weight(.medium)` | 6 |
| `.body.weight(.semibold)` | 5 |
| `.caption2.weight(.semibold)` | 5 |
| `.caption.monospacedDigit()` | 4 |
| `.title2` | 4 |
| `.title3.weight(.bold)` | 4 |
| `.body` | 3 |
| `.footnote.weight(.semibold)` | 3 |
| `.body.monospacedDigit()` | 3 |
| `.title` | 2 |
| `.subheadline.monospacedDigit()` | 2 |
| `.subheadline.weight(.bold)` | 2 |
| `.footnote.monospaced()` | 2 |

Total de padrões de fonte distintos: **62**. SF Symbols únicos encontrados: **135** (lista completa em `tokens.json`).

## 6. Componentes e telas SwiftUI

| Componente | Tipo | Arquivo | Descrição |
|---|---|---|---|
| `AlbumPageBackground` | View | `Sources/Views/AlbumPageBackdrop.swift:93` | View à parte para só ela ser refeita ao rolar. |
| `AlbumHeaderCover` | View | `Sources/Views/AlbumPageBackdrop.swift:183` | Capa no cabeçalho do álbum. Com a capa até a borda, ela é desenhada no fundo e aqui fica só o lugar. |
| `AlbumEdgeCoverSpace` | View | `Sources/Views/AlbumPageBackdrop.swift:211` | — |
| `AlbumPageBackgroundModifier` | ViewModifier | `Sources/Views/AlbumPageBackdrop.swift:226` | — |
| `AlbumHeaderActions` | View | `Sources/Views/AlbumSharedComponents.swift:7` | Botões do cabeçalho do álbum (Biblioteca e Estúdio): voltar, tocar, aleatório e, se houver, "Mais". |
| `BatchBarLabel` | View | `Sources/Views/AlbumSharedComponents.swift:54` | Conteúdo dos botões da barra de seleção (ícone e nome embaixo), na Biblioteca e no Estúdio. |
| `ArtworkFormatBadge` | View | `Sources/Views/AlbumSharedComponents.swift:128` | Selo de formato sobre a capa nas grades da Biblioteca e do Estúdio. |
| `SettingsIcon` | View | `Sources/Views/AppAppearance.swift:6` | Ícone em quadrado colorido arredondado, como nas linhas do app Ajustes. |
| `SettingsRow` | View | `Sources/Views/AppAppearance.swift:20` | Linha "ícone + título", com valor opcional à direita. |
| `ArtworkSearchView` | View | `Sources/Views/ArtworkSearchView.swift:5` | "Buscar capa na internet": grade com as capas encontradas no iTunes e no Deezer. |
| `ArtworkBlurBackground` | View | `Sources/Views/ArtworkTint.swift:238` | Fundo dos players: a capa ampliada e desfocada sobre o tom base da capa. |
| `ArtworkView` | View | `Sources/Views/ArtworkView.swift:4` | — |
| `CompareFlowView` | View | `Sources/Views/CompareView.swift:4` | "Comparar com…": escolhe a segunda versão e abre o A/B. Uma folha só, com navegação. |
| `CompareTrackRow` | View | `Sources/Views/CompareView.swift:112` | — |
| `CompareView` | View | `Sources/Views/CompareView.swift:130` | A/B entre duas versões: as duas tocam juntas e a troca é no mesmo ponto. |
| `ContentView` | View | `Sources/Views/ContentView.swift:4` | — |
| `MiniPlayerPlacementReader` | ViewModifier | `Sources/Views/ContentView.swift:226` | Avisa se o mini player está recolhido. Só views dentro do acessório recebem essa informação. |
| `PlayerAccessoryBar` | View | `Sources/Views/ContentView.swift:237` | Layout compartilhado dos três mini players no acessório da barra de abas do iOS 26. |
| `Surround714MiniBar` | View | `Sources/Views/ContentView.swift:320` | Mini player da área 7.1.4 (mesmo visual do principal). |
| `StemsMiniBar` | View | `Sources/Views/ContentView.swift:344` | Mini player das músicas em stems (mesmo visual do principal). |
| `MiniPlayerBar` | View | `Sources/Views/ContentView.swift:369` | — |
| `PlayerTabAccessoryModifier` | ViewModifier | `Sources/Views/ContentView.swift:404` | Compatibilidade iOS 26.0 / 26.1 para ocultar o acessório inferior quando não há faixa ativa. |
| `DriveBackupView` | View | `Sources/Views/DriveBackupView.swift:4` | Backup no Drive: as músicas do iPhone que ainda não têm cópia lá, por álbum, para enviar aos poucos. |
| `DriveBrowserView` | View | `Sources/Views/DriveBrowserView.swift:8` | Aba Fontes. Cada pasta do Drive é uma tela empurrada de verdade no `NavigationStack`: |
| `DriveFolderView` | View | `Sources/Views/DriveBrowserView.swift:26` | Uma pasta do Drive, ou a raiz da aba: as fontes e os atalhos para o Drive. |
| `DriveTrackRow` | View | `Sources/Views/DriveBrowserView.swift:598` | Linha de uma faixa do Drive: toca ao tocar, com o estado do download e o botão de baixar. |
| `DriveErrorSection` | View | `Sources/Views/DriveBrowserView.swift:743` | Aviso de falha ao ler o Drive, com o botão de reconectar quando o problema é a sessão. |
| `DriveDownloadSummaryView` | View | `Sources/Views/DriveBrowserView.swift:780` | Resumo de uma pasta: quantas já estão no iPhone e o botão para baixar só as que faltam. |
| `DriveDownloadActions` | View | `Sources/Views/DriveBrowserView.swift:839` | Botão de baixar ou de cancelar. Observa o progresso separado do resto, para o resumo da |
| `DriveTrackDownloadBadge` | View | `Sources/Views/DriveBrowserView.swift:877` | Onde está a música: no iPhone, só no Drive, com versão nova ou talvez repetida. |
| `DriveTrackDownloadControl` | View | `Sources/Views/DriveBrowserView.swift:907` | Anel de progresso com botão de cancelar, selo de concluído ou botão de baixar. |
| `DriveFileInfoSheet` | View | `Sources/Views/DriveFileInfoView.swift:4` | "Informações" de um arquivo ou pasta do Drive: datas, dono, pasta e a comparação com o iPhone. |
| `DriveFileInfoView` | View | `Sources/Views/DriveFileInfoView.swift:20` | — |
| `DriveSongsView` | View | `Sources/Views/DriveSongsView.swift:5` | "Músicas do Drive" (aba Fontes): as faixas das pastas fixadas numa lista só, para ver o que |
| `DriveSortMenu` | View | `Sources/Views/DriveSongsView.swift:147` | Ordem das listas do Drive, na barra de cima. |
| `DriveUploadsView` | View | `Sources/Views/DriveUploadsView.swift:4` | Fila de envio para o Google Drive, aberta em Fontes. |
| `DriveUploadRow` | View | `Sources/Views/DriveUploadsView.swift:86` | — |
| `DriveUploadsLinkLabel` | View | `Sources/Views/DriveUploadsView.swift:154` | Linha "Envios para o Drive" em Fontes, com quantas faltam. |
| `DriveUploadPrompt` | ViewModifier | `Sources/Views/DriveUploadsView.swift:179` | Confirmação antes de enviar; pede a permissão do Google na primeira vez. |
| `SelectVersionMenu` | View | `Sources/Views/ExtractAlbumView.swift:5` | Marca de uma vez as músicas de uma versão ("v12 · 14 músicas"), para extrair ou editar juntas. |
| `ExtractAlbumView` | View | `Sources/Views/ExtractAlbumView.swift:27` | "Extrair para novo álbum": as músicas escolhidas viram outro álbum, igual ao de origem (artista, |
| `ImportNoticeBanner` | View | `Sources/Views/ImportNoticeBanner.swift:6` | Aviso no topo depois de abrir uma música no Octo (Compartilhar, AirDrop, Arquivos, "+"): |
| `LibraryCleanupView` | View | `Sources/Views/LibraryCleanupView.swift:18` | "Buscar e apagar": todos os arquivos do iPhone, com busca, para marcar vários e apagar juntos. |
| `DeleteCodeSheet` | View | `Sources/Views/LibraryCleanupView.swift:174` | Mostra o que vai ser apagado e só libera o botão com o código certo. Na primeira vez, cria o código. |
| `DeleteWithCodeModifier` | ViewModifier | `Sources/Views/LibraryCleanupView.swift:275` | — |
| `DeleteCopiesButton` | View | `Sources/Views/LibraryCleanupView.swift:301` | Botão de apagar com a regra do app inteiro: uma música pede só confirmação; várias pedem o código |
| `LibraryTrackRow` | View | `Sources/Views/LibraryExtraViews.swift:4` | Linha simples de faixa (capa, título, subtítulo e selo de canais). |
| `LibrarySearchView` | View | `Sources/Views/LibraryExtraViews.swift:44` | Aba de busca (no iOS 26 vira a lupa de vidro ao lado da barra de abas). |
| `LibraryOrganizerView` | View | `Sources/Views/LibraryOrganizerView.swift:4` | "Organizar biblioteca": buscar e apagar vários arquivos, músicas repetidas e metades de pares 7.1.4 sem o outro arquivo. |
| `LinkedFoldersSection` | View | `Sources/Views/LinkedFoldersView.swift:5` | Seção da aba Fontes: pastas do iCloud Drive (ou de outro app do Arquivos) vinculadas. |
| `LinkedFolderBrowserView` | View | `Sources/Views/LinkedFoldersView.swift:98` | Conteúdo de uma pasta vinculada: subpastas, faixas (com o que já foi importado) e |
| `LivingBackground` | View | `Sources/Views/LivingBackground.swift:121` | Luzes com as cores da capa que se movem com a música, por cima do fundo desfocado do player. |
| `MarqueeText` | View | `Sources/Views/MarqueeText.swift:5` | Texto de uma linha que desliza quando não cabe, como o título no app Música: espera um pouco, |
| `MarqueeTrack` | View | `Sources/Views/MarqueeText.swift:53` | — |
| `TrackEditView` | View | `Sources/Views/MetadataEditView.swift:12` | Editar uma faixa: nome, artista, álbum, número e capa. |
| `AlbumEditView` | View | `Sources/Views/MetadataEditView.swift:120` | Editar um álbum inteiro: nome, artista do álbum, artista das faixas e capa. |
| `BatchEditView` | View | `Sources/Views/MetadataEditView.swift:237` | Editar várias faixas juntas (ex.: as "Sem informações" ou as escolhidas num álbum): |
| `MoveToAlbumView` | View | `Sources/Views/MetadataEditView.swift:376` | Mudar faixas de álbum: para um álbum que já existe ou para um novo. |
| `EditorScaffold` | View | `Sources/Views/MetadataEditView.swift:505` | Moldura comum das telas de edição: fundo com a cor da capa, Cancelar e Salvar. |
| `EditorHeader` | View | `Sources/Views/MetadataEditView.swift:581` | Capa grande, botões para trocar e prévia ao vivo do nome e do artista. |
| `FieldRow` | View | `Sources/Views/MetadataEditView.swift:713` | Campo com ícone e rótulo em cima do valor. |
| `FieldIcon` | View | `Sources/Views/MetadataEditView.swift:757` | — |
| `NumberPairRow` | View | `Sources/Views/MetadataEditView.swift:770` | Nº da faixa e disco lado a lado, com − e +. |
| `NumberField` | View | `Sources/Views/MetadataEditView.swift:785` | — |
| `AlbumSuggestionMenu` | View | `Sources/Views/MetadataEditView.swift:821` | Atalho: preencher com um álbum que já existe. |
| `FileInfoRows` | View | `Sources/Views/MetadataEditView.swift:844` | O que o arquivo é (só leitura): formato, canais, duração, tamanho e onde está. |
| `ChannelChip` | View | `Sources/Views/MetadataEditView.swift:868` | — |
| `ArtworkStack` | View | `Sources/Views/MetadataEditView.swift:883` | Até três capas empilhadas (prévia das faixas escolhidas). |
| `RestoreButton` | View | `Sources/Views/MetadataEditView.swift:899` | — |
| `MixerView` | View | `Sources/Views/MixerView.swift:9` | Mixer de canais, aberto como gaveta (sheet) por cima do player: o Palco continua visível |
| `MixerBoostPicker` | View | `Sources/Views/MixerView.swift:154` | Reforço de volume em botões lado a lado, com o visual do seletor do sistema. |
| `MixerSheetBackground` | View | `Sources/Views/MixerView.swift:229` | Fundo da gaveta: o mesmo do player, um pouco mais escuro. Com o vidro do sistema a cor pulava |
| `MixerPresetChips` | View | `Sources/Views/MixerView.swift:246` | Predefinições em botões no topo do Mixer: um toque aplica. O "…" guarda restaurar, salvar e apagar. |
| `StageResetButton` | View | `Sources/Views/MixerView.swift:357` | Restaura todos os canais, ao lado das Predefinições. Só ícone, e só quando há o que restaurar: |
| `ChannelPresetButton` | View | `Sources/Views/MixerView.swift:379` | Botão "Predefinições" no padrão de menu da Apple: mostra o estado atual (predefinição, |
| `MixerChannelStrip` | View | `Sources/Views/MixerView.swift:483` | Um canal do Mixer: nome, controle em pé com o medidor dentro, volume em dB, M (mudo) e S (solo). |
| `MixerLevelBar` | View | `Sources/Views/MixerView.swift:665` | O som que sai de um canal, já com volume e reforço, na mesma escala em dB do controle e de |
| `NowPlayingView` | View | `Sources/Views/NowPlayingView.swift:5` | — |
| `ListeningModeBadge` | View | `Sources/Views/NowPlayingView.swift:297` | Selo do modo de escuta ("Áudio Espacial 7.1"): vidro discreto, monocromático. |
| `SleekScrubBar` | View | `Sources/Views/NowPlayingView.swift:308` | — |
| `AudioSignalInspectorSheet` | View | `Sources/Views/NowPlayingView.swift:401` | "Sinal de áudio": o que você está ouvindo, em linguagem simples primeiro, e o técnico |
| `SignalHero` | View | `Sources/Views/NowPlayingView.swift:607` | O que está tocando agora, em uma palavra grande e uma frase (topo do "Sinal de áudio"). |
| `SpatialModePicker` | View | `Sources/Views/NowPlayingView.swift:723` | Alterna entre Áudio Espacial e estéreo na faixa atual. Só ícones: mostra as duas opções e qual |
| `OctoGlassContainer` | View | `Sources/Views/OctoStyle.swift:19` | Agrupa elementos de vidro vizinhos: as bordas se fundem e a troca de estado anima. |
| `ChannelStageView` | View | `Sources/Views/OctoStyle.swift:53` | — |
| `ChannelStageBackdropView` | View | `Sources/Views/OctoStyle.swift:205` | Fundo estático do palco (anéis de referência e marcador do ouvinte). |
| `ChannelStageNodesView` | View | `Sources/Views/OctoStyle.swift:246` | Camada de nós do palco com layout pré-calculado, animações, gestos e acessibilidade. |
| `LiveChannelStageNodesView` | View | `Sources/Views/OctoStyle.swift:326` | Subview isolada que observa `meter.levels` (15x/s), mantendo o fundo estático e o |
| `LiveChannelStage` | View | `Sources/Views/OctoStyle.swift:352` | Palco ligado ao medidor. Só a subview de nós observa os níveis (15x/s); |
| `OfflineLibraryView` | View | `Sources/Views/OfflineLibraryView.swift:4` | — |
| `TwinLabelText` | View | `Sources/Views/OfflineLibraryView.swift:964` | O que diferencia esta faixa de outra com as mesmas tags. Ícone junto do texto: o `Label` dentro de |
| `AlbumDetailView` | View | `Sources/Views/OfflineLibraryView.swift:987` | — |
| `ArtistDetailView` | View | `Sources/Views/OfflineLibraryView.swift:1401` | — |
| `WiFiUploadSheet` | View | `Sources/Views/OfflineLibraryView.swift:1492` | — |
| `ConfirmDeleteTrack` | ViewModifier | `Sources/Views/OfflineLibraryView.swift:1607` | — |
| `TrackActionSheets` | ViewModifier | `Sources/Views/OfflineLibraryView.swift:1673` | — |
| `TrackContextMenu` | View | `Sources/Views/OfflineLibraryView.swift:1708` | Menu de contexto compartilhado pelas faixas da biblioteca. |
| `HiddenTracksView` | View | `Sources/Views/OfflineLibraryView.swift:1761` | Músicas ocultas: continuam no iPhone, só não aparecem na Biblioteca. |
| `PlayerProgressSection` | View | `Sources/Views/PlayerChrome.swift:5` | Barra de progresso compartilhada pelos players em tela cheia. |
| `PlayerTransportControls` | View | `Sources/Views/PlayerChrome.swift:45` | Linha de transporte compartilhada pelos players em tela cheia (anterior, play/pausa, próxima). |
| `StudioPanelBar` | View | `Sources/Views/PlayerChrome.swift:123` | Barra de vidro de baixo dos players em tela cheia: saída (AirPlay) à esquerda e o seletor |
| `PlayerGrabber` | View | `Sources/Views/PlayerChrome.swift:206` | Grabber do topo dos players de tela cheia (como no app Música). Fechar é puxar para baixo ou tocar nele. |
| `PlayerFormatBadge` | View | `Sources/Views/PlayerFormatBadge.swift:5` | Selo do formato embaixo do título nos players ("7.1.4 · 12 canais", "Stems"). |
| `GlassBadgeLabel` | View | `Sources/Views/PlayerFormatBadge.swift:17` | Conteúdo dos selos de vidro: ícone, título e um detalhe mais apagado. |
| `StageEditsNotice` | View | `Sources/Views/PlayerFormatBadge.swift:54` | Aviso na Capa de que o Palco está alterado. O mixer continua valendo nas próximas músicas, e sem |
| `PlayerLayerFade` | ViewModifier | `Sources/Views/PlayerMorph.swift:41` | Aplica a opacidade de uma camada. É um modificador à parte para que só ele seja recalculado |
| `PlayerMorphEffect` | ViewModifier | `Sources/Views/PlayerMorph.swift:51` | Animável: a mola mexe só em três números, e todo o resto deriva deles a cada quadro. |
| `ExpandingPlayerOverlay` | View | `Sources/Views/PlayerPresentation.swift:43` | Camada do player aberto. `progress` vai de 0 (exatamente sobre o mini player) a 1 (tela cheia). |
| `PlaylistSongPicker` | View | `Sources/Views/PlaylistSongPicker.swift:4` | Escolhe o que entra na playlist: por álbum, por artista ou música por música. |
| `PickerAlbumPage` | View | `Sources/Views/PlaylistSongPicker.swift:256` | Músicas de um álbum, na ordem do disco. |
| `PickerArtistPage` | View | `Sources/Views/PlaylistSongPicker.swift:282` | Tudo de um artista, separado por álbum. |
| `PickerCheck` | View | `Sources/Views/PlaylistSongPicker.swift:326` | — |
| `PickerSongRow` | View | `Sources/Views/PlaylistSongPicker.swift:344` | — |
| `PickerAlbumRow` | View | `Sources/Views/PlaylistSongPicker.swift:366` | O círculo marca o álbum inteiro; o resto da linha abre as músicas dele. |
| `PickerSectionHeader` | View | `Sources/Views/PlaylistSongPicker.swift:413` | — |
| `AddToPlaylistButton` | View | `Sources/Views/PlaylistViews.swift:12` | "Adicionar à playlist…" dos menus de música e de álbum. |
| `WidgetToggle` | View | `Sources/Views/PlaylistViews.swift:28` | Escolhe quais playlists viram botão no widget (tela de início e CarPlay). |
| `PlaylistCover` | View | `Sources/Views/PlaylistViews.swift:43` | Capa da playlist: quatro capas diferentes em mosaico ou, com menos que isso, a primeira. |
| `PlaylistRow` | View | `Sources/Views/PlaylistViews.swift:82` | — |
| `PlaylistShareLink` | View | `Sources/Views/PlaylistViews.swift:129` | — |
| `PlaylistsView` | View | `Sources/Views/PlaylistViews.swift:142` | — |
| `PlaylistImportView` | View | `Sources/Views/PlaylistViews.swift:372` | Conferência antes de importar: o que entra, o que não foi achado e o que já existe. |
| `PlaylistDetailView` | View | `Sources/Views/PlaylistViews.swift:456` | — |
| `AddToPlaylistView` | View | `Sources/Views/PlaylistViews.swift:701` | Escolher em qual playlist pôr as músicas, ou criar uma na hora. |
| `QueueView` | View | `Sources/Views/QueueView.swift:5` | Fila de reprodução: faixa atual, "A seguir" com arrastar para reordenar, |
| `QueueRow` | View | `Sources/Views/QueueView.swift:133` | — |
| `QueueContextMenu` | View | `Sources/Views/QueueView.swift:181` | Itens "Tocar a seguir" / "Adicionar à fila" para menus de contexto. |
| `SettingsView` | View | `Sources/Views/SettingsView.swift:6` | Ajustes no jeito do app Ajustes do iOS: linhas curtas com ícone colorido e o que é |
| `GoogleDriveSettingsView` | View | `Sources/Views/SettingsView.swift:158` | — |
| `StorageSettingsView` | View | `Sources/Views/SettingsView.swift:216` | — |
| `LibraryExportView` | View | `Sources/Views/SettingsView.swift:259` | — |
| `AudioDiagnosticsView` | View | `Sources/Views/SettingsView.swift:342` | — |
| `SleepTimerMenu` | View | `Sources/Views/SleepTimerViews.swift:4` | Botão do timer para dormir. O timer é um só para o app: vale para o player que estiver tocando. |
| `PlayerModeIcon` | View | `Sources/Views/SleepTimerViews.swift:37` | Ícone de aleatório, repetir e timer: com o círculo atrás quando está ligado. |
| `SleepTimerNotice` | View | `Sources/Views/SleepTimerViews.swift:53` | "Para em 12:30", embaixo do selo do formato. |
| `VersionGroupRow` | View | `Sources/Views/SongVersionsView.swift:4` | Uma música na lista de Minhas versões: quantas versões tem e em quais formatos. |
| `VersionsListView` | View | `Sources/Views/SongVersionsView.swift:41` | Músicas com mais de uma versão na Biblioteca e no Estúdio. |
| `VersionDetailView` | View | `Sources/Views/SongVersionsView.swift:106` | Todas as versões de uma música. Tocar numa linha toca aquela versão. |
| `VersionsMenuButton` | View | `Sources/Views/SongVersionsView.swift:270` | No menu de uma música: mostra as versões dela ou, se não tem outras, deixa juntar. |
| `VersionsSheet` | View | `Sources/Views/SongVersionsView.swift:289` | As versões de uma música numa folha, abertas pelo menu dela. |
| `VersionGroupComposerView` | View | `Sources/Views/SongVersionsView.swift:309` | Junta faixas como versões da mesma música (ou adiciona a uma que já existe). |
| `StudioShelf` | View | `Sources/Views/StudioShelf.swift:5` | Prateleira do Estúdio: a capa de um lado e as músicas do álbum do outro. No Estúdio se escolhe uma |
| `StudioShelfTrack` | View | `Sources/Views/StudioShelf.swift:83` | Uma música da prateleira: o nome e, só quando você mexeu nela, o que mudou ("Sem voz"). |
| `StudioBadge` | View | `Sources/Views/StudioTheme.swift:10` | Selo do que o arquivo do Estúdio é (`7.1.4` ou `Stems`), no desenho do selo de canais da Biblioteca. |
| `StudioAlbumDetailView` | View | `Sources/Views/StudioTheme.swift:43` | Tela de álbum compartilhada do Estúdio (7.1.4 e stems), pintada com a cor da capa como na Biblioteca. |
| `StudioTrackRow` | View | `Sources/Views/StudioTheme.swift:316` | Linha de uma música do Estúdio (lista "Faixas" e Buscar): artista, duração e o que mudou na mistura. |
| `StudioTrackMenu` | View | `Sources/Views/StudioTheme.swift:354` | Segurar uma música no Estúdio: as ações da Biblioteca que valem para stems. Comparar e |
| `StudioDeleteButton` | View | `Sources/Views/StudioTheme.swift:383` | "Apagar" no fim do menu; quem usa pede a confirmação. |
| `Surround714View` | View | `Sources/Views/Surround714View.swift:6` | Aba "Estúdio": músicas em stems ("[stems]"), uma faixa por instrumento, para ir tirando instrumentos. |
| `Surround714PlayerView` | View | `Sources/Views/Surround714View.swift:292` | Player of the 7.1.4 area: artwork, Palco with the 12 speakers, progress and controls. |
| `TrackDetailsView` | View | `Sources/Views/TrackDetailsView.swift:8` | Tudo sobre uma faixa: arquivo, formato real, informações exibidas (com o que foi editado) |
| `DetailLine` | View | `Sources/Views/TrackDetailsView.swift:181` | Linha "rótulo · valor", com selo de editado e cópia por toque longo. |
| `TrackDetailsSheet` | View | `Sources/Views/TrackDetailsView.swift:222` | "Ver detalhes" aberto da biblioteca, numa folha com botão de fechar. |
| `StemsPlayerView` | View | `Sources/Stems/StemsViews.swift:10` | Player dos stems: o MESMO desenho e o mesmo comportamento do "Tocando agora" (grabber, quadrado |
| `StemsGroupList` | View | `Sources/Stems/StemsViews.swift:158` | Lista dos grupos num cartão translúcido, do tamanho dos grupos e com linhas da altura das listas do |
| `StemsGroupRow` | View | `Sources/Stems/StemsViews.swift:204` | — |
| `StemsGroupButton` | View | `Sources/Stems/StemsViews.swift:288` | Botão que abre a janela do grupo. Popover do sistema: sai do próprio botão, já com o vidro e a |
| `StemsGroupPopover` | View | `Sources/Stems/StemsViews.swift:318` | — |
| `StemVolumeRow` | View | `Sources/Stems/StemsViews.swift:344` | Um stem dentro da janela: tocar liga ou desliga; deslizar para os lados muda o volume, enchendo ou |

## 7. Capturas e árvores de acessibilidade

Nenhuma captura incluída nesta execução. No GitHub Actions, o workflow `Design & Screenshots` (`xcode-27`) gera o pacote completo (`Octo-Design-Bundle`) com PNGs e hierarquias em modo claro e escuro.
