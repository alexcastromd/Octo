#!/usr/bin/env python3
"""Converte uma pasta de stems (FLAC/WAV) num arquivo só para o Octo.

Por quê: cada música vem como ~30 FLACs (quase 400 MB). O Octo quer uma faixa
que se comporte como música: um .m4a com uma faixa AAC por stem audível, as
tags e a capa da música original e um manifesto que diz a que grupo cada stem
pertence. Stems quase mudos ficam de fora (nesses separadores sobra muito
"instrumento" que a música nem tem).

Uso:
  python3 tools/octo-stems.py "~/Music/Meu Album [Stems]"
  python3 tools/octo-stems.py "…/01 Faixa" -o ~/Desktop/stems --kbps 192
  python3 tools/octo-stems.py PASTA --simular      # só mostra o que faria

A entrada pode ser a pasta de UMA música (com os .flac dentro) ou a do álbum
(com uma subpasta por música). Se houver um jobs.json do separador ao lado, a
música original é usada para copiar tags e capa.

Saída: "<NN> <Título> [stems].m4a". A marca [stems] no nome segue a mesma
ideia do "[7.1.4 base]": é por ela que o app separa esses arquivos da
Biblioteca e manda para o Estúdio.

Precisa do ffmpeg/ffprobe no PATH (usa o AAC da Apple, aac_at, quando há).
"""

from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path

AUDIO_EXT = {".flac", ".wav", ".aif", ".aiff"}
MANIFEST_TAG = "OCTO-STEMS"
MANIFEST_VERSION = 1

# Nome de cada stem na interface (os ids vêm do fim do nome do arquivo:
# "..._mt_162_lead-vocal.flac" -> "lead-vocal").
NOMES = {
    "lead-vocal": "Voz principal", "vocals": "Outras vozes", "back-vocal": "Backing vocals",
    "choir": "Coro",
    "drums": "Bateria (resto)", "kick": "Bumbo", "snare": "Caixa", "hh": "Chimbal",
    "hihat": "Chimbal", "toms": "Tons", "cymbals": "Pratos", "ride": "Prato de condução",
    "crash": "Prato de ataque",
    "percussion": "Percussão", "congas": "Congas", "bongos": "Bongôs", "tambourine": "Pandeirola",
    "shaker": "Chocalho", "triangle": "Triângulo", "timpani": "Tímpanos", "bells": "Sinos",
    "glockenspiel": "Glockenspiel", "marimba": "Marimba", "vibraphone": "Vibrafone",
    "xylophone": "Xilofone",
    "bass": "Baixo", "electric-bass": "Baixo elétrico", "double-bass": "Contrabaixo",
    "synth-bass": "Baixo synth",
    "guitar": "Outras guitarras", "electric-guitar": "Guitarra", "acoustic-guitar": "Violão",
    "banjo": "Banjo", "ukulele": "Ukulele", "mandolin": "Bandolim", "dobro": "Dobro",
    "sitar": "Cítara", "lute": "Alaúde",
    "keys": "Teclado", "organ": "Órgão", "digital-piano": "Piano digital", "piano": "Piano",
    "synth": "Synth", "pad": "Pad", "harpsichord": "Cravo", "accordion": "Acordeão",
    "strings": "Cordas", "bowed-strings": "Cordas friccionadas", "violin": "Violino",
    "viola": "Viola", "cello": "Violoncelo", "harp": "Harpa",
    "wind": "Sopros", "brass": "Metais", "trumpet": "Trompete", "trombone": "Trombone",
    "horn": "Trompa", "french-horn": "Trompa", "tuba": "Tuba", "sax": "Saxofone",
    "saxophone": "Saxofone", "flute": "Flauta", "woodwind": "Madeiras", "clarinet": "Clarinete",
    "oboe": "Oboé", "bassoon": "Fagote", "harmonica": "Gaita",
    "other": "Outros instrumentos",
}

