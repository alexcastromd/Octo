# Octo — implementações e ideias

Arquivo vivo com o que já foi feito, o que está esperando e as ideias para depois.
Última atualização: 27/12/2026.

---

## 1. Feito no branch `layout-review`

- **Layout dos canais**: ordem por cabeçalho → máscara do FLAC (`WAVEFORMATEXTENSIBLE_CHANNEL_MASK`)
  → padrão por nº de canais (marcado como "presumido"); nomes 5.1.2 / 7.1.4 pelos canais reais;
  aviso no Sinal para 7.1 com Lc/Rc (MPEG-B) e para layout presumido; detecção e selo de
  **Dolby Atmos** (E-AC-3 JOC via caixa `dec3`) na biblioteca e no player.
- **Palco**: Lc/Rc a ±25°; canais de altura (Ltm/Rtm etc.) no anel interno.
- **Sem pausa entre faixas** (`AVQueuePlayer`, ligado por padrão): essencial para álbuns ao vivo.
- **Mixer entre faixas**: opção para manter mute/solo/ganho pelo nome do canal ao trocar de faixa
  (`SavedChannelMix`), mesmo quando a ordem dos canais muda entre codecs.
- **Mixer em pé**: um controle por canal em escala de dB (`ChannelFaderScale`), com o nível real de saída
  dentro, M e S, predefinições em botões no topo (salvar em "+ Salvar", apagar em "…") e gaveta com o
  fundo do player. Falta testar no iPhone.
- **Fundo que respira** (Ajustes → Aparência: Desligado, Suave ou Forte; desligado de fábrica): luzes com
  as cores da capa seguem o nível dos canais no player principal. Falta testar no iPhone.
- **Sessão persistente**: reabre o app na última faixa e posição (pausada).
- **Editar no app** (sem mexer nos arquivos): faixa (nome, artista, álbum, nº, disco, capa) e álbum
  inteiro; "Restaurar" volta às tags do arquivo.
- **Buscar capa na internet** (iTunes / Deezer) na edição de faixa/álbum/lote (`ArtworkSearch`).
- **Ver detalhes** da faixa: arquivo, formato real, informações exibidas (✎ = editado) e todas as tags;
  atalho no Sinal ("Arquivo e todas as tags").
- **Mostrar nome do arquivo** nas listas (menu … da Biblioteca) e **ocultar músicas**.
- **Visual e iOS 26**: alvo atualizado para **iOS 26** (sem código legado de compatibilidade);
  cores por álbum e personalização em Ajustes; fundo escuro com a capa desfocada e cores em
  movimento nos players; selos e barra superior em vidro do sistema; transições de zoom nativas ao
  abrir players e álbuns; fechar players puxando para baixo; seletor Espacial | Estéreo e Sinal em
  lista nativa.
- **Faixas gêmeas**: mesmo título+artista+álbum → rótulo com o que difere (formato/canais, pasta,
  arquivo, data) nas listas e no player.
- **Drive × biblioteca** (branch `drive-biblioteca`): cada música do Drive mostra se está no iPhone, só no
  Drive, com versão nova ou talvez repetida. A que entrou por Wi-Fi/AirDrop é reconhecida pelo conteúdo
  (MD5). Pastas mostram "8 de 12 no iPhone" e "Baixar as que faltam" inclui as subpastas. Downloads seguem
  com o app em segundo plano, e o índice da biblioteca tem cópia de segurança.
- **Enviar para o Drive** (branch `drive-envio`): música ou álbum vão para a pasta "Octo" do Drive, um por vez e só
  no Wi-Fi por padrão. O arquivo do iPhone só é lido. O envio continua de onde parou, e "Salva no Drive" só aparece
  depois de o MD5 conferir. Sem sincronização automática: apagar de um lado não apaga do outro.
- **Informações no Drive** (ⓘ em cada música; segurar ou deslizar numa pasta): datas, dono, pasta e comparação com o iPhone.
- **Pastas vinculadas do iCloud Drive / Arquivos** na aba Fontes: navegar, "N faixas novas",
  importar uma ou todas (baixa do iCloud se preciso).
- **Abrir com Octo** (Compartilhar → Octo no Arquivos, AirDrop, anexos), um arquivo por vez, com
  **aviso de importação** (`ImportNoticeBanner`: importada, já existia, erro + botão Tocar).
