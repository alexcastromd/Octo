#!/usr/bin/env bash
# Baixa as capturas e hierarquias do último run bem-sucedido do workflow
# `Design & Screenshots` para `docs/design/` (pastas locais ignoradas no Git).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DESIGN_DIR="$REPO_ROOT/docs/design"

if ! command -v gh >/dev/null 2>&1; then
  echo "Erro: GitHub CLI ('gh') não encontrado no PATH." >&2
  exit 1
fi

RUN_ID="$(gh run list \
  --workflow screenshots.yml \
  --branch main \
  --status success \
  --limit 1 \
  --json databaseId \
  --jq '.[0].databaseId')"

if [[ -z "$RUN_ID" || "$RUN_ID" == "null" ]]; then
  echo "Erro: nenhum run bem-sucedido de screenshots.yml encontrado na branch main." >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "Baixando Octo-Design-Bundle do run $RUN_ID..."
gh run download "$RUN_ID" -n Octo-Design-Bundle -D "$TMP_DIR"

mkdir -p "$DESIGN_DIR"
rm -rf "$DESIGN_DIR/screenshots" "$DESIGN_DIR/hierarchy"

if [[ -d "$TMP_DIR/screenshots" ]]; then
  cp -R "$TMP_DIR/screenshots" "$DESIGN_DIR/screenshots"
fi
if [[ -d "$TMP_DIR/hierarchy" ]]; then
  cp -R "$TMP_DIR/hierarchy" "$DESIGN_DIR/hierarchy"
fi

PNG_COUNT="$(find "$DESIGN_DIR/screenshots" -maxdepth 1 -name '*.png' 2>/dev/null | wc -l | tr -d ' ')"
HIER_COUNT="$(find "$DESIGN_DIR/hierarchy" -maxdepth 1 -name '*.hierarchy.txt' 2>/dev/null | wc -l | tr -d ' ')"

echo "Sincronizado do run $RUN_ID: $PNG_COUNT PNG(s) em docs/design/screenshots/ e $HIER_COUNT hierarquia(s) em docs/design/hierarchy/."