# Grupos na ordem em que aparecem no app. Stem desconhecido cai em "Outros".
GRUPOS = [
    ("Voz principal", ["lead-vocal", "vocals"]),
    ("Backing vocals", ["back-vocal", "choir"]),
    ("Bateria", ["drums", "kick", "snare", "hh", "hihat", "toms", "cymbals", "ride", "crash"]),
    ("Percussão", ["percussion", "congas", "bongos", "tambourine", "shaker", "triangle", "timpani",
                   "bells", "glockenspiel", "marimba", "vibraphone", "xylophone"]),
    ("Baixo", ["bass", "electric-bass", "double-bass", "synth-bass"]),
    ("Guitarras", ["guitar", "electric-guitar", "acoustic-guitar", "banjo", "ukulele", "mandolin",
                   "dobro", "sitar", "lute"]),
    ("Teclados e synth", ["keys", "organ", "digital-piano", "piano", "synth", "pad",
                          "harpsichord", "accordion"]),
    ("Cordas e sopros", ["strings", "bowed-strings", "violin", "viola", "cello", "harp", "wind",
                         "brass", "trumpet", "trombone", "horn", "french-horn", "tuba", "sax",
                         "saxophone", "flute", "woodwind", "clarinet", "oboe", "bassoon",
                         "harmonica"]),
]
GRUPO_DE = {sid: nome for nome, ids in GRUPOS for sid in ids}


@dataclass
class Stem:
    path: Path
    sid: str
    # 2, 3… quando a pasta tem mais de um arquivo com o mesmo tipo (dois "_guitar"):
    # o app guarda o volume de cada stem pelo id, então ids repetidos prenderiam os sliders.
    repeticao: int = 1
    mean_db: float = -99.0
    max_db: float = -99.0
    erro: str | None = None

    @property
    def uid(self) -> str:
        return self.sid if self.repeticao == 1 else f"{self.sid}-{self.repeticao}"

    @property
    def nome(self) -> str:
        base = NOMES.get(self.sid, self.sid.replace("-", " ").capitalize())
        return base if self.repeticao == 1 else f"{base} {self.repeticao}"

    @property
    def grupo(self) -> str:
        return GRUPO_DE.get(self.sid, "Outros")


@dataclass
class Musica:
    pasta: Path
    stems: list[Stem] = field(default_factory=list)
    fonte: Path | None = None


def run(cmd: list[str]) -> subprocess.CompletedProcess:
    # errors="replace": tag antiga com bytes inválidos em UTF-8 aparece no stderr do
    # ffmpeg e, com a decodificação estrita, derrubaria o script.
    return subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")


def stem_id(path: Path) -> str:
    # O separador põe o tipo depois do último "_" (os tipos usam hífen, nunca "_").
    return path.stem.rsplit("_", 1)[-1].lower()


def medir(stem: Stem) -> Stem:
    """Volume médio e de pico (volumedetect) para decidir se o stem é audível."""
    # Mede só a primeira faixa de áudio, a mesma que vai para o .m4a.
    r = run(["ffmpeg", "-hide_banner", "-nostats", "-i", str(stem.path), "-map", "0:a:0",
             "-af", "volumedetect", "-f", "null", "-"])
    if r.returncode != 0:
        # Sem isso um stem ilegível ficaria com -99 dB e sairia calado como "mudo".
        # O stderr começa com a descrição da entrada ("Input #0…") e termina com progresso e
        # um genérico "Conversion failed!": a causa é a primeira linha que fala em erro; sem
        # nenhuma, a última que sobra. Tira o prefixo "[af#0:0 @ 0x…]" do ffmpeg.
        linhas = [re.sub(r"^\[[^\]]*\]\s*", "", l.strip()) for l in r.stderr.splitlines()]
        linhas = [l for l in linhas if l and not l.startswith(("Conversion failed", "size="))]
        causa = [l for l in linhas
                 if re.search(r"Invalid|[Ee]rror|No such file|denied|matches no streams|does not contain", l)]
        stem.erro = causa[0] if causa else (linhas[-1] if linhas else "ffmpeg falhou")
        return stem
    for linha in r.stderr.splitlines():
        m = re.search(r"(mean|max)_volume:\s*([+-]?[\d.]+|-inf) dB", linha)
        if m:
            v = -99.0 if m.group(2) == "-inf" else float(m.group(2))
            if m.group(1) == "mean":
                stem.mean_db = v
            else:
                stem.max_db = v
    return stem


def achar_fonte(pasta: Path) -> Path | None:
    """A música original (para tags e capa), pelo jobs.json que o separador deixa no álbum."""
    jobs = pasta.parent / "jobs.json"
    if not jobs.exists():
        return None
    try:
        dados = json.loads(jobs.read_text(encoding="utf-8"))
        src = dados.get("tracks", {}).get(pasta.name, {}).get("source")
        if not isinstance(src, str) or not src:
            return None
        # Caminho relativo vale a partir da pasta do jobs.json, não de onde o script rodou.
        fonte = Path(src).expanduser()
        if not fonte.is_absolute():
            fonte = jobs.parent / fonte
        return fonte if fonte.is_file() else None
    except (OSError, ValueError, TypeError, AttributeError):
        # ValueError cobre o JSONDecodeError e bytes que não são UTF-8.
        return None


