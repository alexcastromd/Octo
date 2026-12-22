import Darwin
import Foundation
import Network
import Observation
import os
import UIKit

@MainActor
@Observable
final class WiFiUploadServer {
    private(set) var isRunning = false
    private(set) var serverURL: String?
    private(set) var uploadedCount = 0
    private(set) var lastUploadedName: String?
    var errorMessage: String?
    /// Código de 4 dígitos que o navegador precisa digitar antes de enviar.
    private(set) var pin: String = ""
    private let pinGate = UploadPinGate()

    @ObservationIgnored private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.mixandmaster.wifi-upload", qos: .userInitiated)
    @ObservationIgnored private weak var offlineManager: OfflineManager?
    /// Ligado, o servidor não deixa a tela apagar: esquecido, esquentava e gastava bateria até alguém
    /// bloquear o iPhone. Sem nenhum navegador usando por este tempo, desliga sozinho.
    private static let idleLimit: TimeInterval = 10 * 60
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    private let activity = UploadActivity()

    func start(offlineManager: OfflineManager) {
        // isRunning só vira true quando o listener fica pronto; checar o listener evita
        // abrir um segundo na mesma porta (e perder a referência do primeiro).
        guard !isRunning, listener == nil else { return }
        self.offlineManager = offlineManager
        self.errorMessage = nil
        self.pin = pinGate.rotate()
        pinGate.onRotate = { [weak self] newPin in
            Task { @MainActor in self?.pin = newPin }
        }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let port = NWEndpoint.Port(rawValue: 8080)!
            let listener = try NWListener(using: params, on: port)

            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        // Tela não apaga enquanto recebe arquivos (bloquear o iPhone derrubaria o envio)
                        UIApplication.shared.isIdleTimerDisabled = true
                        let ip = Self.localWiFiIPAddress() ?? "localhost"
                        self.serverURL = "http://\(ip):8080"
                    case .failed(let error):
                        self.idleTask?.cancel()
                        self.listener?.cancel()
                        self.listener = nil
                        self.isRunning = false
                        UIApplication.shared.isIdleTimerDisabled = false
                        self.serverURL = nil
                        self.errorMessage = "Falha no servidor Wi-Fi: \(error.localizedDescription)"
                    case .cancelled:
                        self.isRunning = false
                        UIApplication.shared.isIdleTimerDisabled = false
                        self.serverURL = nil
                    default:
                        break
                    }
                }
            }

            let docsDir = offlineManager.documentsDir
            let gate = pinGate
            let activity = self.activity
            listener.newConnectionHandler = { [weak self] connection in
                let handler = HTTPConnectionHandler(
                    connection: connection,
                    documentsDir: docsDir,
                    pinGate: gate,
                    activity: activity,
                    onFileSaved: { [weak self] filename in
                        Task { @MainActor in
                            guard let self else { return }
                            self.uploadedCount += 1
                            self.lastUploadedName = filename
                            await self.offlineManager?.scanDocumentsFolder()
                        }
                    }
                )
                handler.start(on: self?.queue ?? .global())
            }

            listener.start(queue: queue)
            self.listener = listener
            stopWhenIdle()
        } catch {
            errorMessage = "Não foi possível abrir a porta 8080: \(error.localizedDescription)"
        }
    }

    /// Dorme até a hora em que o limite venceria; se houve envio nesse meio tempo, espera o que falta.
    private func stopWhenIdle() {
        activity.touch()
        idleTask?.cancel()
        idleTask = Task { [weak self, activity] in
            while !Task.isCancelled {
                let remaining = Self.idleLimit - activity.idleTime
                guard remaining > 0 else {
                    self?.stop()
                    self?.errorMessage = "Servidor desligado após 10 minutos sem envios, para poupar bateria."
                    return
                }
                try? await Task.sleep(for: .seconds(remaining))
            }
        }
    }

    func stop() {
        idleTask?.cancel()
        idleTask = nil
        listener?.cancel()
        listener = nil
        isRunning = false
        serverURL = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private static func localWiFiIPAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            // ifa_addr pode ser NULL em algumas interfaces: desreferenciar direto derrubava o app.
            guard let addr = interface.ifa_addr else { continue }
            let addrFamily = addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        addr,
                        socklen_t(addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    address = String(cString: hostname)
                    if name == "en0" { break }
                }
            }
        }
        return address
    }
}

