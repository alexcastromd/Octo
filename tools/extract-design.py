#!/usr/bin/env python3
"""Extrai tokens de design, componentes SwiftUI e capturas do Octo para agentes de IA.

Gera dois arquivos no diretório de saída (padrão: `docs/design/`):
- `tokens.json`: dados estruturados (cores, tipografia, vidro, navegação, símbolos SF,
  componentes SwiftUI e índice de screenshots/hierarquias).
- `DESIGN.md`: resumo em português do Brasil pronto para leitura por agentes de IA.

Usa apenas a biblioteca padrão do Python 3.
"""

from __future__ import annotations

import argparse
import json
import re
import shutil
import sys
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


def parse_color_component(raw: str) -> int:
    """Converte um componente de cor do Assets.xcassets (hex, float 0..1 ou int 0..255)."""
    s = raw.strip()
    if s.lower().startswith("0x"):
        return max(0, min(255, int(s, 16)))
    val = float(s)
    if val <= 1.0 and "." in s:
        return max(0, min(255, round(val * 255)))
    return max(0, min(255, round(val)))


def rgb_to_hex(r: int, g: int, b: int) -> str:
    return f"#{r:02X}{g:02X}{b:02X}"


def parse_project_metadata(repo_root: Path) -> dict[str, Any]:
    """Lê nome, versão e alvo iOS do `project.yml`."""
    project_yml = repo_root / "project.yml"
    meta: dict[str, Any] = {
        "appName": "Octo",
        "iosDeploymentTarget": None,
        "marketingVersion": None,
        "buildVersion": None,
        "generatedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    }
    if not project_yml.exists():
        return meta

    text = project_yml.read_text(encoding="utf-8")
    m = re.search(r'^\s*CFBundleDisplayName:\s*"?([^"\n]+)"?', text, re.MULTILINE)
    if m:
        meta["appName"] = m.group(1).strip()
    m = re.search(r'^\s*iOS:\s*"([^"]+)"', text, re.MULTILINE)
    if m:
        meta["iosDeploymentTarget"] = m.group(1).strip()
    m = re.search(r'^\s*MARKETING_VERSION:\s*"([^"]+)"', text, re.MULTILINE)
    if m:
        meta["marketingVersion"] = m.group(1).strip()
    m = re.search(r'^\s*CURRENT_PROJECT_VERSION:\s*"([^"]+)"', text, re.MULTILINE)
    if m:
        meta["buildVersion"] = m.group(1).strip()
    return meta


def parse_accent_color(repo_root: Path) -> dict[str, Any]:
    """Lê `AccentColor.colorset/Contents.json` (Light e Dark)."""
    path = repo_root / "Sources" / "Assets.xcassets" / "AccentColor.colorset" / "Contents.json"
    result: dict[str, Any] = {"source": "Sources/Assets.xcassets/AccentColor.colorset/Contents.json"}
    if not path.exists():
        return result

    data = json.loads(path.read_text(encoding="utf-8"))
    for entry in data.get("colors", []):
        appearances = entry.get("appearances", [])
        is_dark = any(
            a.get("appearance") == "luminosity" and a.get("value") == "dark"
            for a in appearances
        )
        key = "dark" if is_dark else "light"
        color = entry.get("color", {})
        comps = color.get("components", {})
        r = parse_color_component(str(comps.get("red", "0")))
        g = parse_color_component(str(comps.get("green", "0")))
        b = parse_color_component(str(comps.get("blue", "0")))
        a = float(comps.get("alpha", "1"))
        result[key] = {
            "hex": rgb_to_hex(r, g, b),
            "rgb": [r, g, b],
            "alpha": round(a, 3),
            "colorSpace": color.get("color-space", "srgb"),
        }
    return result


def extract_preceding_doc(lines: list[str], idx: int) -> str | None:
    """Retorna a primeira linha do comentário `///` imediatamente acima da linha `idx`."""
    doc_lines: list[str] = []
    j = idx - 1
    while j >= 0:
        stripped = lines[j].strip()
        if stripped.startswith("///"):
            doc_lines.append(stripped[3:].strip())
            j -= 1
        elif stripped == "" and not doc_lines:
            break
        elif stripped.startswith("@"):
            j -= 1
        else:
            break
    if not doc_lines:
        return None
    doc_lines.reverse()
    return doc_lines[0] if doc_lines[0] else None


def parse_studio_theme(repo_root: Path) -> list[dict[str, Any]]:
    """Lê todos os `static let` de cor em `Sources/Views/StudioTheme.swift`."""
    path = repo_root / "Sources" / "Views" / "StudioTheme.swift"
    if not path.exists():
        return []

    text = path.read_text(encoding="utf-8")
    enum_match = re.search(r"enum\s+StudioTheme\s*\{", text)
    if not enum_match:
        return []

    # Isola o corpo do enum StudioTheme por contagem de chaves.
    start = enum_match.end() - 1
    depth = 0
    end = len(text)
    for i in range(start, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                end = i
                break

    body = text[start : end + 1]
    lines = body.splitlines()
    tokens: list[dict[str, Any]] = []

    rgb_re = re.compile(
        r"static\s+let\s+(\w+)\s*=\s*Color\(\s*red:\s*([0-9.]+),\s*green:\s*([0-9.]+),\s*blue:\s*([0-9.]+)(?:,\s*opacity:\s*([0-9.]+))?\s*\)"
    )
    mono_re = re.compile(
        r"static\s+let\s+(\w+)\s*=\s*Color\.(white|black)\.opacity\(\s*([0-9.]+)\s*\)"
    )

    for idx, line in enumerate(lines):
        m = rgb_re.search(line)
        if m:
            name = m.group(1)
            r = round(float(m.group(2)) * 255)
            g = round(float(m.group(3)) * 255)
            b = round(float(m.group(4)) * 255)
            a = float(m.group(5)) if m.group(5) is not None else 1.0
            value = rgb_to_hex(r, g, b) if a == 1.0 else f"rgba({r}, {g}, {b}, {a:g})"
            tokens.append(
                {
                    "name": name,
                    "hex": rgb_to_hex(r, g, b),
                    "value": value,
                    "alpha": round(a, 3),
                    "description": extract_preceding_doc(lines, idx),
                }
            )
            continue

        m = mono_re.search(line)
        if m:
            name = m.group(1)
            base = 255 if m.group(2) == "white" else 0
            a = float(m.group(3))
            tokens.append(
                {
                    "name": name,
                    "hex": rgb_to_hex(base, base, base),
                    "value": f"rgba({base}, {base}, {base}, {a:g})",
                    "alpha": round(a, 3),
                    "description": extract_preceding_doc(lines, idx),
                }
            )

    return tokens


def parse_app_appearance(repo_root: Path) -> dict[str, Any]:
    """Lê `AppAccent` e `PlayerBackgroundStyle` em `Sources/Views/AppAppearance.swift`."""
    path = repo_root / "Sources" / "Views" / "AppAppearance.swift"
    info: dict[str, Any] = {
        "defaultCustomHex": None,
        "appAccents": [],
        "playerBackgroundStyles": [],
    }
    if not path.exists():
        return info

    text = path.read_text(encoding="utf-8")

    m_hex = re.search(r'static\s+let\s+defaultCustomHex\s*=\s*"([^"]+)"', text)
    if m_hex:
        info["defaultCustomHex"] = m_hex.group(1)

    accent_block = re.search(r"enum\s+AppAccent\s*:.*?\{(.*?)^\}", text, re.DOTALL | re.MULTILINE)
    if accent_block:
        ab = accent_block.group(1)
        cases_match = re.search(r"^\s*case\s+([a-zA-Z0-9_, \t]+)", ab, re.MULTILINE)
        case_names = (
            [c.strip() for c in cases_match.group(1).split(",") if c.strip()]
            if cases_match
            else []
        )
        labels = dict(re.findall(r'case\s+\.(\w+):\s*return\s*"([^"]+)"', ab))
        info["appAccents"] = [
            {"id": c, "label": labels.get(c, c)} for c in case_names
        ]

    bg_block = re.search(
        r"enum\s+PlayerBackgroundStyle\s*:.*?\{(.*?)^\}", text, re.DOTALL | re.MULTILINE
    )
    if bg_block:
        bb = bg_block.group(1)
        cases_match = re.search(r"^\s*case\s+([a-zA-Z0-9_, \t]+)", bb, re.MULTILINE)
        case_names = (
            [c.strip() for c in cases_match.group(1).split(",") if c.strip()]
            if cases_match
            else []
        )
        labels = dict(re.findall(r'case\s+\.(\w+):\s*return\s*"([^"]+)"', bb))
        info["playerBackgroundStyles"] = [
            {"id": c, "label": labels.get(c, c)} for c in case_names
        ]

    return info


def parse_materials_and_effects(repo_root: Path, player_backgrounds: list[dict[str, str]]) -> dict[str, Any]:
    """Extrai helpers de Liquid Glass de `OctoStyle.swift` e fundos de `ArtworkTint.swift`."""
    glass_helpers: list[dict[str, Any]] = []
    octo_style = repo_root / "Sources" / "Views" / "OctoStyle.swift"
    if octo_style.exists():
        lines = octo_style.read_text(encoding="utf-8").splitlines()
        targets = ("octoGlass", "octoGlassTinted", "OctoGlassContainer")
        for idx, line in enumerate(lines):
            for name in targets:
                if re.search(rf"\b(?:func|struct)\s+{name}\b", line):
                    glass_helpers.append(
                        {
                            "name": name,
                            "source": "Sources/Views/OctoStyle.swift",
                            "line": idx + 1,
                            "description": extract_preceding_doc(lines, idx),
                        }
                    )

    artwork_views: list[dict[str, Any]] = []
    artwork_tint = repo_root / "Sources" / "Views" / "ArtworkTint.swift"
    if artwork_tint.exists():
        lines = artwork_tint.read_text(encoding="utf-8").splitlines()
        targets = ("ArtworkTintBackground", "ArtworkSolidBackground", "ArtworkBlurBackground")
        for idx, line in enumerate(lines):
            for name in targets:
                if re.search(rf"\bstruct\s+{name}\b", line):
                    artwork_views.append(
                        {
                            "name": name,
                            "source": "Sources/Views/ArtworkTint.swift",
                            "line": idx + 1,
                            "description": extract_preceding_doc(lines, idx),
                        }
                    )

    return {
        "liquidGlassHelpers": glass_helpers,
        "playerBackgrounds": player_backgrounds,
        "artworkBackgroundViews": artwork_views,
    }


def parse_navigation(repo_root: Path) -> dict[str, Any]:
    """Lê as abas e players fullScreenCover em `Sources/Views/ContentView.swift`."""
    path = repo_root / "Sources" / "Views" / "ContentView.swift"
    nav: dict[str, Any] = {"tabs": [], "fullScreenCovers": [], "bottomAccessory": None}
    if not path.exists():
        return nav

    text = path.read_text(encoding="utf-8")

    # Abas com forçamento de modo escuro (.preferredColorScheme(selectedTab == X ? .dark : nil))
    forced_dark_values = {
        int(v)
        for v in re.findall(
            r"preferredColorScheme\(\s*selectedTab\s*==\s*(\d+)\s*\?\s*\.dark\s*:\s*nil\s*\)",
            text,
        )
    }

    tab_re = re.compile(
        r'Tab\(\s*"([^"]+)"\s*,\s*systemImage:\s*"([^"]+)"\s*,\s*value:\s*(\d+)(?:\s*,\s*role:\s*(\.\w+))?\s*\)\s*\{\s*(\w+)\s*\('
    )
    for m in tab_re.finditer(text):
        label, symbol, value_str, role, root_view = m.groups()
        value = int(value_str)
        nav["tabs"].append(
            {
                "label": label,
                "systemImage": symbol,
                "value": value,
                "role": role,
                "forcedDark": value in forced_dark_values,
                "rootView": root_view,
            }
        )

    cover_re = re.compile(
        r"\.fullScreenCover\(isPresented:\s*\$(\w+)\)\s*\{\s*NavigationStack\s*\{\s*(\w+)\s*\("
    )
    for m in cover_re.finditer(text):
        binding, view_name = m.groups()
        nav["fullScreenCovers"].append({"state": binding, "view": view_name})

    if "PlayerTabAccessoryModifier" in text:
        nav["bottomAccessory"] = {
            "modifier": "PlayerTabAccessoryModifier",
            "behavior": ".tabBarMinimizeBehavior(.onScrollDown)",
            "players": ["Surround714MiniBar", "StemsMiniBar", "MiniPlayerBar"],
        }

    return nav


def extract_balanced_call(text: str, open_paren_idx: int) -> str | None:
    """Extrai conteúdo entre parênteses balanceados a partir do índice de `(`."""
    depth = 0
    for i in range(open_paren_idx, len(text)):
        ch = text[i]
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return text[open_paren_idx + 1 : i].strip()
    return None


def scan_views_and_stems(repo_root: Path) -> dict[str, Any]:
    """Escaneia `Sources/Views/` e `Sources/Stems/` para tipografia, SF Symbols e componentes."""
    dirs = [repo_root / "Sources" / "Views", repo_root / "Sources" / "Stems"]
    font_counter: Counter[str] = Counter()
    symbols: set[str] = set()
    components: list[dict[str, Any]] = []

    font_start_re = re.compile(r"\.font\(")
    symbol_patterns = [
        re.compile(r'systemName:\s*"([a-zA-Z0-9._-]+)"'),
        re.compile(r'systemImage:\s*"([a-zA-Z0-9._-]+)"'),
        re.compile(r'Image\(\s*systemName:\s*"([a-zA-Z0-9._-]+)"\s*\)'),
        re.compile(r'icon:\s*"([a-zA-Z0-9._-]+)"'),
    ]
    struct_re = re.compile(
        r"^\s*(?:private\s+|fileprivate\s+|internal\s+|public\s+)?struct\s+(\w+)\s*(?:<[^>]+>)?\s*:\s*([^{]+)\{"
    )

    swift_files: list[Path] = []
    for d in dirs:
        if d.exists():
            swift_files.extend(sorted(d.rglob("*.swift")))

    for path in swift_files:
        rel_path = path.relative_to(repo_root).as_posix()
        text = path.read_text(encoding="utf-8")
        lines = text.splitlines()

        for m in font_start_re.finditer(text):
            content = extract_balanced_call(text, m.end() - 1)
            if content:
                normalized = re.sub(r"\s+", " ", content)
                font_counter[normalized] += 1

        for pat in symbol_patterns:
            for sym in pat.findall(text):
                # Ignora interpolação ou nomes puramente maiúsculos/improváveis
                if "." in sym or sym.islower():
                    symbols.add(sym)

        for idx, line in enumerate(lines):
            sm = struct_re.match(line)
            if not sm:
                continue
            name, conformances_raw = sm.group(1), sm.group(2)
            conformances = [c.strip().split("<")[0] for c in conformances_raw.split(",")]
            kind = None
            if "ViewModifier" in conformances:
                kind = "ViewModifier"
            elif "View" in conformances:
                kind = "View"
            if kind:
                components.append(
                    {
                        "name": name,
                        "kind": kind,
                        "path": rel_path,
                        "line": idx + 1,
                        "description": extract_preceding_doc(lines, idx),
                    }
                )

    typography = [
        {"style": style, "count": count}
        for style, count in font_counter.most_common()
    ]

    return {
        "typography": typography,
        "sfSymbols": sorted(symbols),
        "components": components,
    }


def collect_captures(
    screenshots_dir: Path | None,
    output_dir: Path,
    copy_captures: bool,
) -> list[dict[str, Any]]:
    """Indexa (e opcionalmente copia) arquivos `.png` e `.hierarchy.txt`."""
    if not screenshots_dir or not screenshots_dir.exists():
        return []

    pngs = {p.stem: p for p in sorted(screenshots_dir.rglob("*.png"))}
    hierarchies: dict[str, Path] = {}
    for p in sorted(screenshots_dir.rglob("*.hierarchy.txt")):
        stem = p.name[: -len(".hierarchy.txt")]
        hierarchies[stem] = p

    all_names = sorted(set(pngs.keys()) | set(hierarchies.keys()))
    if not all_names:
        return []

    dest_png_dir = output_dir / "screenshots"
    dest_hier_dir = output_dir / "hierarchy"
    if copy_captures:
        dest_png_dir.mkdir(parents=True, exist_ok=True)
        dest_hier_dir.mkdir(parents=True, exist_ok=True)

    captures: list[dict[str, Any]] = []
    for name in all_names:
        entry: dict[str, Any] = {"screen": name, "screenshot": None, "hierarchy": None}
        if name in pngs:
            src = pngs[name]
            if copy_captures:
                dst = dest_png_dir / src.name
                if src.resolve() != dst.resolve():
                    shutil.copy2(src, dst)
                entry["screenshot"] = f"screenshots/{src.name}"
            else:
                entry["screenshot"] = src.as_posix()
        if name in hierarchies:
            src = hierarchies[name]
            if copy_captures:
                dst = dest_hier_dir / src.name
                if src.resolve() != dst.resolve():
                    shutil.copy2(src, dst)
                entry["hierarchy"] = f"hierarchy/{src.name}"
            else:
                entry["hierarchy"] = src.as_posix()
        captures.append(entry)

    return captures


def render_design_md(tokens: dict[str, Any]) -> str:
    """Gera o documento `DESIGN.md` em português do Brasil para agentes de IA."""
    meta = tokens["metadata"]
    colors = tokens["colors"]
    accent = colors["accentColor"]
    studio_theme = colors["studioTheme"]
    app_accents = colors["appAccents"]
    materials = tokens["materialsAndEffects"]
    nav = tokens["navigation"]
    typography = tokens["typography"]
    components = tokens["components"]
    captures = tokens["captures"]
    sf_symbols = tokens["sfSymbols"]

    studio_bg = next((c["hex"] for c in studio_theme if c["name"] == "background"), "#0E1013")

    lines: list[str] = [
        f"# Design System — {meta['appName']}",
        "",
        "> Gerado automaticamente por `tools/extract-design.py`. Não edite manualmente; rode o script após alterar cores, estilos ou telas.",
        "",
        f"- **Alvo mínimo:** iOS {meta.get('iosDeploymentTarget') or '—'} (APIs nativas como Liquid Glass sem checagem de versão)",
        f"- **Versão:** {meta.get('marketingVersion') or '—'} (build {meta.get('buildVersion') or '—'})",
        f"- **Gerado em:** `{meta['generatedAt']}`",
        "",
        "## 1. Identidade visual e temas",
        "",
        "- **Biblioteca / Fontes / Ajustes / Buscar:** seguem a aparência do sistema (Light/Dark) com a cor de destaque configurável em Ajustes (`AppAccent`).",
        f"- **Estúdio:** sempre em modo escuro, em grafite profundo (`{studio_bg}`), diferenciando-se imediatamente da Biblioteca sem fugir do visual nativo do iOS.",
        "- **Players em tela cheia:** os modos *Capa desfocada* e *Cor do álbum* forçam modo escuro (`octoDarkPlayer`); apenas o modo *Simples* acompanha o sistema.",
        "",
        "## 2. Cores",
        "",
        "### AccentColor (Assets.xcassets)",
        "",
        "| Aparência | Hex | RGB | Alpha |",
        "|---|---|---|---|",
    ]

    for mode, label in (("light", "Claro"), ("dark", "Escuro")):
        if mode in accent:
            c = accent[mode]
            rgb = ", ".join(str(x) for x in c["rgb"])
            lines.append(f"| {label} | `{c['hex']}` | `rgb({rgb})` | `{c['alpha']}` |")

    lines.extend(
        [
            "",
            "### StudioTheme (`Sources/Views/StudioTheme.swift`)",
            "",
            "| Token | Valor | Descrição |",
            "|---|---|---|",
        ]
    )
    for c in studio_theme:
        desc = c.get("description") or "—"
        lines.append(f"| `{c['name']}` | `{c['value']}` | {desc} |")

    accent_list = ", ".join(f"`{a['id']}` ({a['label']})" for a in app_accents)
    bg_list = ", ".join(f"`{b['id']}` ({b['label']})" for b in materials["playerBackgrounds"])

    lines.extend(
        [
            "",
            "### Paleta de destaque (`AppAccent` em `Sources/Views/AppAppearance.swift`)",
            "",
            f"Opções disponíveis: {accent_list}.",
            f"Cor personalizada padrão: `{colors.get('defaultCustomHex') or '—'}`.",
            "",
            "## 3. Materiais, Liquid Glass e fundos dinâmicos",
            "",
            "### Helpers de Liquid Glass (`Sources/Views/OctoStyle.swift`)",
            "",
            "| Helper | Uso |",
            "|---|---|",
        ]
    )
    for h in materials["liquidGlassHelpers"]:
        desc = h.get("description") or "—"
        lines.append(f"| `{h['name']}` (L{h['line']}) | {desc} |")

    lines.extend(
        [
            "",
            "### Fundos do player e extração de cor da capa",
            "",
            f"- **Estilos (`PlayerBackgroundStyle`):** {bg_list}.",
        ]
    )
    for av in materials["artworkBackgroundViews"]:
        desc = av.get("description") or "—"
        lines.append(f"- **`{av['name']}`** (`{av['source']}:L{av['line']}`): {desc}")

    lines.extend(
        [
            "",
            "## 4. Navegação",
            "",
            "| Ordem | Aba | SF Symbol | View raiz | Modo / Papel |",
            "|---|---|---|---|---|",
        ]
    )
    for idx, tab in enumerate(nav["tabs"], start=1):
        notes = []
        if tab.get("forcedDark"):
            notes.append("Sempre escuro")
        if tab.get("role"):
            notes.append(f"`role: {tab['role']}`")
        notes_str = ", ".join(notes) if notes else "Sistema"
        lines.append(
            f"| {idx} | {tab['label']} | `{tab['systemImage']}` | `{tab['rootView']}` | {notes_str} |"
        )

    if nav.get("bottomAccessory"):
        ba = nav["bottomAccessory"]
        players = ", ".join(f"`{p}`" for p in ba["players"])
        lines.append(
            f"\n- **Mini player (acessório inferior):** `{ba['modifier']}` ({ba['behavior']}) — {players}."
        )
    if nav.get("fullScreenCovers"):
        covers = ", ".join(f"`{c['view']}`" for c in nav["fullScreenCovers"])
        lines.append(f"- **Telas em tela cheia (`fullScreenCover`):** {covers}.")

    lines.extend(
        [
            "",
            "## 5. Tipografia (`.font(...)` mais frequentes)",
            "",
            "| Estilo | Ocorrências |",
            "|---|---|",
        ]
    )
    for item in typography[:25]:
        style = item["style"].replace("|", "\\|")
        lines.append(f"| `{style}` | {item['count']} |")

    lines.extend(
        [
            "",
            f"Total de padrões de fonte distintos: **{len(typography)}**. SF Symbols únicos encontrados: **{len(sf_symbols)}** (lista completa em `tokens.json`).",
            "",
            "## 6. Componentes e telas SwiftUI",
            "",
            "| Componente | Tipo | Arquivo | Descrição |",
            "|---|---|---|---|",
        ]
    )
    for comp in components:
        desc = (comp.get("description") or "—").replace("|", "\\|")
        lines.append(
            f"| `{comp['name']}` | {comp['kind']} | `{comp['path']}:{comp['line']}` | {desc} |"
        )

    lines.extend(["", "## 7. Capturas e árvores de acessibilidade", ""])
    if captures:
        lines.extend(
            [
                "| Tela | Screenshot | Hierarquia (`debugDescription`) |",
                "|---|---|---|",
            ]
        )
        for cap in captures:
            shot = f"[`{cap['screenshot']}`]({cap['screenshot']})" if cap["screenshot"] else "—"
            hier = f"[`{cap['hierarchy']}`]({cap['hierarchy']})" if cap["hierarchy"] else "—"
            lines.append(f"| `{cap['screen']}` | {shot} | {hier} |")
    else:
        lines.append(
            "Nenhuma captura incluída nesta execução. No GitHub Actions, o workflow `Design & Screenshots` (`xcode-27`) gera o pacote completo (`Octo-Design-Bundle`) com PNGs e hierarquias em modo claro e escuro."
        )

    lines.append("")
    return "\n".join(lines)


def main() -> int:
    default_root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(
        description="Extrai design tokens, componentes SwiftUI e índice de capturas do Octo."
    )
    parser.add_argument("--repo-root", type=Path, default=default_root)
    parser.add_argument("--output-dir", type=Path, default=None)
    parser.add_argument("--screenshots-dir", type=Path, default=None)
    parser.add_argument("--copy-captures", action="store_true")
    args = parser.parse_args()

    repo_root = args.repo_root.resolve()
    output_dir = (args.output_dir or (repo_root / "docs" / "design")).resolve()
    screenshots_dir = args.screenshots_dir.resolve() if args.screenshots_dir else None

    output_dir.mkdir(parents=True, exist_ok=True)

    metadata = parse_project_metadata(repo_root)
    accent_color = parse_accent_color(repo_root)
    studio_theme = parse_studio_theme(repo_root)
    appearance = parse_app_appearance(repo_root)
    materials = parse_materials_and_effects(repo_root, appearance["playerBackgroundStyles"])
    navigation = parse_navigation(repo_root)
    scanned = scan_views_and_stems(repo_root)
    captures = collect_captures(screenshots_dir, output_dir, args.copy_captures)

    tokens: dict[str, Any] = {
        "metadata": metadata,
        "colors": {
            "accentColor": accent_color,
            "studioTheme": studio_theme,
            "appAccents": appearance["appAccents"],
            "defaultCustomHex": appearance["defaultCustomHex"],
        },
        "materialsAndEffects": materials,
        "navigation": navigation,
        "typography": scanned["typography"],
        "sfSymbols": scanned["sfSymbols"],
        "components": scanned["components"],
        "captures": captures,
    }

    tokens_path = output_dir / "tokens.json"
    design_md_path = output_dir / "DESIGN.md"

    tokens_path.write_text(json.dumps(tokens, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    design_md_path.write_text(render_design_md(tokens), encoding="utf-8")

    print(f"Tokens salvos em: {tokens_path}")
    print(f"DESIGN.md salvo em: {design_md_path}")
    print(
        f"Resumo: {len(studio_theme)} cores StudioTheme, "
        f"{len(appearance['appAccents'])} AppAccents, "
        f"{len(navigation['tabs'])} abas, "
        f"{len(scanned['components'])} componentes, "
        f"{len(scanned['sfSymbols'])} SF Symbols, "
        f"{len(captures)} capturas."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
