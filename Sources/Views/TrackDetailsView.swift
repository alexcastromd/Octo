import AVFoundation
import CoreMedia
import SwiftUI

/// Tudo sobre uma faixa: arquivo, formato real, informações exibidas (com o que foi editado)
/// e todas as tags gravadas no arquivo. Usado no "Ver detalhes" da biblioteca e no Sinal.
/// Só o conteúdo: quem abre decide se vai numa navegação (Sinal) ou numa folha (biblioteca).
struct TrackDetailsView: View {
    @Environment(OfflineManager.self) private var offline

    let track: DriveItem

    @State private var format: [(String, String)] = []
    @State private var tags: [(String, String)] = []
    @State private var loaded = false

    /// Versão atual na biblioteca (reflete edições feitas com a tela aberta).
    private var live: DriveItem {
        offline.downloadedTracks.first { $0.id == track.id } ?? track
    }

    var body: some View {
        let t = live
        List {
            Section("Arquivo") {
                DetailLine("Nome do arquivo", t.name, copyable: true)
                if let path = t.localRelativePath {
                    DetailLine("Local no iPhone", path, copyable: true)
                }
                DetailLine("Tipo", t.formatBadge)
                if let size = t.formattedSize { DetailLine("Tamanho", size) }
                if let dur = t.durationSeconds { DetailLine("Duração", Self.duration(dur)) }
                DetailLine("Origem", t.isLocalImport ? "Wi-Fi, Finder ou app Arquivos" : "Google Drive")
                if t.linkedDriveIDs?.isEmpty == false {
                    DetailLine("Cópia no Google Drive", "Sim, igual a esta")
                }
                if let added = t.addedAt, added != .distantPast {
                    DetailLine("Adicionada em", added.formatted(date: .abbreviated, time: .shortened))
                }
            }

            Section("Formato real") {
                if !loaded {
                    HStack { ProgressView(); Text("Lendo o arquivo…").foregroundStyle(.secondary) }
                } else if format.isEmpty {
                    Text("Não foi possível ler o formato.").foregroundStyle(.secondary)
                } else {
                    ForEach(Array(format.enumerated()), id: \.offset) { _, row in
                        DetailLine(row.0, row.1)
                    }
                }
            }

            Section {
                DetailLine("Título", t.displayTitle, edited: t.userEdits?.title != nil)
                DetailLine("Artista", t.displayArtist, edited: t.userEdits?.artist != nil)
                DetailLine("Álbum", t.displayAlbum, edited: t.userEdits?.album != nil)
                DetailLine("Artista do álbum", t.metaAlbumArtist ?? "—", edited: t.userEdits?.albumArtist != nil)
                DetailLine("Faixa", t.trackNumber.map(String.init) ?? "—", edited: t.userEdits?.trackNumber != nil)
                DetailLine("Disco", t.discNumber.map(String.init) ?? "—", edited: t.userEdits?.discNumber != nil)
                if t.userEdits?.artworkFilename != nil {
                    DetailLine("Capa", "Escolhida no app", edited: true)
                }
            } header: {
                Text("Informações exibidas")
            } footer: {
                if t.userEdits != nil {
                    Text("✎ = editado no app (o arquivo não foi alterado).")
                }
            }

            Section {
                if !loaded {
                    ProgressView()
                } else if tags.isEmpty {
                    Text("Nenhuma tag gravada no arquivo.").foregroundStyle(.secondary)
                } else {
                    ForEach(Array(tags.enumerated()), id: \.offset) { _, row in
                        DetailLine(row.0, row.1, copyable: true)
                    }
                }
            } header: {
                Text("Tags do arquivo (\(tags.count))")
            }
        }
        .navigationTitle("Detalhes")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: track.id) { await load() }
    }

    private func load() async {
        guard let url = offline.localURL(for: track) else {
            format = [("Arquivo", "Não está no iPhone (só no Drive)")]
            loaded = true
            return
        }
        async let f = Self.readFormat(url: url)
        async let g = Self.readTags(url: url)
        format = await f
        tags = await g
        loaded = true
    }

    // MARK: - Leitura

    private static func readFormat(url: URL) async -> [(String, String)] {
        let asset = AVURLAsset(url: url)
        guard let audio = try? await asset.loadTracks(withMediaType: .audio).first,
              let desc = try? await audio.load(.formatDescriptions).first,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else { return [] }
        var rows: [(String, String)] = []
        rows.append(("Codec", AudioFormatInspector.codecName(for: asbd.mFormatID)))
        let channels = Int(asbd.mChannelsPerFrame)
        var labels: [String]?
        var layoutSize = 0
        if let layout = CMAudioFormatDescriptionGetChannelLayout(desc, sizeOut: &layoutSize) {
            labels = AudioFormatInspector.channelLabels(for: layout, byteSize: layoutSize, count: channels)
        }
        if labels == nil, url.pathExtension.lowercased() == "flac", let mask = FLACTagReader.readChannelMask(url: url) {
            let fromMask = AudioFormatInspector.labelsFromWaveMask(mask)
            if fromMask.count == channels { labels = fromMask }
        }
        let resolved = labels ?? AudioFormatInspector.defaultChannelLabels(count: channels)
        rows.append(("Canais", "\(channels) · \(AudioFormatInspector.friendlyLayoutName(labels: resolved))"))
        rows.append(("Ordem dos canais", resolved.joined(separator: " ") + (labels == nil && channels > 2 ? " (presumida)" : "")))
        if let joc = AudioFormatInspector.detectJOC(in: desc), joc.isJOC {
            rows.append(("Dolby Atmos", "Sim (JOC, complexidade \(joc.complexity))"))
        }
        rows.append(("Taxa de amostragem", String(format: "%.1f kHz", asbd.mSampleRate / 1000)))
        let bits = AudioFormatInspector.resolveBitDepth(asbd: asbd)
        if bits > 0 { rows.append(("Profundidade", "\(bits) bits")) }
        if let rate = try? await audio.load(.estimatedDataRate), rate > 0 {
            rows.append(("Taxa de bits", "\(Int((rate / 1000).rounded())) kbps"))
        }
        return rows
    }

    private static func readTags(url: URL) async -> [(String, String)] {
        if url.pathExtension.lowercased() == "flac" {
            return FLACTagReader.allComments(url: url).map { ($0.key, $0.value) }
        }
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return [] }
        var rows: [(String, String)] = []
        for item in items {
            let key = item.commonKey?.rawValue ?? item.identifier?.rawValue ?? "?"
            var value = ""
            if let s = try? await item.load(.stringValue) {
                value = s
            } else if let n = try? await item.load(.numberValue) {
                value = n.stringValue
            } else if let d = try? await item.load(.dataValue) {
                value = key.lowercased().contains("artwork") || key.contains("covr")
                    ? "Imagem (\(ByteCountFormatter.string(fromByteCount: Int64(d.count), countStyle: .file)))"
                    : "\(d.count) bytes"
            }
            rows.append((key, value.isEmpty ? "—" : value))
        }
        return rows
    }

    private static func duration(_ secs: Double) -> String {
        let total = Int(secs)
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Linha "rótulo · valor", com selo de editado e cópia por toque longo.
struct DetailLine: View {
    let label: String
    let value: String
    var edited = false
    var copyable = false

    init(_ label: String, _ value: String, edited: Bool = false, copyable: Bool = false) {
        self.label = label
        self.value = value
        self.edited = edited
        self.copyable = copyable
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(edited ? "✎ \(value)" : value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.subheadline)
        .contextMenu {
            if copyable || value.count > 0 {
                Button {
                    UIPasteboard.general.string = value
                } label: {
                    Label("Copiar", systemImage: "doc.on.doc")
                }
            }
        }
    }
}

/// "Ver detalhes" aberto da biblioteca, numa folha com botão de fechar.
struct TrackDetailsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let track: DriveItem

    var body: some View {
        NavigationStack {
            TrackDetailsView(track: track)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("OK") { dismiss() }
                    }
                }
        }
    }
}
