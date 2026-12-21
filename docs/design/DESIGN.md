# Design System — Octo

> Gerado automaticamente por `tools/extract-design.py`. Não edite manualmente; rode o script após alterar cores, estilos ou telas.

- **Alvo mínimo:** iOS 26.0 (APIs nativas como Liquid Glass sem checagem de versão)
- **Versão:** 1.4.0 (build 7)
- **Gerado em:** `2026-12-21T01:03:54+00:00`

## 1. Identidade visual e temas

- **Biblioteca / Fontes / Ajustes / Buscar:** seguem a aparência do sistema (Light/Dark) com a cor de destaque configurável em Ajustes (`AppAccent`).
- **Estúdio:** sempre em modo escuro, em grafite profundo (`#0E1013`), diferenciando-se imediatamente da Biblioteca sem fugir do visual nativo do iOS.
- **Players em tela cheia:** os modos *Capa desfocada* e *Cor do álbum* forçam modo escuro (`octoDarkPlayer`); apenas o modo *Simples* acompanha o sistema.

## 2. Cores

### AccentColor (Assets.xcassets)

| Aparência | Hex | RGB | Alpha |
|---|---|---|---|
| Claro | `#4A57D9` | `rgb(74, 87, 217)` | `1.0` |
| Escuro | `#8B9CFF` | `rgb(139, 156, 255)` | `1.0` |

### StudioTheme (`Sources/Views/StudioTheme.swift`)

| Token | Valor | Descrição |
|---|---|---|
| `background` | `#0E1013` | Grafite de console (mais profundo e levemente frio que o fundo padrão do iOS). |
| `surface` | `#191C21` | Superfície elevada para linhas/cartões em listas do Estúdio. |
| `accent` | `#70CCF5` | Cor de destaque do Estúdio (menus, botões, seleção): o azul-claro do 7.1.4. |
| `surroundAccent` | `#70CCF5` | Cor discreta para o selo 7.1.4. |
| `stemsAccent` | `#F2B857` | Cor discreta para o selo Stems. |
| `hairline` | `rgba(255, 255, 255, 0.09)` | Borda hairline discreta para separar capas/elementos no grafite. |

### Paleta de destaque (`AppAccent` em `Sources/Views/AppAppearance.swift`)

Opções disponíveis: `system` (Azul), `sky` (Céu), `teal` (Turquesa), `mint` (Menta), `green` (Verde), `yellow` (Amarelo), `orange` (Laranja), `red` (Vermelho), `pink` (Rosa), `magenta` (Magenta), `purple` (Roxo), `indigo` (Anil), `brown` (Marrom), `graphite` (Grafite), `custom` (Personalizada).
Cor personalizada padrão: `#FF2D55`.

## 3. Materiais, Liquid Glass e fundos dinâmicos

### Helpers de Liquid Glass (`Sources/Views/OctoStyle.swift`)

| Helper | Uso |
|---|---|
| `octoGlass` (L7) | Vidro do sistema (Liquid Glass). |
| `octoGlassTinted` (L12) | Vidro tingido quando há cor; vidro normal quando não há. |
| `OctoGlassContainer` (L43) | Agrupa elementos de vidro vizinhos: as bordas se fundem e a troca de estado anima. |

### Fundos do player e extração de cor da capa

- **Estilos (`PlayerBackgroundStyle`):** `blur` (Capa desfocada), `color` (Cor do álbum), `plain` (Simples).
- **`ArtworkTintBackground`** (`Sources/Views/ArtworkTint.swift:L130`): Fundo em degradê com a cor da capa, que some suavemente no fundo do sistema.
- **`ArtworkSolidBackground`** (`Sources/Views/ArtworkTint.swift:L184`): Fundo liso com a cor da capa escurecida (como no app Música), com um leve escurecer para
- **`ArtworkBlurBackground`** (`Sources/Views/ArtworkTint.swift:L272`): Fundo dos players: a capa inteira ampliada, bem desfocada e escurecida, sempre escuro