def achar_musicas(entrada: Path) -> list[Musica]:
    def audios(p: Path) -> list[Path]:
        # is_file(): subpasta ou link quebrado com nome ".flac" não é stem.
        return sorted(f for f in p.iterdir()
                      if f.suffix.lower() in AUDIO_EXT and not f.name.startswith(".") and f.is_file())

    def montar(p: Path, arquivos: list[Path]) -> Musica:
        stems: list[Stem] = []
        vistos: dict[str, int] = {}
        for f in arquivos:
            sid = stem_id(f)
            vistos[sid] = vistos.get(sid, 0) + 1
            stems.append(Stem(f, sid, repeticao=vistos[sid]))
        return Musica(p, stems, achar_fonte(p))

    proprios = audios(entrada)
    if proprios:
        return [montar(entrada, proprios)]
    musicas = []
    for p in sorted(p for p in entrada.iterdir() if p.is_dir()):
        arquivos = audios(p)
        if arquivos:
            musicas.append(montar(p, arquivos))
    return musicas


def titulo_da_pasta(pasta: Path) -> tuple[str | None, str]:
    # Número de faixa tem até 3 dígitos (assim "1989 Música" não vira faixa 1989) e
    # aceita separador: "01 Religião", "01 - Religião", "01. Religião".
    # (\S.*): "01 - " sozinho não vira título vazio.
    m = re.match(r"^(\d{1,3})(?:\s*[-–—.]\s*|\s+)(\S.*)$", pasta.name)
    return (m.group(1), m.group(2).strip()) if m else (None, pasta.name)


def numero_da_faixa(arquivo: Path) -> int | None:
    """A tag "track" do arquivo ("5/8" -> 5), se houver.

    O separador copia as tags da música original para cada stem, então ela diz se o número
    no começo do nome da pasta é a faixa ("07 Supernova") ou parte do título ("7 Rings")."""
    r = run(["ffprobe", "-v", "error", "-show_entries", "format_tags=track", "-of", "json", str(arquivo)])
    try:
        tags = json.loads(r.stdout).get("format", {}).get("tags", {})
    except ValueError:
        return None
    valor = next((v for k, v in tags.items() if k.lower() == "track"), "")
    m = re.match(r"\s*(\d+)", str(valor))
    return int(m.group(1)) if m else None


def capa(fonte: Path) -> tuple[int, str] | None:
    """Índice e codec da capa (stream attached_pic) da música original, se houver.

    Só attached_pic: um stream de vídeo de verdade não é capa e quebraria o .m4a."""
    r = run(["ffprobe", "-v", "error", "-select_streams", "v",
             "-show_entries", "stream=index,codec_name:stream_disposition=attached_pic",
             "-of", "json", str(fonte)])
    if r.returncode != 0:
        return None
    try:
        streams = json.loads(r.stdout).get("streams", [])
    except ValueError:
        return None
    for s in streams:
        if s.get("disposition", {}).get("attached_pic") == 1:
            return int(s["index"]), s.get("codec_name", "")
    return None


def nome_saida(m: Musica) -> str:
    numero, titulo = titulo_da_pasta(m.pasta)
    nome = f"{numero} {titulo}" if numero else titulo
    # Também os caracteres que exFAT/FAT/SMB recusam (pendrive, compartilhamento de rede).
    nome = re.sub(r'[/:\\*?"<>|]', "-", nome)
    return f"{nome} [stems].m4a"


