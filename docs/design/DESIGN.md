# Design System — Octo

> Gerado automaticamente por `tools/extract-design.py`. Não edite manualmente; rode o script após alterar cores, estilos ou telas.

- **Alvo mínimo:** iOS 26.0 (APIs nativas como Liquid Glass sem checagem de versão)
- **Versão:** 1.4.0 (build 7)
- **Gerado em:** `2026-12-23T01:08:43+00:00`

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
- **`ArtworkBlurBackground`** (`Sources/Views/ArtworkTint.swift:L199`): Fundo dos players: a capa ampliada e desfocada sobre o tom base da capa.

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
| `.caption` | 63 |
| `.title3` | 24 |
| `.footnote` | 20 |
| `.subheadline.weight(.semibold)` | 14 |
| `.caption.weight(.semibold)` | 12 |
| `.headline` | 12 |
| `.subheadline` | 11 |
| `.body.weight(.medium)` | 10 |
| `.caption2` | 8 |
| `.caption2.weight(.bold)` | 7 |
| `.body.weight(isCurrent ? .semibold : .regular)` | 7 |
| `.caption.weight(.medium)` | 5 |
| `.body.weight(.semibold)` | 4 |
| `.title3.weight(.bold)` | 4 |
| `.caption2.weight(.semibold)` | 4 |
| `.caption.monospacedDigit()` | 3 |
| `.body` | 3 |
| `.title2` | 3 |
| `.footnote.weight(.semibold)` | 3 |
| `.body.monospacedDigit()` | 3 |
| `.title2.weight(.bold)` | 3 |
| `.caption2.weight(.medium)` | 3 |
| `.title` | 2 |
| `.caption.weight(.bold)` | 2 |
| `.footnote.monospaced()` | 2 |

Total de padrões de fonte distintos: **58**. SF Symbols únicos encontrados: **121** (lista completa em `tokens.json`).

## 6. Componentes e telas SwiftUI