## 4. Navegação

| Ordem | Aba | SF Symbol | View raiz | Modo / Papel |
|---|---|---|---|---|
| 1 | Biblioteca | `square.stack.fill` | `OfflineLibraryView` | Sistema |
| 2 | Estúdio | `slider.horizontal.3` | `Surround714View` | Sempre escuro |
| 3 | Ajustes | `gearshape` | `SettingsView` | Sistema |
| 4 | Fontes | `icloud` | `DriveBrowserView` | Sistema |
| 5 | Buscar | `magnifyingglass` | `LibrarySearchView` | `role: .search` |

- **Mini player (acessório inferior):** `PlayerTabAccessoryModifier` (.tabBarMinimizeBehavior(.onScrollDown)) — `Surround714MiniBar`, `StemsMiniBar`, `MiniPlayerBar`.
- **Telas em tela cheia (`fullScreenCover`):** `Surround714PlayerView`, `StemsPlayerView`, `NowPlayingView`.

## 5. Tipografia (`.font(...)` mais frequentes)

| Estilo | Ocorrências |
|---|---|
| `.caption` | 55 |
| `.title3` | 19 |
| `.footnote` | 18 |
| `.subheadline.weight(.semibold)` | 12 |
| `.caption.weight(.semibold)` | 11 |
| `.subheadline` | 10 |
| `.headline` | 9 |
| `.body.weight(.medium)` | 7 |
| `.title3.weight(.bold)` | 7 |
| `.body.weight(isCurrent ? .semibold : .regular)` | 7 |
| `.caption2.weight(.bold)` | 6 |
| `.body` | 5 |
| `.caption2.weight(.semibold)` | 5 |
| `.body.weight(.semibold)` | 4 |
| `.caption2` | 4 |
| `.caption.weight(.medium)` | 4 |
| `.title2` | 3 |
| `.footnote.weight(.semibold)` | 3 |
| `.body.monospacedDigit()` | 3 |
| `.title2.weight(.bold)` | 3 |
| `.caption2.weight(.medium)` | 3 |
| `.callout` | 3 |
| `.caption.monospacedDigit()` | 2 |
| `.title` | 2 |
| `.system(size: 14, weight: .semibold)` | 2 |

Total de padrões de fonte distintos: **58**. SF Symbols únicos encontrados: **103** (lista completa em `tokens.json`).

## 6. Componentes e telas SwiftUI