- **Importação pelo +** copia em segundo plano e baixa do iCloud antes (antes travava a tela).
- **Comparar A/B** entre duas versões: troca instantânea no mesmo ponto, teste cego; sugere versões
  com mesmo título+artista+álbum, ou, sem artista/álbum, mesmo título + duração até 3 s, além de
  escolha manual de versões.
- **Sem informações**: filtro das faixas sem artista/álbum + **editar várias juntas**
  (artista, álbum, capa, usar álbum existente, numerar 1, 2, 3…).
- **Atalhos e Siri (`AppIntents`)**: tocar álbum, tocar biblioteca no aleatório, tocar/pausar,
  próxima/anterior e abrir o Estúdio via Siri, Atalhos, Spotlight e Botão de Ação (`OctoIntents`).
- **Correções**: fundo desfocado podia mostrar a capa errada; capas escolhidas sem uso agora são
  apagadas; confirmação visual ao copiar endereço do Wi-Fi; "Tocar a seguir" sem duplicar faixa;
  melhorias de performance na Biblioteca.

## 1.1 Feito em 22/12/2026 (ainda sem teste no iPhone)

- **Busca nas listas da Biblioteca**: puxar Álbuns, Artistas, Músicas, Minhas versões ou Sem informações para
  baixo mostra a busca; os filtros também aparecem ao lado de Ordenar.
- **Minhas versões refeita** (24/12): só músicas com duas ou mais versões, achadas em toda a coleção (álbuns, sem
  álbum e Estúdio) pelo nome e pelo artista (`SongVersions`); junta e separa à mão; "Ver as N versões" no menu.
- **Buscar e apagar** (Organizar biblioteca): todos os arquivos do iPhone, com busca, para marcar vários e
  apagar juntos. Tudo o que se apaga em Organizar biblioteca pede um código de 4 números criado por você
  (`DeleteCode`: evita engano, não é senha).
- **Confirmação de apagar em cima da música**: no iOS 26 o balão aponta para a view em que está preso; agora
  fica na linha (ou no botão) tocada, na Biblioteca, nos álbuns, nas ocultas, no Estúdio e em Armazenamento.
- **Painel dos stems sem salto de cor** ao abrir: escurece o fundo da capa em vez de usar um material.
- **Menu ao segurar uma música no Estúdio**: fila, detalhes, enviar para o Drive, editar e apagar.
- **Stems no Drive**: a lista mostra o selo "Stems". Se a música já está no iPhone, abre no player do Estúdio;
  se não, oferece baixar e tocar. Antes ia para o player comum, que só toca a primeira faixa do arquivo.
- **Ícone do Estúdio**: guitarras no lugar dos controles deslizantes, que pareciam Ajustes.
- **Separar Atmos dos outros formatos**: chave geral em Ajustes › Biblioteca (desligada por padrão) e
  escolha por álbum no menu … dele, que vale mais que a geral. O álbum vira dois com o mesmo título
  (`AlbumGroup.part`); os arquivos e as tags não mudam. Renomear o álbum esquece a escolha dele.
- **Exportar informações da biblioteca** (Ajustes › Biblioteca): JSON para agentes de IA ou planilha CSV, com o
  que veio do Drive, o que foi importado e o que está só no Drive (última lista de Músicas do Drive).
  Montado em `LibraryExport`.

## 1.2 Playlists (27/12/2026, ainda sem teste no iPhone)

- **Playlists** na Biblioteca (`PlaylistStore`, `PlaylistViews`): criar, renomear, apagar, reordenar e tocar. Guardam
  só os ids das músicas, em `playlists.json`, com cópia de segurança. Música apagada ou oculta some da lista, mas
  volta ao mesmo lugar se voltar à Biblioteca. Stems ficam de fora: tocam no player do Estúdio.
- **Adicionar músicas** (`PlaylistSongPicker`): por álbum, artista ou música, com ordenação, "Só espaciais" e busca;
  marca o álbum inteiro de uma vez. "Ordenar por" no menu da playlist muda a ordem dela.
