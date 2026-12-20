import Foundation

/// Lê a caixa `dec3` (configuração do E-AC-3, com a flag de Atmos/JOC) direto dos bytes
/// de um .m4a/.mp4, sem depender do que o CoreMedia expõe.
///
/// No Mac o CoreMedia devolve a dec3 no magic cookie, mas no iPhone a mesma faixa Atmos
/// aparecia só como "5.1": o iOS não entregou a dec3 do mesmo jeito. Lendo do arquivo,
/// a detecção fica igual nos dois.
enum MP4Dec3Reader {
    private static func be32(_ b: [UInt8], _ i: Int) -> Int? {
        guard i >= 0, i + 4 <= b.count else { return nil }
        return Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
    }

    /// Cabeçalho de caixa: (tamanho total, tipo, tamanho do cabeçalho). Tamanho 0 = até o fim.
    /// Recusa caixa menor que o próprio cabeçalho ou maior que o resto do arquivo: num
    /// arquivo corrompido, um tamanho de 64 bits absurdo estourava a soma do deslocamento
    /// e fechava o app.
    private static func boxHeader(_ b: [UInt8], fileSize: Int, at offset: Int) -> (size: Int, type: String, header: Int)? {
        guard let size32 = be32(b, 0), b.count >= 8, offset >= 0, offset < fileSize else { return nil }
        let type = String(bytes: b[4..<8], encoding: .ascii) ?? ""
        let size: Int
        let header: Int
        if size32 == 1 {
            guard b.count >= 16 else { return nil }
            let large = b[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard large <= UInt64(Int.max) else { return nil }
            size = Int(large)
            header = 16
        } else if size32 == 0 {
            size = fileSize - offset
            header = 8
        } else {
            size = size32
            header = 8
        }
        guard size >= header, size <= fileSize - offset else { return nil }
        return (size, type, header)
    }

    // MARK: - Arquivo local

    /// Mesmo caminho da leitura pela rede, lendo do disco: antes carregava o `moov`
    /// inteiro na memória (até 32 MB, com tabelas de amostras e capa) para cada .m4a.
    static func readLocal(url: URL) async -> [UInt8]? {
        guard !Task.isCancelled else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > 0 else { return nil }
        let fileSize = Int(end)
        return await findDec3 { start, last in
            guard !Task.isCancelled, start < fileSize,
                  (try? handle.seek(toOffset: UInt64(start))) != nil,
                  let data = try? handle.read(upToCount: min(last, fileSize - 1) - start + 1) else { return nil }
            return ([UInt8](data), fileSize)
        }
    }

    // MARK: - Google Drive (pedidos de intervalo de bytes)

    /// Lê pela rede só o caminho até a dec3 (moov > trak > mdia > minf > stbl > stsd > ec-3),
    /// pulando o resto pelo deslocamento. Antes baixava o `moov` inteiro (até 32 MB, com as
    /// tabelas de amostras e a capa) e pedia cada cabeçalho de caixa num pedido separado.
    static func readRemote(url: URL, token: String, session: URLSession = .shared) async -> [UInt8]? {
        guard !Task.isCancelled else { return nil }
        return await findDec3 { start, end in
            guard !Task.isCancelled else { return nil }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            guard let (data, response) = try? await session.data(for: request),
                  !Task.isCancelled,
                  let http = response as? HTTPURLResponse, http.statusCode == 206 else { return nil }
            let total = http.value(forHTTPHeaderField: "Content-Range")?
                .split(separator: "/").last.flatMap { Int($0) }
            return ([UInt8](data), total)
        }
    }

    /// Caminho até a dec3 com a leitura de bytes injetada (`fetch(início, fim)` inclusivo,
    /// devolvendo os bytes e o tamanho total do arquivo): serve ao disco, à rede e aos testes.
    static func findDec3(fetch: @escaping (Int, Int) async -> (bytes: [UInt8], total: Int?)?) async -> [UInt8]? {
        guard !Task.isCancelled else { return nil }
        let reader = RangeWindowReader(fetch: fetch)
        guard await reader.prime(), !Task.isCancelled else { return nil }
        let fileSize = reader.fileSize
        guard let moov = await findChildren("moov", from: 0, to: fileSize, reader: reader).first else { return nil }
        for trak in await findChildren("trak", from: moov.contentStart, to: moov.end, reader: reader, all: true) {
            guard !Task.isCancelled else { return nil }
            var box = trak
            var found = true
            for type in ["mdia", "minf", "stbl", "stsd"] {
                guard !Task.isCancelled,
                      let child = await findChildren(type, from: box.contentStart, to: box.end, reader: reader).first else {
                    found = false
                    break
                }
                box = child
            }
            guard found, !Task.isCancelled else { continue }
            // stsd é FullBox: 4 bytes de versão/flags + 4 de número de entradas.
            for entry in await findChildren("ec-3", from: box.contentStart + 8, to: box.end, reader: reader, all: true) {
                guard !Task.isCancelled else { return nil }
                // AudioSampleEntry: 28 bytes fixos antes das caixas filhas (onde fica a dec3).
                guard let dec3 = await findChildren("dec3", from: entry.contentStart + 28, to: entry.end, reader: reader).first,
                      dec3.end - dec3.contentStart >= 5, dec3.end - dec3.contentStart <= 248,
                      let payload = await reader.read(dec3.contentStart, dec3.end - dec3.contentStart) else { continue }
                return payload
            }
        }
        return nil
    }

    private struct Box {
        let start: Int
        let contentStart: Int
        let end: Int
    }

    /// Caixas filhas do tipo pedido entre `from` e `to`, lendo só os cabeçalhos.
    private static func findChildren(_ type: String, from: Int, to: Int, reader: RangeWindowReader, all: Bool = false) async -> [Box] {
        var result: [Box] = []
        var offset = from
        var boxes = 0
        while offset + 8 <= to, boxes < 64, !Task.isCancelled {
            boxes += 1
            guard let raw = await reader.read(offset, min(16, to - offset)),
                  !Task.isCancelled,
                  let h = boxHeader(raw, fileSize: to, at: offset),
                  h.size >= h.header, offset + h.size <= to else { break }
            if h.type == type {
                result.append(Box(start: offset, contentStart: offset + h.header, end: offset + h.size))
                // Achou e só precisa de uma: não lê o cabeçalho seguinte (que pode ser outro pedido).
                if !all { break }
            }
            offset += h.size
        }
        return result
    }

    /// Guarda uma janela de 64 KiB: os cabeçalhos próximos saem do mesmo pedido.
    private final class RangeWindowReader {
        private static let windowSize = 64 * 1024
        /// Limite de pedidos por faixa: um arquivo estranho não vira uma enxurrada de pedidos.
        private static let maxRequests = 12
        private let fetch: (Int, Int) async -> (bytes: [UInt8], total: Int?)?
        private var window: [UInt8] = []
        private var windowStart = 0
        private var requests = 0
        private(set) var fileSize = 0

        init(fetch: @escaping (Int, Int) async -> (bytes: [UInt8], total: Int?)?) {
            self.fetch = fetch
        }

        /// Primeiro pedido: começo do arquivo e o tamanho total (do Content-Range).
        func prime() async -> Bool {
            guard !Task.isCancelled, await load(0), fileSize > 0 else { return false }
            return true
        }

        func read(_ offset: Int, _ length: Int) async -> [UInt8]? {
            guard !Task.isCancelled, offset >= 0, length > 0, offset + length <= fileSize else { return nil }
            if offset < windowStart || offset + length > windowStart + window.count {
                guard await load(offset) else { return nil }
            }
            let from = offset - windowStart
            guard from >= 0, from + length <= window.count else { return nil } // resposta truncada
            return Array(window[from..<(from + length)])
        }

        private func load(_ start: Int) async -> Bool {
            // Interrompe pedidos de intervalo assim que a leitura é cancelada (troca rápida de faixa).
            guard !Task.isCancelled, requests < Self.maxRequests else { return false }
            requests += 1
            var end = start + Self.windowSize - 1
            if fileSize > 0 { end = min(end, fileSize - 1) }
            guard end >= start, let response = await fetch(start, end), !Task.isCancelled, !response.bytes.isEmpty else { return false }
            if let total = response.total { fileSize = total }
            window = response.bytes
            windowStart = start
            return true
        }
    }
}