private final class HTTPConnectionHandler {
    private let connection: NWConnection
    private let documentsDir: URL
    private let pinGate: UploadPinGate
    private let activity: UploadActivity
    private let onFileSaved: (String) -> Void

    private var headerBuffer = Data()
    private var headersParsed = false
    private var method = ""
    private var path = ""
    private var expectedBodyLength: Int64 = 0
    private var receivedBodyBytes: Int64 = 0
    private var fileHandle: FileHandle?
    private var targetFilename = ""
    private var partialFileURL: URL?
    private var finalFileURL: URL?
    private var closed = false
    private var writeFailed = false
    private static let maxHeaderBytes = 64 * 1024

    init(connection: NWConnection, documentsDir: URL, pinGate: UploadPinGate, activity: UploadActivity, onFileSaved: @escaping (String) -> Void) {
        self.connection = connection
        self.documentsDir = documentsDir
        self.pinGate = pinGate
        self.activity = activity
        self.onFileSaved = onFileSaved
    }

    func start(on queue: DispatchQueue) {
        connection.start(queue: queue)
        receiveNext()
    }

    private func receiveNext() {
        // `self` é capturado fortemente DE PROPÓSITO: nada mais segura este handler depois que
        // newConnectionHandler retorna; com [weak self] ele era liberado na hora e a conexão
        // ficava muda (a página nunca abria). O ciclo termina em connection.cancel().
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                self.activity.touch()
                self.handleChunk(data)
            }
            if self.closed { return }
            // Navegador fechou/cancelou no meio do envio: antes, com o cabeçalho já lido,
            // o receive voltava "completo" sem dados num loop infinito e o arquivo truncado ficava.
            if error != nil || (isComplete && (!self.headersParsed || self.receivedBodyBytes < self.expectedBodyLength)) {
                self.finishAndClose()
                return
            }
            if !self.headersParsed || self.receivedBodyBytes < self.expectedBodyLength {
                self.receiveNext()
            }
        }
    }

    private func handleChunk(_ data: Data) {
        if closed { return }
        if !headersParsed {
            headerBuffer.append(data)
            guard let range = headerBuffer.range(of: Data("\r\n\r\n".utf8)) else {
                if headerBuffer.count > Self.maxHeaderBytes {
                    headersParsed = true
                    sendResponse(status: "431 Request Header Fields Too Large", contentType: "text/plain", body: Data("Header too large".utf8))
                }
                return
            }

            let headerData = headerBuffer.subdata(in: 0..<range.lowerBound)
            let bodyRemainder = headerBuffer.subdata(in: range.upperBound..<headerBuffer.count)
            headersParsed = true
            headerBuffer.removeAll()

            guard let headerStr = String(data: headerData, encoding: .utf8) else {
                sendResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
                return
            }

            let lines = headerStr.components(separatedBy: "\r\n")
            let requestLine = lines.first?.components(separatedBy: " ") ?? []
            guard requestLine.count >= 2 else {
                sendResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Invalid".utf8))
                return
            }
            method = requestLine[0]
            path = requestLine[1]

            for line in lines.dropFirst() {
                if line.lowercased().hasPrefix("content-length:") {
                    let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                    expectedBodyLength = Int64(val) ?? 0
                }
            }

            if method == "GET", path.hasPrefix("/check") {
                let ok = pinGate.check(queryValue("pin"))
                sendResponse(
                    status: ok ? "200 OK" : "403 Forbidden",
                    contentType: "application/json",
                    body: Data(ok ? "{\"ok\":true}".utf8 : "{\"ok\":false}".utf8)
                )
                return
            }

            if method == "GET" {
                sendResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(Self.uploadPageHTML.utf8))
                return
            }

            if method == "POST", path.hasPrefix("/upload") {
                guard pinGate.check(queryValue("pin")) else {
                    sendResponse(status: "403 Forbidden", contentType: "application/json", body: Data("{\"ok\":false,\"error\":\"pin\"}".utf8))
                    return
                }
                // Sem Content-Length (ou 0) o arquivo seria salvo vazio e indexado como música.
                guard expectedBodyLength > 0 else {
                    sendResponse(status: "411 Length Required", contentType: "application/json", body: Data("{\"ok\":false,\"error\":\"length\"}".utf8))
                    return
                }
                prepareFileForUpload()
                guard fileHandle != nil else {
                    sendResponse(status: "500 Internal Server Error", contentType: "application/json", body: Data("{\"ok\":false,\"error\":\"write\"}".utf8))
                    return
                }
                if !bodyRemainder.isEmpty {
                    writeBody(bodyRemainder)
                }
                if receivedBodyBytes >= expectedBodyLength {
                    completeUpload()
                }
                return
            }

            sendResponse(status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
        } else {
            writeBody(data)
            if receivedBodyBytes >= expectedBodyLength {
                completeUpload()
            }
        }
    }

    private func queryValue(_ name: String) -> String? {
        URLComponents(string: "http://localhost\(path)")?.queryItems?.first(where: { $0.name == name })?.value
    }

    private func prepareFileForUpload() {
        let components = URLComponents(string: "http://localhost\(path)")
        let rawName = components?.queryItems?.first(where: { $0.name == "name" })?.value ?? "audio_\(Int(Date().timeIntervalSince1970)).flac"
        let rawFolder = components?.queryItems?.first(where: { $0.name == "folder" })?.value ?? "Wi-Fi"

        let safeName = sanitize(rawName)
        targetFilename = safeName

        // An uploaded folder keeps its subfolders ("Album/CD 1"): each level is cleaned on its own,
        // so "/" can't be used to leave Documents.
        var folderURL = documentsDir
        for component in safeFolderComponents(rawFolder) {
            folderURL.appendPathComponent(component, isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let fileURL = folderURL.appendingPathComponent(safeName)
        // Recebe num arquivo oculto temporário: a varredura da biblioteca (disparada quando o
        // arquivo anterior termina) não pode indexar um arquivo pela metade, sem tags nem capa.
        let tempURL = folderURL.appendingPathComponent(".\(UUID().uuidString).part")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        fileHandle = try? FileHandle(forWritingTo: tempURL)
        partialFileURL = tempURL
        finalFileURL = fileURL
    }

    private func writeBody(_ data: Data) {
        let remaining = Int(max(0, expectedBodyLength - receivedBodyBytes))
        let slice = data.count > remaining ? data.prefix(remaining) : data
        if !slice.isEmpty {
            do {
                try fileHandle?.write(contentsOf: slice)
            } catch {
                // Disco cheio etc.: não finge sucesso nem deixa meio arquivo.
                writeFailed = true
            }
            receivedBodyBytes += Int64(slice.count)
        }
    }

    private func completeUpload() {
        guard fileHandle != nil else { return }
        try? fileHandle?.close()
        fileHandle = nil
        if writeFailed {
            if let url = partialFileURL { try? FileManager.default.removeItem(at: url) }
            partialFileURL = nil
            sendResponse(status: "507 Insufficient Storage", contentType: "application/json", body: Data("{\"ok\":false,\"error\":\"write\"}".utf8))
            return
        }
        // Só agora o arquivo aparece com o nome final, já completo.
        guard let tempURL = partialFileURL, let finalURL = finalFileURL else { return }
        do {
            if FileManager.default.fileExists(atPath: finalURL.path) {
                try FileManager.default.removeItem(at: finalURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            partialFileURL = nil
            sendResponse(status: "500 Internal Server Error", contentType: "application/json", body: Data("{\"ok\":false,\"error\":\"write\"}".utf8))
            return
        }
        partialFileURL = nil
        onFileSaved(targetFilename)
        sendResponse(status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
    }

    private func sendResponse(status: String, contentType: String, body: Data) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(body)
        connection.send(content: packet, completion: .contentProcessed { _ in
            self.finishAndClose()
        })
    }

    private func finishAndClose() {
        guard !closed else { return }
        closed = true
        // Upload interrompido: não deixa um arquivo truncado virar "música" na biblioteca.
        if fileHandle != nil, receivedBodyBytes < expectedBodyLength, let url = partialFileURL {
            try? fileHandle?.close()
            try? FileManager.default.removeItem(at: url)
        }
        try? fileHandle?.close()
        fileHandle = nil
        partialFileURL = nil
        connection.cancel()
    }

    private func safeFolderComponents(_ raw: String) -> [String] {
        let parts = raw.split(separator: "/").compactMap { part -> String? in
            let cleaned = sanitize(String(part))
            return cleaned == "SemNome" ? nil : cleaned
        }
        return parts.isEmpty ? ["Wi-Fi"] : Array(parts.prefix(6))
    }

    private func sanitize(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        var cleaned = name.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Bloqueia "." e ".." (sairia da pasta Documents) e arquivos ocultos.
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? "SemNome" : cleaned
    }

    private static let uploadPageHTML = """
    <!DOCTYPE html>
    <html lang="pt-BR">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1" />
      <title>Octo — Enviar Músicas</title>
      <style>
        :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, sans-serif; }
        body { max-width: 620px; margin: 40px auto; padding: 0 20px; line-height: 1.5; }
        h1 { font-size: 26px; letter-spacing: -0.02em; margin-bottom: 6px; }
        p.sub { opacity: 0.7; margin-top: 0; }
        .card { border: 2px dashed rgba(128,128,128,0.4); border-radius: 18px; padding: 36px 20px; text-align: center; cursor: pointer; transition: 0.15s; }
        .card.drag { border-color: #0a84ff; background: rgba(10,132,255,0.08); }
        input[type=text] { width: 100%; box-sizing: border-box; padding: 10px 12px; border-radius: 10px; border: 1px solid rgba(128,128,128,0.35); margin: 12px 0 18px; font-size: 15px; }
        button { background: #0a84ff; color: #fff; border: none; border-radius: 10px; padding: 10px 18px; font-size: 15px; font-weight: 600; cursor: pointer; }
        .list { margin-top: 20px; display: flex; flex-direction: column; gap: 8px; }
        .row { padding: 10px 14px; border-radius: 10px; background: rgba(128,128,128,0.1); display: flex; justify-content: space-between; font-size: 14px; }
      </style>
    </head>
    <body>
      <h1>Octo — Envio Wi-Fi</h1>
      <p class="sub">Envie arquivos ou pastas inteiras (FLAC, ALAC, WAV, M4A, MP3 ou Dolby AC-3, E-AC-3/Atmos) direto do computador para o seu iPhone.</p>
      <label>Código mostrado no iPhone:</label>
      <input id="pin" type="text" inputmode="numeric" maxlength="4" placeholder="0000" autocomplete="off" />
      <label>Pasta / Álbum para arquivos soltos (opcional):</label>
      <input id="folder" type="text" placeholder="Ex: Superturnê 7.1" value="Wi-Fi" />
      <div id="drop" class="card">
        <p style="margin:0 0 12px;font-weight:600;">Arraste músicas ou pastas aqui</p>
        <input id="picker" type="file" multiple accept="audio/*,.flac,.m4a,.mp4,.wav,.alac,.aif,.aiff,.caf,.mp3,.ac3,.ec3,.eac3" style="display:none" />
        <input id="folderPicker" type="file" webkitdirectory multiple style="display:none" />
        <button onclick="document.getElementById('picker').click()">Escolher arquivos</button>
        <button onclick="document.getElementById('folderPicker').click()">Escolher pasta</button>
        <p style="margin:12px 0 0;font-size:13px;opacity:0.7;">Uma pasta chega no iPhone com o mesmo nome e as mesmas subpastas. Só os arquivos de áudio são enviados.</p>
      </div>
      <div id="list" class="list"></div>
      <script>
        const drop = document.getElementById('drop');
        const picker = document.getElementById('picker');
        const list = document.getElementById('list');
        const folderInput = document.getElementById('folder');
        const pinInput = document.getElementById('pin');

        drop.addEventListener('dragover', e => { e.preventDefault(); drop.classList.add('drag'); });
        drop.addEventListener('dragleave', () => drop.classList.remove('drag'));
        const folderPicker = document.getElementById('folderPicker');
        const audioExt = ['flac','m4a','mp4','wav','alac','aif','aiff','caf','mp3','ac3','ec3','eac3'];

        drop.addEventListener('drop', async e => {
          e.preventDefault(); drop.classList.remove('drag');
          // Folders need the entry API; plain files keep working the old way.
          const entries = [...e.dataTransfer.items].map(i => i.webkitGetAsEntry && i.webkitGetAsEntry()).filter(Boolean);
          if (entries.length === 0) { uploadFiles([...e.dataTransfer.files].map(f => ({ file: f, dir: '' }))); return; }
          const items = [];
          for (const entry of entries) await collect(entry, '', items);
          uploadFiles(items);
        });
        picker.addEventListener('change', e => { uploadFiles([...e.target.files].map(f => ({ file: f, dir: '' }))); picker.value = ''; });
        folderPicker.addEventListener('change', e => {
          uploadFiles([...e.target.files].map(f => {
            const parts = (f.webkitRelativePath || f.name).split('/');
            return { file: f, dir: parts.slice(0, -1).join('/') };
          }));
          folderPicker.value = '';
        });

        // Walks a dropped folder; `dir` is the path of the folder the file is in ("Álbum/CD 1").
        async function collect(entry, dir, out) {
          if (entry.isFile) {
            const file = await new Promise((ok, fail) => entry.file(ok, fail));
            out.push({ file, dir });
          } else if (entry.isDirectory) {
            const path = dir ? dir + '/' + entry.name : entry.name;
            const reader = entry.createReader();
            while (true) {
              const batch = await new Promise((ok, fail) => reader.readEntries(ok, fail));
              if (batch.length === 0) break;
              for (const child of batch) await collect(child, path, out);
            }
          }
        }

        function isAudio(name) {
          const dot = name.lastIndexOf('.');
          return dot > 0 && audioExt.includes(name.slice(dot + 1).toLowerCase());
        }

        async function uploadFiles(items) {
          const skipped = items.filter(i => !isAudio(i.file.name)).length;
          items = items.filter(i => isAudio(i.file.name));
          if (skipped > 0) alertRow(`${skipped} arquivo(s) que não são áudio foram ignorados.`);
          if (items.length === 0) return;
          const pin = encodeURIComponent(pinInput.value.trim());
          try {
            const check = await fetch(`/check?pin=${pin}`);
            if (!check.ok) { alertRow('Código errado. Confira o código na aba Fontes do iPhone.'); return; }
          } catch (err) { alertRow('Não foi possível falar com o iPhone.'); return; }
          for (const { file, dir } of items) {
            const row = document.createElement('div');
            row.className = 'row';
            const nameSpan = document.createElement('span');
            nameSpan.textContent = dir ? dir + '/' + file.name : file.name;
            const statusSpan = document.createElement('span');
            statusSpan.textContent = 'Enviando...';
            row.append(nameSpan, statusSpan);
            list.prepend(row);
            const folder = encodeURIComponent(dir || folderInput.value.trim() || 'Wi-Fi');
            const name = encodeURIComponent(file.name);
            try {
              const res = await fetch(`/upload?name=${name}&folder=${folder}&pin=${pin}`, { method: 'POST', body: file });
              row.lastChild.textContent = res.ok ? '✓ Enviado' : (res.status === 403 ? 'Código errado' : 'Erro ' + res.status);
            } catch (err) {
              row.lastChild.textContent = 'Falha na rede';
            }
          }
        }
        function alertRow(msg) {
          const row = document.createElement('div');
          row.className = 'row';
          row.textContent = msg;
          list.prepend(row);
        }
      </script>
    </body>
    </html>
    """
}

/// Guarda o código de envio. Depois de 5 tentativas erradas, gera um código novo
/// (evita que alguém na rede descubra o código tentando todos).
final class UploadPinGate {
    private let lock = NSLock()
    private var current = ""
    private var failures = 0
    var onRotate: ((String) -> Void)?

    @discardableResult
    func rotate() -> String {
        lock.lock()
        current = String(format: "%04d", Int.random(in: 0...9999))
        failures = 0
        let value = current
        lock.unlock()
        return value
    }

    func check(_ candidate: String?) -> Bool {
        lock.lock()
        let ok = !current.isEmpty && candidate == current
        if ok {
            failures = 0
            lock.unlock()
            return true
        }
        failures += 1
        let shouldRotate = failures >= 5
        lock.unlock()
        if shouldRotate {
            let newPin = rotate()
            onRotate?(newPin)
        }
        return false
    }
}

/// Última vez que algum navegador mandou dados. Escrito na fila da rede e lido na thread da tela.
private final class UploadActivity: Sendable {
    private let last = OSAllocatedUnfairLock(initialState: Date())

    func touch() { last.withLock { $0 = Date() } }
    var idleTime: TimeInterval { last.withLock { Date().timeIntervalSince($0) } }
}