def converter(m: Musica, destino: Path, args) -> bool:
    """Gera o .m4a da música. Devolve False se algo deu errado (para o código de saída)."""
    print(f"\n▸ {m.pasta.name}  ({len(m.stems)} stems)")
    with ThreadPoolExecutor(max_workers=8) as pool:
        list(pool.map(medir, m.stems))

    # Stem ilegível é erro, não "mudo": melhor parar a música do que entregar sem ele.
    ruins = [s for s in m.stems if s.erro]
    if ruins:
        for s in ruins:
            print(f"  ✗ não deu para ler {s.path.name}: {s.erro}")
        return False

    # Fica de fora o que nunca chega a soar: médio muito baixo OU pico baixo.
    def audivel(s: Stem) -> bool:
        return args.todos or (s.mean_db >= args.min_medio and s.max_db >= args.min_pico)

    ficam = [s for s in m.stems if audivel(s)]
    saem = [s for s in m.stems if not audivel(s)]
    if not ficam:
        print("  nenhum stem audível, pulando")
        return True

    # Ordem das faixas: grupo (como no app) e, dentro dele, do mais alto ao mais baixo.
    ordem_grupo = {nome: i for i, (nome, _) in enumerate(GRUPOS)}
    ficam.sort(key=lambda s: (ordem_grupo.get(s.grupo, len(GRUPOS)), -s.mean_db))

    grupos: dict[str, list[dict]] = {}
    for faixa, s in enumerate(ficam):
        grupos.setdefault(s.grupo, []).append(
            {"id": s.uid, "nome": s.nome, "faixa": faixa, "db": round(s.mean_db, 1)})
    manifesto = {
        "versao": MANIFEST_VERSION,
        "grupos": [{"nome": g, "stems": st} for g, st in grupos.items()],
        "descartados": [{"id": s.uid, "nome": s.nome, "db": round(s.mean_db, 1)} for s in saem],
    }

    for s in ficam:
        print(f"  ✓ {s.grupo:<17} {s.nome:<20} médio {s.mean_db:6.1f} dB  pico {s.max_db:6.1f} dB")
    for s in saem:
        print(f"  · fora            {s.nome:<20} médio {s.mean_db:6.1f} dB  pico {s.max_db:6.1f} dB")

    if args.simular:
        print(f"  → {destino.name} ({len(ficam)} faixas) [simulação]")
        return True

    # O ffmpeg grava num arquivo temporário (oculto, para o app não pegar pela metade);
    # só vira o .m4a final se terminar bem. Falha ou Ctrl+C não deixam arquivo quebrado.
    temporario = destino.with_name(f".{destino.stem}.parcial.m4a")
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y"]
    fonte = m.fonte if m.fonte and not args.sem_fonte else None
    if fonte:
        cmd += ["-i", str(fonte)]
    for s in ficam:
        cmd += ["-i", str(s.path)]
    base = 1 if fonte else 0
    for i in range(len(ficam)):
        cmd += ["-map", f"{base + i}:a:0"]
    imagem = capa(fonte) if fonte else None
    if imagem:
        indice, codec = imagem
        # O .m4a só aceita JPEG ou PNG como capa: WebP/BMP/TIFF são convertidos para JPEG.
        cmd += ["-map", f"0:{indice}"]
        if codec in ("mjpeg", "png"):
            cmd += ["-c:v", "copy"]
        else:
            # yuvj420p: sem isso BMP/TIFF saem em JPEG 4:4:4, que nem todo leitor aceita.
            cmd += ["-c:v", "mjpeg", "-pix_fmt", "yuvj420p"]
        cmd += ["-disposition:v:0", "attached_pic"]

    encoder = ("aac_at" if tem_aac_at() else "aac") if args.encoder == "auto" else args.encoder
    cmd += ["-c:a", encoder, "-b:a", f"{args.kbps}k"]
    if encoder == "aac_at":
        # Taxa média constrangida: qualidade estável sem estourar o tamanho.
        cmd += ["-aac_at_mode", "cvbr"]
    for i, s in enumerate(ficam):
        # No .m4a o ffmpeg descarta o "title" por faixa; o nome fica só no handler_name.
        # É cortesia para outros players: o app lê os nomes do manifesto.
        cmd += [f"-metadata:s:a:{i}", f"handler_name={s.grupo} · {s.nome}"]
        # Só a primeira faixa fica marcada como padrão; o app lê todas pelo manifesto.
        cmd += [f"-disposition:a:{i}", "default" if i == 0 else "0"]

    if fonte:
        cmd += ["-map_metadata", "0"]
    else:
        # Sem a música original, as tags vêm do primeiro stem (o separador copia artista,
        # álbum, faixa e letra para cada um). Só o título vem da pasta, porque no stem ele
        # leva o tipo junto: "Carnaval (Vocals)".
        cmd += ["-map_metadata", "0"]
        numero, titulo = titulo_da_pasta(m.pasta)
        faixa = numero_da_faixa(ficam[0].path)
        if numero and faixa is not None and faixa != int(numero):
            # A tag diz outra faixa: o número faz parte do título ("7 Rings").
            titulo = m.pasta.name
        elif numero and faixa is None:
            cmd += ["-metadata", f"track={int(numero)}"]
        cmd += ["-metadata", f"title={titulo}"]
    # O manifesto vai na tag "description" (desc): o app reconhece pelo prefixo.
    cmd += ["-metadata", f"description={MANIFEST_TAG} " + json.dumps(manifesto, ensure_ascii=False, separators=(",", ":"))]
    cmd += ["-movflags", "+faststart", str(temporario)]

    try:
        r = run(cmd)
        if r.returncode != 0:
            print("  ✗ ffmpeg falhou:\n" + r.stderr.strip()[-2000:])
            return False
        temporario.replace(destino)
    finally:
        temporario.unlink(missing_ok=True)
    antes = sum(s.path.stat().st_size for s in m.stems)
    depois = destino.stat().st_size
    print(f"  → {destino.name}: {len(ficam)} faixas, {depois / 1e6:.1f} MB (antes {antes / 1e6:.0f} MB)")
    return True


