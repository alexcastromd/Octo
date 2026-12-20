# Octo (Drive71Player)

Player de música nativo para iPhone (**iOS 26+**, SwiftUI) focado em áudio multicanal (**5.1, 7.1, 7.1.4 e Dolby Atmos / E-AC-3 JOC**), biblioteca offline, streaming do **Google Drive**, importação via **Arquivos / iCloud Drive, Compartilhar, AirDrop e servidor Wi-Fi**, e **Estúdio** para álbuns 7.1.4 e **Stems** multifaixa.

## Principais recursos

- **Reprodução multicanal e Áudio Espacial**: detecção real do layout de canais em FLAC, ALAC, WAV, M4A e Dolby Atmos (E-AC-3 JOC via caixa `dec3`), suporte nativo a Áudio Espacial nos AirPods e reprodução contínua sem pausa entre faixas (*gapless* via `AVQueuePlayer`).
- **Mixer por canal e Palco**: controles de *mute*, *solo* e ganho por canal, com visualização de palco e opção para manter a mixagem entre faixas pelo nome do canal.
- **Estúdio (7.1.4 e Stems)**: suporte a pares de arquivos `7.1.4` (`[7.1.4 base]` / `[7.1.4 alturas]`) e arquivos `[stems].m4a` multifaixa gerados com `tools/octo-stems.py`, com controle de volume, *mute* e *solo* por grupo e por stem.
- **Biblioteca offline e organização**: importação por Arquivos/iCloud Drive (pastas vinculadas), menu Compartilhar, AirDrop ou upload pelo navegador via Wi-Fi local; edição de metadados e capas no app (com busca no iTunes e Deezer) sem alterar os arquivos originais; comparação A/B entre versões; detecção de faixas gêmeas/duplicadas; e integração com **Siri e Atalhos** (`AppIntents`).

## 1. Gerar o `.ipa` grátis no GitHub Actions (sem Xcode no Mac)

1. Crie um repositório no seu GitHub (pode ser **privado** — com cota mensal grátis em macOS — ou **público**, ilimitado).
2. Suba o conteúdo desta pasta `Octo` para o repositório:
   ```bash
   cd "Octo"
   git init -b main
   git add .
   git commit -m "Initial public release of Octo"
   git remote add origin https://github.com/SEU_USUARIO/Octo.git
   git push -u origin main
   ```
3. Abra a aba **Actions** no GitHub → selecione **Build iOS IPA** (`.github/workflows/build-ipa.yml`). O build roda automaticamente em *push* na branch padrão (`main`/`master`) ou pode ser disparado manualmente via **Run workflow** em qualquer branch.
4. Ao finalizar, baixe o artefato **`Drive71Player-iOS-IPA`** e extraia o arquivo **`Drive71Player.ipa`**.

## 2. Instalar no iPhone (sem Xcode)

Use um dos instaladores abaixo (funcionam inclusive em Macs mais antigos ou Windows):
- **Sideloadly** (mais simples): conecte o iPhone no cabo, arraste `Drive71Player.ipa`, informe seu Apple ID e clique em **Start**.
- **SideStore / AltStore**: importe o `Drive71Player.ipa` direto no app do iPhone (o SideStore renova os 7 dias automaticamente pelo Wi-Fi).
- No iPhone, vá em **Ajustes → Geral → Gestão de VPN e Dispositivo** e confie no seu perfil de desenvolvedor.

## 3. Conectar ao seu Google Drive (opcional, 1 única vez)

Se quiser reproduzir ou baixar faixas direto do Google Drive:

1. Acesse o [Google Cloud Console](https://console.cloud.google.com/) e selecione (ou crie) um projeto.
2. Em **APIs e Serviços → Biblioteca**, ative a **Google Drive API**.
3. Em **APIs e Serviços → Tela de permissão OAuth**:
   - Tipo: **Externo** (em modo Teste)
   - Adicione seu e-mail do Google em **Usuários de teste**.
4. Em **APIs e Serviços → Credenciais → Criar credenciais → ID do cliente OAuth**:
   - Tipo de aplicativo: **iOS**
   - ID do pacote (Bundle ID): `com.mixandmaster.drive71player`
5. Copie o **ID do cliente** gerado (`xxxx.apps.googleusercontent.com`).
6. No app **Octo** no iPhone:
   - Abra a aba **Ajustes**
   - Cole o **Client ID** e toque em **Entrar com Google Drive**.

## 4. Empacotar stems para o Estúdio (`tools/octo-stems.py`)

O script [`tools/octo-stems.py`](tools/octo-stems.py) converte uma pasta de stems (FLAC/WAV/AIFF) de uma música ou álbum inteiro em arquivos `<NN> <Título> [stems].m4a` multifaixa prontos para o Estúdio, preservando tags e capa e descartando stems praticamente mudos.

Requer `ffmpeg` e `ffprobe` no `PATH` (no macOS usa automaticamente o encoder AAC da Apple, `aac_at`, quando disponível):

```bash
python3 tools/octo-stems.py "~/Music/Meu Album [Stems]"
python3 tools/octo-stems.py "…/01 Faixa" -o ~/Desktop/stems --kbps 192
python3 tools/octo-stems.py "PASTA" --simular   # apenas mede e mostra o que faria
```
