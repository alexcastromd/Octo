# Octo

Player de música iOS (SwiftUI) focado em multicanal (7.1, 7.1.4, Atmos), com biblioteca offline,
Google Drive e importação pelo Compartilhar/AirDrop/Wi-Fi. Nome no iPhone: **Octo**.

## Build e branch

- **A branch principal é `main`**.
- O Mac não tem Xcode: o IPA é gerado no **GitHub Actions** ("Build iOS IPA",
  `.github/workflows/build-ipa.yml`), disparado automaticamente em *push* na `main`
  (ou manualmente via `gh workflow run build-ipa.yml --ref main`).
- Erros de compilação: `gh run view <id> --log-failed | grep "error:"`.
- O IPA sai no artefato `Octo-<versão>-<commit>-iOS-IPA` (`Octo-<versão>-<commit>.ipa`) e é instalado por Sideloadly/SideStore (conta grátis).
- Testes ("Xcode Tests", `tests.yml`, só manual): `Tests/Logica` roda no Mac com `swift test`, sem simulador
  (arquivo novo de `Sources/` testado ali precisa entrar no `Package.swift`); `Tests/Player` precisa do
  simulador e só roda marcando a opção. Preferir `Tests/Logica`; nada de `sleep` fixo nem teste de desempenho.
  Exceção: `Tests/Desempenho` só mede tempos (sem reprovar) e só roda com a opção `desempenho`.
- Projeto gerado pelo XcodeGen (`project.yml`): arquivo novo em `Sources/` entra sozinho.

## Código

- Alvo mínimo iOS 26 (`project.yml`): APIs do iOS 26 (Liquid Glass etc.) sem checagem de versão.
  Para vidro, use os helpers de `Sources/Views/OctoStyle.swift` (`octoGlass`, `octoGlassTinted`, `OctoGlassContainer`).
- Textos da interface e comentários em português do Brasil, explicando o porquê.
- Cor por álbum: `ArtworkTint.color(from:)` (cor marcante da capa) e `ArtworkTint.readable(_:dark:)`
  (versão legível para ícones/textos). Personalização em `Sources/Views/AppAppearance.swift`.
- Pendências e ideias: `docs/PLANOS.md`.
- `Arquivo/` guarda código tirado do app (player 7.1.4) e não é compilado: não editar nem usar como referência.

## Design (referência visual para agentes)

- Antes de mexer em UI, consulte `docs/design/DESIGN.md` e `docs/design/tokens.json` (cores, Liquid Glass, navegação, tipografia e componentes) e, quando presentes localmente, `docs/design/screenshots/` (PNGs Light/Dark) e `docs/design/hierarchy/` (`debugDescription`).
- Para atualizar as capturas locais a partir do último run do workflow `Design & Screenshots` sem subir imagens para o Git: `./tools/sync-design.sh` (pastas ignoradas em `.git/info/exclude`).
- Para regenerar os tokens estáticos após mudar cores, estilos ou telas: `python3 tools/extract-design.py`.
