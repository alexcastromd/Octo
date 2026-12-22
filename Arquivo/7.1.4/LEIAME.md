# Player 7.1.4 (arquivado em 22/12/2026)

Tocava os pares do Cavernize (`[7.1.4 base].flac` com 8 canais + `[7.1.4 alturas].flac` com 4) como uma
música só de 12 canais. Foi tirado do app por ser pouco usado e dar trabalho. **Nada desta pasta é compilado.**

## Como ficou no app

- O arquivo `base` toca na Biblioteca como um 7.1 comum, sem os canais de altura.
- O arquivo `alturas` não aparece nas listas e é apagado junto com a música.
- `Sources/Surround714/Surround714Pair.swift` continua no app: é ele que reconhece os dois arquivos.

## O que tem aqui

- `Surround714Engine.swift`: o player (`Surround714Player`).
- `Surround714Decoder.swift` e `Merged714Reader.swift`: leitura e junção dos dois arquivos.
- `Surround714PlayerView.swift`: tela cheia e mini player.
- `Surround714Album.swift`: agrupamento dos pares em álbuns.
- `Testes.swift`: os testes que existiam.

## Para trazer de volta

O último commit com tudo funcionando é `2fe007a`. Mova os arquivos para `Sources/` e refaça as ligações que
o commit do arquivamento tirou: `git log -- Arquivo/7.1.4` mostra qual é, e o diff dele mostra cada ponto.