- **Planilha (CSV)**: exportar uma ou todas, mexer no Numbers ou no Excel e importar (`PlaylistCSV`). Uma linha por
  música, na ordem; as colunas são as mesmas de "Exportar informações", e o ID é o que identifica a música. Antes de importar, uma tela mostra o que não
  foi encontrado e deixa escolher entre atualizar a playlist de mesmo nome ou criar outra.

- **Tela do carro e tela bloqueada**: o artista leva o formato ("Jão · Atmos") e, tocando uma playlist, o álbum dá
  lugar a "Playlist: Treino" (`NowPlayingText`).
- **Widget pequeno** (`Widget/`, `Sources/Shared`): última música e dois botões de playlist, na tela de início e no
  CarPlay do iOS 26. "Mostrar no widget" no menu da playlist escolhe quais. O app passa os dados pela pasta do App
  Group (`WidgetBridge`); se a instalação não a liberar, sobram Aleatório e Tocar/pausar.

## 2. Pendências conhecidas

- **Erro do Google Drive `invalid_client`**: Client ID do OAuth apagado no Google Cloud ou que não
  bate com o bundle `com.mixandmaster.drive71player`.
- **Testar no iPhone o envio para o Drive** (branch `drive-envio`; os testes automáticos usam um Drive simulado):
  permissão nova do Google, envio com a tela bloqueada, continuar depois de fechar o app e "Já estava no Drive" ao reenviar.
- **Drive × biblioteca**: estados e download com a tela bloqueada testados no iPhone em 22/12/2026. Falta só ver a
  seta laranja ("Versão nova no Drive") trocar o arquivo, quando houver uma música assim.
- **Exportação 7.1 em AAC (no pipeline de upmix)**: os M4A saem como 7.1 MPEG-B (C Lc Rc L R Ls Rs LFE).
  Se os canais 7–8 são traseiros, o iOS toca na frente. Exportar como 7.1 surround
  (ex.: `afconvert -l MPEG_7_1_C`) ou em ALAC/FLAC.
- **Pequenos**: apagar um campo na edição não volta ao valor do arquivo (só "Restaurar").

## 3. Stems (em andamento)

Ouvir uma música e ir tirando instrumentos, sem que ela vire "um monte de arquivo".

**Arquivo** (feito): `tools/octo-stems.py` converte a pasta de stems do separador (~30 FLACs,
~400 MB por música) num `"<NN> <Título> [stems].m4a"`:
- uma faixa AAC estéreo (160 kbps, `aac_at`) por stem audível; os quase mudos ficam de fora
  (médio < −50 dB ou pico < −20 dB). Religião: 32 → 25 faixas, 409 → 92 MB;
- tags e capa copiadas da música original (pelo `jobs.json` do separador), com fallback para as tags
  do próprio stem quando não há a original; erros tratados sem gerar `.m4a` pela metade;
- manifesto na tag `desc` (`itsk/desc` no AVFoundation), com o prefixo `OCTO-STEMS` + JSON:
  `{"versao":1,"grupos":[{"nome","stems":[{"id","nome","faixa","db"}]}],"descartados":[…]}`.
  `faixa` = índice entre as faixas de áudio do arquivo;
- conferido: a soma das faixas dá o mesmo volume da original (−9,3 dB), e o AVFoundation do Mac
  lê as 25 faixas, o manifesto e a capa.

**App** (feito, ainda sem teste no iPhone) — `Sources/Stems/`:
- A marca `[stems]` no nome tira o arquivo da Biblioteca, da busca e das duplicadas
  (`StemsLibrary`), como os pares `[7.1.4 …]`.
- A aba 7.1.4 virou **Estúdio**: álbuns 7.1.4 e de stems juntos, cada um com seu selo, sem seletor.
- `StemsPlayer`: player à parte (como o do 7.1.4). `AVMutableComposition` com todas as faixas +
  `AVAudioMix` com o volume de cada uma; pausa os outros players (`.stemsWillPlay`), tela bloqueada,
  mini player e mistura lembrada por música (`StemsMixStore`).
- `StemsPlayerView`: mesma cara do Tocando agora, com **Capa | Stems** na barra de baixo. Lista dos
  grupos: tocar tira/coloca, segurar deixa só ele. O ícone de controles abre uma janela com os stems
  do grupo: tocar liga/desliga, deslizar para os lados muda o volume.