| Componente | Tipo | Arquivo | Descrição |
|---|---|---|---|
| `AlbumPageBackground` | View | `Sources/Views/AlbumPageBackdrop.swift:93` | View à parte para só ela ser refeita ao rolar. |
| `AlbumHeaderCover` | View | `Sources/Views/AlbumPageBackdrop.swift:183` | Capa no cabeçalho do álbum. Com a capa até a borda, ela é desenhada no fundo e aqui fica só o lugar. |
| `AlbumEdgeCoverSpace` | View | `Sources/Views/AlbumPageBackdrop.swift:203` | — |
| `AlbumPageBackgroundModifier` | ViewModifier | `Sources/Views/AlbumPageBackdrop.swift:218` | — |
| `AlbumHeaderActions` | View | `Sources/Views/AlbumSharedComponents.swift:7` | Botões do cabeçalho do álbum (Biblioteca e Estúdio): voltar, tocar, aleatório e, se houver, "Mais". |
| `ArtworkFormatBadge` | View | `Sources/Views/AlbumSharedComponents.swift:105` | Selo de formato sobre a capa nas grades da Biblioteca e do Estúdio. |
| `SettingsIcon` | View | `Sources/Views/AppAppearance.swift:6` | Ícone em quadrado colorido arredondado, como nas linhas do app Ajustes. |
| `SettingsRow` | View | `Sources/Views/AppAppearance.swift:20` | Linha "ícone + título", com valor opcional à direita. |
| `ArtworkSearchView` | View | `Sources/Views/ArtworkSearchView.swift:5` | "Buscar capa na internet": grade com as capas encontradas no iTunes e no Deezer. |
| `ArtworkBlurBackground` | View | `Sources/Views/ArtworkTint.swift:199` | Fundo dos players: a capa ampliada e desfocada sobre o tom base da capa. |
| `ArtworkView` | View | `Sources/Views/ArtworkView.swift:4` | — |
| `CompareFlowView` | View | `Sources/Views/CompareView.swift:4` | "Comparar com…": escolhe a segunda versão e abre o A/B. Uma folha só, com navegação. |
| `CompareTrackRow` | View | `Sources/Views/CompareView.swift:101` | — |
| `CompareView` | View | `Sources/Views/CompareView.swift:119` | A/B entre duas versões: as duas tocam juntas e a troca é no mesmo ponto. |
| `ContentView` | View | `Sources/Views/ContentView.swift:4` | — |
| `MiniPlayerPlacementReader` | ViewModifier | `Sources/Views/ContentView.swift:226` | Avisa se o mini player está recolhido. Só views dentro do acessório recebem essa informação. |
| `PlayerAccessoryBar` | View | `Sources/Views/ContentView.swift:237` | Layout compartilhado dos três mini players no acessório da barra de abas do iOS 26. |
| `Surround714MiniBar` | View | `Sources/Views/ContentView.swift:320` | Mini player da área 7.1.4 (mesmo visual do principal). |
| `StemsMiniBar` | View | `Sources/Views/ContentView.swift:344` | Mini player das músicas em stems (mesmo visual do principal). |
| `MiniPlayerBar` | View | `Sources/Views/ContentView.swift:369` | — |
| `PlayerTabAccessoryModifier` | ViewModifier | `Sources/Views/ContentView.swift:404` | Compatibilidade iOS 26.0 / 26.1 para ocultar o acessório inferior quando não há faixa ativa. |
| `DriveBrowserView` | View | `Sources/Views/DriveBrowserView.swift:8` | Aba Fontes. Cada pasta do Drive é uma tela empurrada de verdade no `NavigationStack`: |
| `DriveFolderView` | View | `Sources/Views/DriveBrowserView.swift:26` | Uma pasta do Drive, ou a raiz da aba: as fontes e os atalhos para o Drive. |
| `DriveTrackRow` | View | `Sources/Views/DriveBrowserView.swift:583` | Linha de uma faixa do Drive: toca ao tocar, com o estado do download e o botão de baixar. |
| `DriveErrorSection` | View | `Sources/Views/DriveBrowserView.swift:728` | Aviso de falha ao ler o Drive, com o botão de reconectar quando o problema é a sessão. |
| `DriveDownloadSummaryView` | View | `Sources/Views/DriveBrowserView.swift:765` | Resumo de uma pasta: quantas já estão no iPhone e o botão para baixar só as que faltam. |
| `DriveDownloadActions` | View | `Sources/Views/DriveBrowserView.swift:824` | Botão de baixar ou de cancelar. Observa o progresso separado do resto, para o resumo da |
| `DriveTrackDownloadBadge` | View | `Sources/Views/DriveBrowserView.swift:862` | Onde está a música: no iPhone, só no Drive, com versão nova ou talvez repetida. |
| `DriveTrackDownloadControl` | View | `Sources/Views/DriveBrowserView.swift:892` | Anel de progresso com botão de cancelar, selo de concluído ou botão de baixar. |
| `DriveFileInfoSheet` | View | `Sources/Views/DriveFileInfoView.swift:4` | "Informações" de um arquivo ou pasta do Drive: datas, dono, pasta e a comparação com o iPhone. |
| `DriveFileInfoView` | View | `Sources/Views/DriveFileInfoView.swift:20` | — |
| `DriveSongsView` | View | `Sources/Views/DriveSongsView.swift:5` | "Músicas do Drive" (aba Fontes): as faixas das pastas fixadas numa lista só, para ver o que |
| `DriveUploadsView` | View | `Sources/Views/DriveUploadsView.swift:4` | Fila de envio para o Google Drive, aberta em Fontes. |
| `DriveUploadRow` | View | `Sources/Views/DriveUploadsView.swift:76` | — |
| `DriveUploadsLinkLabel` | View | `Sources/Views/DriveUploadsView.swift:137` | Linha "Envios para o Drive" em Fontes, com quantas faltam. |
| `DriveUploadPrompt` | ViewModifier | `Sources/Views/DriveUploadsView.swift:162` | Confirmação antes de enviar; pede a permissão do Google na primeira vez. |
| `ImportNoticeBanner` | View | `Sources/Views/ImportNoticeBanner.swift:6` | Aviso no topo depois de abrir uma música no Octo (Compartilhar, AirDrop, Arquivos, "+"): |
| `LibraryCleanupView` | View | `Sources/Views/LibraryCleanupView.swift:12` | "Buscar e apagar": todos os arquivos do iPhone, com busca, para marcar vários e apagar juntos. |
| `DeleteCodeSheet` | View | `Sources/Views/LibraryCleanupView.swift:170` | Mostra o que vai ser apagado e só libera o botão com o código certo. Na primeira vez, cria o código. |
| `DeleteWithCodeModifier` | ViewModifier | `Sources/Views/LibraryCleanupView.swift:264` | — |
| `LibraryTrackRow` | View | `Sources/Views/LibraryExtraViews.swift:4` | Linha simples de faixa (capa, título, subtítulo e selo de canais). |
| `VersionsListView` | View | `Sources/Views/LibraryExtraViews.swift:41` | Faixas sem álbum juntas pelo nome da música. |
| `VersionDetailView` | View | `Sources/Views/LibraryExtraViews.swift:128` | Todas as versões de uma música: rótulo curto em cima, arquivo embaixo. |
| `VersionPickerView` | View | `Sources/Views/LibraryExtraViews.swift:268` | Escolhe à mão o grupo de "Minhas versões" de uma ou mais faixas. |
| `VersionGroupComposerView` | View | `Sources/Views/LibraryExtraViews.swift:361` | Cria uma música em "Minhas versões" escolhendo as faixas (ou adiciona a uma que já existe). |
| `LibrarySearchView` | View | `Sources/Views/LibraryExtraViews.swift:518` | Aba de busca (no iOS 26 vira a lupa de vidro ao lado da barra de abas). |
| `LibraryOrganizerView` | View | `Sources/Views/LibraryOrganizerView.swift:4` | "Organizar biblioteca": buscar e apagar vários arquivos, músicas repetidas e metades de pares 7.1.4 sem o outro arquivo. |
| `LinkedFoldersSection` | View | `Sources/Views/LinkedFoldersView.swift:5` | Seção da aba Fontes: pastas do iCloud Drive (ou de outro app do Arquivos) vinculadas. |
| `LinkedFolderBrowserView` | View | `Sources/Views/LinkedFoldersView.swift:91` | Conteúdo de uma pasta vinculada: subpastas, faixas (com o que já foi importado) e |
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
| `MixerView` | View | `Sources/Views/MixerView.swift:6` | Mixer de canais, aberto como gaveta (sheet) por cima do player: o Palco continua visível |
| `StageResetButton` | View | `Sources/Views/MixerView.swift:118` | Restaura todos os canais, ao lado das Predefinições. Só ícone, e só quando há o que restaurar: |
| `ChannelPresetButton` | View | `Sources/Views/MixerView.swift:140` | Botão "Predefinições" no padrão de menu da Apple: mostra o estado atual (predefinição, |
| `ChannelStripRow` | View | `Sources/Views/MixerView.swift:266` | — |
| `NowPlayingView` | View | `Sources/Views/NowPlayingView.swift:5` | — |
| `ListeningModeBadge` | View | `Sources/Views/NowPlayingView.swift:333` | Selo do modo de escuta ("Áudio Espacial 7.1"): vidro discreto, monocromático. |
| `SleekScrubBar` | View | `Sources/Views/NowPlayingView.swift:344` | — |
| `AudioSignalInspectorSheet` | View | `Sources/Views/NowPlayingView.swift:437` | "Sinal de áudio": o que você está ouvindo, em linguagem simples primeiro, e o técnico |
| `SignalHero` | View | `Sources/Views/NowPlayingView.swift:643` | O que está tocando agora, em uma palavra grande e uma frase (topo do "Sinal de áudio"). |
| `SpatialModePicker` | View | `Sources/Views/NowPlayingView.swift:759` | Alterna entre Áudio Espacial e estéreo na faixa atual. Só ícones: mostra as duas opções e qual |
| `OctoGlassContainer` | View | `Sources/Views/OctoStyle.swift:19` | Agrupa elementos de vidro vizinhos: as bordas se fundem e a troca de estado anima. |
| `ChannelStageView` | View | `Sources/Views/OctoStyle.swift:53` | — |
| `ChannelStageBackdropView` | View | `Sources/Views/OctoStyle.swift:205` | Fundo estático do palco (anéis de referência e marcador do ouvinte). |
| `ChannelStageNodesView` | View | `Sources/Views/OctoStyle.swift:246` | Camada de nós do palco com layout pré-calculado, animações, gestos e acessibilidade. |
| `LiveChannelStageNodesView` | View | `Sources/Views/OctoStyle.swift:326` | Subview isolada que observa `meter.levels` (15x/s), mantendo o fundo estático e o |
| `LiveChannelStage` | View | `Sources/Views/OctoStyle.swift:352` | Palco ligado ao medidor. Só a subview de nós observa os níveis (15x/s); |
| `OfflineLibraryView` | View | `Sources/Views/OfflineLibraryView.swift:4` | — |
| `AlbumDetailView` | View | `Sources/Views/OfflineLibraryView.swift:957` | — |
| `ArtistDetailView` | View | `Sources/Views/OfflineLibraryView.swift:1346` | — |
| `WiFiUploadSheet` | View | `Sources/Views/OfflineLibraryView.swift:1440` | — |
| `ConfirmDeleteTrack` | ViewModifier | `Sources/Views/OfflineLibraryView.swift:1555` | — |
| `TrackActionSheets` | ViewModifier | `Sources/Views/OfflineLibraryView.swift:1616` | — |
| `TrackContextMenu` | View | `Sources/Views/OfflineLibraryView.swift:1645` | Menu de contexto compartilhado pelas faixas da biblioteca. |
| `HiddenTracksView` | View | `Sources/Views/OfflineLibraryView.swift:1691` | Músicas ocultas: continuam no iPhone, só não aparecem na Biblioteca. |
| `PlayerProgressSection` | View | `Sources/Views/PlayerChrome.swift:5` | Barra de progresso compartilhada pelos players em tela cheia. |
| `PlayerTransportControls` | View | `Sources/Views/PlayerChrome.swift:45` | Linha de transporte compartilhada pelos players em tela cheia (anterior, play/pausa, próxima). |
| `StudioPanelBar` | View | `Sources/Views/PlayerChrome.swift:123` | Barra de vidro de baixo dos players em tela cheia: saída (AirPlay) à esquerda e o seletor |
| `PlayerGrabber` | View | `Sources/Views/PlayerChrome.swift:206` | Grabber do topo dos players de tela cheia (como no app Música). Fechar é puxar para baixo ou tocar nele. |
| `PlayerFormatBadge` | View | `Sources/Views/PlayerFormatBadge.swift:5` | Selo do formato embaixo do título nos players ("7.1.4 · 12 canais", "Stems"). |
| `GlassBadgeLabel` | View | `Sources/Views/PlayerFormatBadge.swift:17` | Conteúdo dos selos de vidro: ícone, título e um detalhe mais apagado. |
| `PlayerLayerFade` | ViewModifier | `Sources/Views/PlayerMorph.swift:41` | Aplica a opacidade de uma camada. É um modificador à parte para que só ele seja recalculado |
| `PlayerMorphEffect` | ViewModifier | `Sources/Views/PlayerMorph.swift:51` | Animável: a mola mexe só em três números, e todo o resto deriva deles a cada quadro. |
| `ExpandingPlayerOverlay` | View | `Sources/Views/PlayerPresentation.swift:43` | Camada do player aberto. `progress` vai de 0 (exatamente sobre o mini player) a 1 (tela cheia). |
| `QueueView` | View | `Sources/Views/QueueView.swift:5` | Fila de reprodução: faixa atual, "A seguir" com arrastar para reordenar, |
| `QueueRow` | View | `Sources/Views/QueueView.swift:116` | — |
| `QueueContextMenu` | View | `Sources/Views/QueueView.swift:157` | Itens "Tocar a seguir" / "Adicionar à fila" para menus de contexto. |
| `SettingsView` | View | `Sources/Views/SettingsView.swift:6` | Ajustes no jeito do app Ajustes do iOS: linhas curtas com ícone colorido e o que é |
| `GoogleDriveSettingsView` | View | `Sources/Views/SettingsView.swift:151` | — |
| `StorageSettingsView` | View | `Sources/Views/SettingsView.swift:209` | — |
| `LibraryExportView` | View | `Sources/Views/SettingsView.swift:253` | — |
| `AudioDiagnosticsView` | View | `Sources/Views/SettingsView.swift:336` | — |
| `StudioShelf` | View | `Sources/Views/StudioShelf.swift:5` | Prateleira do Estúdio: a capa de um lado e as músicas do álbum do outro. No Estúdio se escolhe uma |
| `StudioShelfTrack` | View | `Sources/Views/StudioShelf.swift:83` | Uma música da prateleira: o nome e, só quando você mexeu nela, o que mudou ("Sem voz"). |
| `StudioBadge` | View | `Sources/Views/StudioTheme.swift:10` | Selo do que o arquivo do Estúdio é (`7.1.4` ou `Stems`), no desenho do selo de canais da Biblioteca. |
| `StudioAlbumDetailView` | View | `Sources/Views/StudioTheme.swift:43` | Tela de álbum compartilhada do Estúdio (7.1.4 e stems), pintada com a cor da capa como na Biblioteca. |
| `StudioTrackRow` | View | `Sources/Views/StudioTheme.swift:166` | Linha de faixa compartilhada nas listas "Músicas" e "Faixas" do Estúdio (7.1.4 e stems). |
| `StudioTrackMenu` | View | `Sources/Views/StudioTheme.swift:201` | Segurar uma música no Estúdio: as ações da Biblioteca que valem para stems. Comparar, agrupar versões e |
| `StudioDeleteButton` | View | `Sources/Views/StudioTheme.swift:229` | "Apagar" no fim do menu; quem usa pede a confirmação. |
| `Surround714View` | View | `Sources/Views/Surround714View.swift:6` | Aba "Estúdio": músicas em stems ("[stems]"), uma faixa por instrumento, para ir tirando instrumentos. |
| `Surround714PlayerView` | View | `Sources/Views/Surround714View.swift:267` | Player of the 7.1.4 area: artwork, Palco with the 12 speakers, progress and controls. |
| `TrackDetailsView` | View | `Sources/Views/TrackDetailsView.swift:8` | Tudo sobre uma faixa: arquivo, formato real, informações exibidas (com o que foi editado) |
| `DetailLine` | View | `Sources/Views/TrackDetailsView.swift:171` | Linha "rótulo · valor", com selo de editado e cópia por toque longo. |
| `TrackDetailsSheet` | View | `Sources/Views/TrackDetailsView.swift:207` | "Ver detalhes" aberto da biblioteca, numa folha com botão de fechar. |
| `StemsPlayerView` | View | `Sources/Stems/StemsViews.swift:9` | Player dos stems: o MESMO desenho e o mesmo comportamento do "Tocando agora" (grabber, quadrado |
| `StemsGroupList` | View | `Sources/Stems/StemsViews.swift:114` | Lista dos grupos num cartão translúcido, do tamanho dos grupos e com linhas da altura das listas do |
| `StemsGroupRow` | View | `Sources/Stems/StemsViews.swift:153` | — |
| `StemsGroupButton` | View | `Sources/Stems/StemsViews.swift:235` | Botão que abre a janela do grupo. Popover do sistema: sai do próprio botão, já com o vidro e a |
| `StemsGroupPopover` | View | `Sources/Stems/StemsViews.swift:264` | — |
| `StemVolumeRow` | View | `Sources/Stems/StemsViews.swift:290` | Um stem dentro da janela: tocar liga ou desliga; deslizar para os lados muda o volume, enchendo ou |

## 7. Capturas e árvores de acessibilidade

Nenhuma captura incluída nesta execução. No GitHub Actions, o workflow `Design & Screenshots` (`xcode-27`) gera o pacote completo (`Octo-Design-Bundle`) com PNGs e hierarquias em modo claro e escuro.