| Componente | Tipo | Arquivo | Descrição |
|---|---|---|---|
| `AlbumHeaderButton` | View | `Sources/Views/AlbumSharedComponents.swift:5` | Botão de vidro em pílula usado no cabeçalho de álbuns (Biblioteca e Estúdio). |
| `AppAccentModifier` | ViewModifier | `Sources/Views/AppAppearance.swift:118` | Aplica a cor de destaque escolhida no app inteiro (sempre a dos Ajustes, nunca a da capa). |
| `SettingsIcon` | View | `Sources/Views/AppAppearance.swift:145` | Ícone em quadrado colorido arredondado, como nas linhas do app Ajustes. |
| `SettingsRow` | View | `Sources/Views/AppAppearance.swift:159` | Linha "ícone + título", com valor opcional à direita. |
| `AccentSwatchPicker` | View | `Sources/Views/AppAppearance.swift:187` | Bolinhas de cor para escolher o destaque. |
| `ArtworkSearchView` | View | `Sources/Views/ArtworkSearchView.swift:5` | "Buscar capa na internet": grade com as capas encontradas no iTunes e no Deezer. |
| `ArtworkTintBackground` | View | `Sources/Views/ArtworkTint.swift:130` | Fundo em degradê com a cor da capa, que some suavemente no fundo do sistema. |
| `ArtworkSolidBackground` | View | `Sources/Views/ArtworkTint.swift:184` | Fundo liso com a cor da capa escurecida (como no app Música), com um leve escurecer para |
| `ArtworkBlurBackground` | View | `Sources/Views/ArtworkTint.swift:272` | Fundo dos players: a capa inteira ampliada, bem desfocada e escurecida, sempre escuro |
| `ArtworkView` | View | `Sources/Views/ArtworkView.swift:4` | — |
| `CompareFlowView` | View | `Sources/Views/CompareView.swift:4` | "Comparar com…": escolhe a segunda versão e abre o A/B. Uma folha só, com navegação. |
| `CompareTrackRow` | View | `Sources/Views/CompareView.swift:101` | — |
| `CompareView` | View | `Sources/Views/CompareView.swift:119` | A/B entre duas versões: as duas tocam juntas e a troca é no mesmo ponto. |
| `ContentView` | View | `Sources/Views/ContentView.swift:4` | — |
| `PlayerAccessoryBar` | View | `Sources/Views/ContentView.swift:111` | Layout compartilhado dos três mini players no acessório da barra de abas do iOS 26. |
| `Surround714MiniBar` | View | `Sources/Views/ContentView.swift:189` | Mini player da área 7.1.4 (mesmo visual do principal). |
| `StemsMiniBar` | View | `Sources/Views/ContentView.swift:215` | Mini player das músicas em stems (mesmo visual do principal). |
| `MiniPlayerBar` | View | `Sources/Views/ContentView.swift:242` | — |
| `PlayerTabAccessoryModifier` | ViewModifier | `Sources/Views/ContentView.swift:278` | Compatibilidade iOS 26.0 / 26.1 para ocultar o acessório inferior quando não há faixa ativa. |
| `DriveBrowserView` | View | `Sources/Views/DriveBrowserView.swift:8` | Aba Fontes. Cada pasta do Drive é uma tela empurrada de verdade no `NavigationStack`: |
| `DriveFolderView` | View | `Sources/Views/DriveBrowserView.swift:26` | Uma pasta do Drive (ou a raiz da aba, com as fontes no topo). |
| `DriveFolderDownloadSummaryView` | View | `Sources/Views/DriveBrowserView.swift:593` | Resumo da pasta: quantas já estão no iPhone e quantas estão sendo baixadas. |
| `DriveTrackDownloadBadge` | View | `Sources/Views/DriveBrowserView.swift:630` | Rótulo de status de download na linha da faixa ("Baixada" / "Baixando…"). |
| `DriveTrackDownloadControl` | View | `Sources/Views/DriveBrowserView.swift:649` | Anel de progresso com botão de cancelar, selo de concluído ou botão de baixar. |
| `ImportNoticeBanner` | View | `Sources/Views/ImportNoticeBanner.swift:6` | Aviso no topo depois de abrir uma música no Octo (Compartilhar, AirDrop, Arquivos, "+"): |
| `LibraryTrackRow` | View | `Sources/Views/LibraryExtraViews.swift:4` | Linha simples de faixa (capa, título, subtítulo e selo de canais). |
| `VersionsListView` | View | `Sources/Views/LibraryExtraViews.swift:42` | Faixas sem álbum juntas pelo nome da música. |
| `VersionDetailView` | View | `Sources/Views/LibraryExtraViews.swift:116` | Todas as versões de uma música: rótulo curto em cima, arquivo embaixo. |
| `VersionPickerView` | View | `Sources/Views/LibraryExtraViews.swift:256` | Escolhe à mão o grupo de "Minhas versões" de uma ou mais faixas. |
| `VersionGroupComposerView` | View | `Sources/Views/LibraryExtraViews.swift:349` | Cria uma música em "Minhas versões" escolhendo as faixas (ou adiciona a uma que já existe). |
| `LibrarySearchView` | View | `Sources/Views/LibraryExtraViews.swift:506` | Aba de busca (no iOS 26 vira a lupa de vidro ao lado da barra de abas). |
| `LibraryOrganizerView` | View | `Sources/Views/LibraryOrganizerView.swift:4` | "Organizar biblioteca": músicas repetidas e metades de pares 7.1.4 sem o outro arquivo. |
| `LinkedFoldersSection` | View | `Sources/Views/LinkedFoldersView.swift:5` | Seção da aba Fontes: pastas do iCloud Drive (ou de outro app do Arquivos) vinculadas. |
| `LinkedFolderBrowserView` | View | `Sources/Views/LinkedFoldersView.swift:91` | Conteúdo de uma pasta vinculada: subpastas, faixas (com o que já foi importado) e |
| `TrackEditView` | View | `Sources/Views/MetadataEditView.swift:12` | Editar uma faixa: nome, artista, álbum, número e capa. |
| `AlbumEditView` | View | `Sources/Views/MetadataEditView.swift:120` | Editar um álbum inteiro: nome, artista do álbum, artista das faixas e capa. |
| `BatchEditView` | View | `Sources/Views/MetadataEditView.swift:237` | Editar várias faixas juntas (ex.: as "Sem informações" ou as escolhidas num álbum): |
| `MoveToAlbumView` | View | `Sources/Views/MetadataEditView.swift:376` | Mudar faixas de álbum: para um álbum que já existe ou para um novo. |
| `EditorScaffold` | View | `Sources/Views/MetadataEditView.swift:504` | Moldura comum das telas de edição: fundo com a cor da capa, Cancelar e Salvar. |
| `EditorHeader` | View | `Sources/Views/MetadataEditView.swift:589` | Capa grande, botões para trocar e prévia ao vivo do nome e do artista. |
| `FieldRow` | View | `Sources/Views/MetadataEditView.swift:721` | Campo com ícone e rótulo em cima do valor. |
| `FieldIcon` | View | `Sources/Views/MetadataEditView.swift:765` | — |
| `NumberPairRow` | View | `Sources/Views/MetadataEditView.swift:778` | Nº da faixa e disco lado a lado, com − e +. |
| `NumberField` | View | `Sources/Views/MetadataEditView.swift:793` | — |
| `AlbumSuggestionMenu` | View | `Sources/Views/MetadataEditView.swift:829` | Atalho: preencher com um álbum que já existe. |
| `FileInfoRows` | View | `Sources/Views/MetadataEditView.swift:852` | O que o arquivo é (só leitura): formato, canais, duração, tamanho e onde está. |
| `ChannelChip` | View | `Sources/Views/MetadataEditView.swift:876` | — |
| `ArtworkStack` | View | `Sources/Views/MetadataEditView.swift:891` | Até três capas empilhadas (prévia das faixas escolhidas). |
| `RestoreButton` | View | `Sources/Views/MetadataEditView.swift:907` | — |
| `MixerView` | View | `Sources/Views/MixerView.swift:6` | Mixer de canais, aberto como gaveta (sheet) por cima do player: o Palco continua visível |
| `ChannelPresetButton` | View | `Sources/Views/MixerView.swift:118` | Botão "Predefinições" no padrão de menu da Apple: mostra o estado atual (predefinição, |
| `ChannelStripRow` | View | `Sources/Views/MixerView.swift:244` | — |
| `NowPlayingView` | View | `Sources/Views/NowPlayingView.swift:5` | — |
| `ListeningModeBadge` | View | `Sources/Views/NowPlayingView.swift:471` | Selo do modo de escuta abaixo do título: preenchido na cor do álbum quando o som é |
| `SleekScrubBar` | View | `Sources/Views/NowPlayingView.swift:483` | — |
| `AudioSignalInspectorSheet` | View | `Sources/Views/NowPlayingView.swift:576` | "Sinal de áudio": o que você está ouvindo, em linguagem simples primeiro, e o técnico |
| `SignalHero` | View | `Sources/Views/NowPlayingView.swift:777` | O que está tocando agora, em uma palavra grande e uma frase (topo do "Sinal de áudio"). |
| `SpatialModePicker` | View | `Sources/Views/NowPlayingView.swift:893` | Seletor Espacial \| Estéreo: mostra qual está valendo (o botão antigo mostrava só um nome |
| `OctoTintedGlassModifier` | ViewModifier | `Sources/Views/OctoStyle.swift:19` | Aplica um único `.glassEffect` sem ramificações estruturais, preservando a identidade |
| `OctoGlassContainer` | View | `Sources/Views/OctoStyle.swift:43` | Agrupa elementos de vidro vizinhos: as bordas se fundem e a troca de estado anima. |
| `ChannelStageView` | View | `Sources/Views/OctoStyle.swift:77` | — |
| `ChannelStageBackdropView` | View | `Sources/Views/OctoStyle.swift:229` | Fundo estático do palco (anéis de referência e marcador do ouvinte). |
| `ChannelStageNodesView` | View | `Sources/Views/OctoStyle.swift:270` | Camada de nós do palco com layout pré-calculado, animações, gestos e acessibilidade. |
| `LiveChannelStageNodesView` | View | `Sources/Views/OctoStyle.swift:350` | Subview isolada que observa `meter.levels` (15x/s), mantendo o fundo estático e o |
| `LiveChannelStage` | View | `Sources/Views/OctoStyle.swift:376` | Palco ligado ao medidor. Só a subview de nós observa os níveis (15x/s); |
| `OfflineLibraryView` | View | `Sources/Views/OfflineLibraryView.swift:4` | — |
| `AlbumDetailView` | View | `Sources/Views/OfflineLibraryView.swift:911` | — |
| `ArtistDetailView` | View | `Sources/Views/OfflineLibraryView.swift:1316` | — |
| `WiFiUploadSheet` | View | `Sources/Views/OfflineLibraryView.swift:1410` | — |
| `ConfirmDeleteTrack` | ViewModifier | `Sources/Views/OfflineLibraryView.swift:1525` | — |
| `TrackActionSheets` | ViewModifier | `Sources/Views/OfflineLibraryView.swift:1563` | — |
| `TrackContextMenu` | View | `Sources/Views/OfflineLibraryView.swift:1591` | Menu de contexto compartilhado pelas faixas da biblioteca. |
| `HiddenTracksView` | View | `Sources/Views/OfflineLibraryView.swift:1632` | Músicas ocultas: continuam no iPhone, só não aparecem na Biblioteca. |
| `PlayerProgressSection` | View | `Sources/Views/PlayerChrome.swift:5` | Barra de progresso compartilhada pelos players em tela cheia. |
| `PlayerTransportControls` | View | `Sources/Views/PlayerChrome.swift:45` | Linha de transporte compartilhada pelos players em tela cheia (anterior, play/pausa, próxima). |
| `StudioPanelBar` | View | `Sources/Views/PlayerChrome.swift:123` | Barra de vidro de baixo dos players em tela cheia: saída (AirPlay) à esquerda e o seletor |
| `PlayerGrabber` | View | `Sources/Views/PlayerChrome.swift:213` | Grabber do topo dos players de tela cheia (como no app Música). Substitui a barra de |
| `PlayerFormatBadge` | View | `Sources/Views/PlayerFormatBadge.swift:5` | Selo do formato embaixo do título nos players do Estúdio ("7.1.4 · 12 canais", "Stems"). |
| `GlassBadgeLabel` | View | `Sources/Views/PlayerFormatBadge.swift:18` | Conteúdo dos selos de vidro: ícone na cor de destaque, título e um detalhe mais apagado. |
| `GlassSegmented` | View | `Sources/Views/PlayerFormatBadge.swift:56` | Seletor de duas (ou mais) opções em vidro, igual ao "Capa \| Palco" da barra de baixo: |
| `QueueView` | View | `Sources/Views/QueueView.swift:5` | Fila de reprodução: faixa atual, "A seguir" com arrastar para reordenar, |
| `QueueRow` | View | `Sources/Views/QueueView.swift:125` | — |
| `QueueContextMenu` | View | `Sources/Views/QueueView.swift:166` | Itens "Tocar a seguir" / "Adicionar à fila" para menus de contexto. |
| `SettingsView` | View | `Sources/Views/SettingsView.swift:5` | Ajustes no jeito do app Ajustes do iOS: linhas curtas com ícone colorido e o que é |
| `GoogleDriveSettingsView` | View | `Sources/Views/SettingsView.swift:150` | — |
| `StorageSettingsView` | View | `Sources/Views/SettingsView.swift:208` | — |
| `AudioDiagnosticsView` | View | `Sources/Views/SettingsView.swift:252` | — |
| `StudioBackground` | View | `Sources/Views/StudioTheme.swift:22` | Fundo grafite do Estúdio. Com `tint`, aplica um véu suave da capa apenas no topo |
| `StudioBadge` | View | `Sources/Views/StudioTheme.swift:53` | Selo técnico discreto do Estúdio (`7.1.4` ou `Stems`) em fonte monoespaçada. |
| `StudioAlbumDetailView` | View | `Sources/Views/StudioTheme.swift:103` | Tela de álbum compartilhada do Estúdio (7.1.4 e stems), no visual grafite escuro com um |
| `StudioTrackRow` | View | `Sources/Views/StudioTheme.swift:230` | Linha de faixa compartilhada nas listas "Músicas" e "Faixas" do Estúdio (7.1.4 e stems). |
| `Surround714View` | View | `Sources/Views/Surround714View.swift:8` | Aba "Estúdio": o que não é música comum da Biblioteca e tem player próprio. |
| `AlbumCard` | View | `Sources/Views/Surround714View.swift:523` | Cartão de álbum do Estúdio, fiel ao iOS mas adaptado ao fundo grafite escuro. |
| `Surround714PlayerView` | View | `Sources/Views/Surround714View.swift:565` | Player of the 7.1.4 area: artwork, Palco with the 12 speakers, progress and controls. |
| `TrackDetailsView` | View | `Sources/Views/TrackDetailsView.swift:8` | Tudo sobre uma faixa: arquivo, formato real, informações exibidas (com o que foi editado) |
| `DetailLine` | View | `Sources/Views/TrackDetailsView.swift:168` | Linha "rótulo · valor", com selo de editado e cópia por toque longo. |
| `TrackDetailsSheet` | View | `Sources/Views/TrackDetailsView.swift:204` | "Ver detalhes" aberto da biblioteca, numa folha com botão de fechar. |
| `StemsPlayerView` | View | `Sources/Stems/StemsViews.swift:8` | Player dos stems com a mesma cara do "Tocando agora": capa desfocada no fundo, título, |
| `StemsGroupList` | View | `Sources/Stems/StemsViews.swift:167` | Lista dos grupos num cartão translúcido. Tocar tira/coloca o grupo; segurar deixa só ele |
| `StemsGroupRow` | View | `Sources/Stems/StemsViews.swift:201` | — |
| `StemsLevelsSheet` | View | `Sources/Stems/StemsViews.swift:301` | Volume do grupo inteiro e de cada stem dele (ex.: Teclados → teclado, órgão, synth…). |
| `StemLevelRow` | View | `Sources/Stems/StemsViews.swift:365` | Linha de volume de um stem: ícone, nome e porcentagem em cima; slider nativo com |

## 7. Capturas e árvores de acessibilidade

Nenhuma captura incluída nesta execução. No GitHub Actions, o workflow `Design & Screenshots` (`xcode-27`) gera o pacote completo (`Octo-Design-Bundle`) com PNGs e hierarquias em modo claro e escuro.