- Falta: medidor de nível real por grupo (hoje o ícone só anima enquanto toca); se a troca de volume
  tiver atraso ou estalo, passar para `AVAudioEngine` com um `AVAudioPlayerNode` por faixa.

## 4. Ideias para depois

### Imagens automáticas
| Fonte | Capa de álbum | Foto de artista | Chave/conta |
|---|---|---|---|
| iTunes Search API | Sim (trocar `100x100` por `3000x3000`) | Não | Nenhuma (~20 buscas/min) |
| Deezer API | Sim | Sim (`picture_xl`) | Nenhuma |
| Apple Music API (MusicKit) | Sim | Sim | Conta paga Apple (US$ 99/ano) — não funciona com Sideloadly grátis |
| MusicBrainz + Cover Art Archive | Sim | Não | Nenhuma (pede User-Agent) |

- Foto do artista no topo da tela do artista (Deezer), em cache, trocável.
- "Completar capas que faltam" no Organizar biblioteca, para aprovar uma a uma.
- Buscar só quando o usuário pedir; salvar como capa escolhida no app para o "Restaurar" valer.

### Áudio
- **Rastreamento da cabeça no Palco** (`CMHeadphoneMotionManager`): cabeça girando, caixas paradas.
- **EQ por canal** (`AVAudioUnitEQ`).
- **Volume igual entre faixas** (ReplayGain / medição ao baixar).
- **Exportar binaural** de uma faixa 7.1 para compartilhar.
- **Mixer salvo por faixa individual** (hoje pode ser mantido entre faixas pelo nome do canal).

### Compartilhar mais código entre os players (anotado em 21/12/2026, sem data para fazer)
**Por que há três players:** cada um abre um tipo de arquivo. Biblioteca (`AudioPlayerManager`): um
arquivo com todos os canais. 7.1.4 (`Surround714Player`): dois FLACs (base de 8 canais + alturas de 4),
porque FLAC aceita no máximo 8 canais. Stems (`StemsPlayer`): um `.m4a` com uma faixa por stem. Para
quem usa, biblioteca e 7.1.4 são quase iguais (canais, Palco, mudo, solo, volume, predefinições).

**Já compartilhado:** `FullPlayerLayout`, `PlaybackClock`, `NowPlayingCenterHelper` e `PlaybackRouter`
(os três); `LiveChannelStage`, `ChannelPresetButton` e `ChannelMeter` (biblioteca e 7.1.4).

**Daria para unir, do melhor custo-benefício para o pior:**
1. **Regras do mixer** (biblioteca + 7.1.4): o `Surround714Player` reescreve mudo, solo, volume,
   predefinição e restaurar; usar o `ChannelMix`, já testado. Abre caminho para o 7.1.4 lembrar o mixer.
2. **Ligações, fone desconectado e reinício do áudio** (os três): o `Surround714Player` ainda escuta o
   iOS sozinho em `observe()`; passar para `AudioSessionLifecycleParticipant`, como os outros.
3. **Fila** (os três): só a biblioteca usa `PlaybackQueue`, que só aceita `DriveItem`. Se aceitasse
   qualquer tipo de faixa, 7.1.4 e Stems poderiam ganhar aleatório e repetir. Só vale se fizer falta.

**Manter separado:** o motor de som e o carregamento de cada um, e o mixer dos Stems (controla
instrumentos e grupos, não caixas de som).

**Ideia maior, não pedida por enquanto:** o par 7.1.4 virar uma música normal na biblioteca, com a
mesma tela e uma fila só, mantendo os dois motores por baixo. Pode haver uma pequena pausa na troca
entre uma faixa comum e uma 7.1.4.

### Importação e biblioteca
- **Extensão de compartilhamento** para mandar várias músicas de uma vez (pode não instalar com conta grátis).
- **Mover/renomear no iCloud** pelo app: decidido não fazer por enquanto (o Arquivos já faz).
- Sugerir versões também quando o título vem do nome do arquivo ("02 - Escorpião" × "Escorpião (Ao Vivo)").

### Sistema
- **Widget de "tocando agora"**: precisa de extensão + App Group; arriscado com conta grátis.
- **CarPlay**: exige permissão especial da Apple; não dá com Sideloadly.
- **Fila / tela bloqueada / Central de Controle**: já funcionam.