_AAC_AT: bool | None = None


def tem_aac_at() -> bool:
    global _AAC_AT
    if _AAC_AT is None:
        _AAC_AT = "aac_at" in run(["ffmpeg", "-hide_banner", "-encoders"]).stdout
    return _AAC_AT


def main() -> int:
    p = argparse.ArgumentParser(description="Junta stems num .m4a multifaixa para o Octo.")
    p.add_argument("entradas", nargs="+", type=Path, help="pasta de uma música ou de um álbum de stems")
    p.add_argument("-o", "--saida", type=Path,
                   help='pasta de saída (padrão: "<pasta do álbum> [Octo]" ao lado da entrada)')
    p.add_argument("--kbps", type=int, default=160, help="kbps AAC por stem estéreo (padrão 160)")
    p.add_argument("--min-medio", type=float, default=-50.0,
                   help="volume médio mínimo, em dB, para o stem ficar (padrão -50)")
    p.add_argument("--min-pico", type=float, default=-20.0,
                   help="pico mínimo, em dB, para o stem ficar (padrão -20)")
    p.add_argument("--todos", action="store_true", help="não descarta nenhum stem")
    p.add_argument("--sem-fonte", action="store_true", help="não usa a música original para tags e capa")
    p.add_argument("--encoder", default="auto", choices=["auto", "aac_at", "aac"])
    p.add_argument("--simular", action="store_true", help="só mede e mostra o que faria")
    args = p.parse_args()

    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        print("Precisa do ffmpeg e do ffprobe no PATH.", file=sys.stderr)
        return 1
    # Melhor parar já do que descobrir música por música que o encoder não existe.
    if args.encoder == "aac_at" and not tem_aac_at():
        print("Este ffmpeg não tem o aac_at (AAC da Apple, só no macOS). Use --encoder aac.", file=sys.stderr)
        return 1

    falhas = 0
    gerados: set[Path] = set()
    for entrada in args.entradas:
        entrada = entrada.expanduser().resolve()
        if not entrada.is_dir():
            print(f"Não é uma pasta: {entrada}", file=sys.stderr)
            falhas += 1
            continue
        musicas = achar_musicas(entrada)
        if not musicas:
            print(f"Nenhum stem em {entrada}", file=sys.stderr)
            falhas += 1
            continue
        # Uma música só: a saída fica ao lado da pasta do álbum, se ela estiver num álbum
        # do separador (que deixa o jobs.json). Solta (ex.: no Desktop), fica ao lado dela,
        # em vez de criar "~/Desktop [Octo]" na home.
        avulsa = len(musicas) == 1 and musicas[0].pasta == entrada
        album = entrada.parent if avulsa and (entrada.parent / "jobs.json").exists() else entrada
        if args.saida:
            saida = args.saida.expanduser().resolve()
        else:
            saida = album.parent / f"{album.name} [Octo]"
        if not args.simular:
            saida.mkdir(parents=True, exist_ok=True)
        print(f"{album.name} → {saida}")
        for m in musicas:
            destino = saida / nome_saida(m)
            # Várias entradas com -o podem ter músicas de mesmo nome: numera em vez de
            # deixar o -y do ffmpeg apagar a anterior.
            n = 2
            while destino in gerados:
                destino = saida / nome_saida(m).replace(" [stems].m4a", f" ({n}) [stems].m4a")
                n += 1
            gerados.add(destino)
            if not converter(m, destino, args):
                falhas += 1
    if falhas:
        print(f"\n{falhas} problema(s); veja as mensagens acima.", file=sys.stderr)
    return 1 if falhas else 0


if __name__ == "__main__":
    sys.exit(main())
