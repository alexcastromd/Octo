import SwiftUI

/// "Informações" de um arquivo ou pasta do Drive: datas, dono, pasta e a comparação com o iPhone.
struct DriveFileInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: DriveItem

    var body: some View {
        NavigationStack {
            DriveFileInfoView(item: item)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("OK") { dismiss() }
                    }
                }
        }
    }
}

private struct DriveFileInfoView: View {
    @Environment(GoogleAuthService.self) private var auth
    @Environment(OfflineManager.self) private var offline

    let item: DriveItem

    @State private var details: DriveFileDetails?
    @State private var folderPath: String?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section("Arquivo") {
                DetailLine("Nome", details?.name ?? item.name, copyable: true)
                DetailLine("Tipo", item.isFolder ? "Pasta" : item.formatBadge)
                if let size = Self.size(details?.bytes ?? item.size) { DetailLine("Tamanho", size) }
                if let folder = folderPath ?? item.folderName { DetailLine("Pasta", folder, copyable: true) }
                if let text = details?.description, !text.isEmpty { DetailLine("Descrição", text, copyable: true) }
            }

            if let details {
                driveSections(details)
            } else if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    Button("Tentar de novo") { Task { await load() } }
                }
            } else {
                Section {
                    HStack { ProgressView(); Text("Lendo do Google Drive…").foregroundStyle(.secondary) }
                }
            }

            if !item.isFolder { phoneSection }
        }
        .navigationTitle("Informações")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: item.id) { await load() }
    }

    @ViewBuilder
    private func driveSections(_ details: DriveFileDetails) -> some View {
        Section {
            if let date = details.created { DetailLine(item.isFolder ? "Criada em" : "Colocada no Drive em", Self.date(date)) }
            if let date = details.modified { DetailLine("Modificada em", Self.date(date)) }
            if let date = details.sharedWithMe { DetailLine("Compartilhada com você em", Self.date(date)) }
        } header: {
            Text("Datas")
        } footer: {
            // Sem isto parece erro: a modificação costuma ser anterior à criação.
            if !item.isFolder {
                Text("A data de modificação pode ser mais antiga: em geral é a do arquivo original, antes de ir para o Drive.")
            }
        }

        Section("Pessoas") {
            if let owner = details.owners?.first?.label { DetailLine("Dono", owner) }
            if let person = details.lastModifyingUser?.label { DetailLine("Última alteração por", person) }
            if let shared = details.shared { DetailLine("Compartilhado", shared ? "Sim" : "Não") }
        }

        if details.md5Checksum != nil || details.webViewLink != nil {
            Section {
                if let md5 = details.md5Checksum { DetailLine("Código do conteúdo (MD5)", md5, copyable: true) }
                if let link = details.webViewLink.flatMap(URL.init(string:)) {
                    Link(destination: link) { Label("Abrir no Google Drive", systemImage: "arrow.up.right.square") }
                }
            }
        }
    }

    private var phoneSection: some View {
        let status = offline.driveStatus(of: item)
        let track = offline.libraryTrack(for: item)
        return Section {
            DetailLine("Situação", Self.text(for: status))
            if let track {
                DetailLine("Música", track.displayTitle)
                DetailLine("Arquivo", track.name, copyable: true)
                if let size = Self.size(track.size) { DetailLine("Tamanho", size) }
                DetailLine("Tipo", [track.formatBadge, track.channelBadge].compactMap { $0 }.joined(separator: " · "))
                if let duration = track.durationSeconds {
                    DetailLine("Duração", Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                }
                if let added = track.addedAt, added != .distantPast { DetailLine("No iPhone desde", Self.date(added)) }
            }
        } header: {
            Text("No iPhone")
        } footer: {
            if case .maybe = status {
                Text("O nome do arquivo é o mesmo, mas não há certeza de que seja a mesma música. Compare tamanho e tipo. Baixar cria uma segunda cópia, sem trocar a que você tem.")
            }
        }
    }

    private func load() async {
        errorMessage = nil
        let drive = GoogleDriveService(auth: auth)
        do {
            let found = try await drive.details(of: item.id)
            details = found
            if let parent = found.parents?.first { folderPath = await drive.folderPath(from: parent) }
        } catch {
            guard !(error is CancellationError), (error as NSError).code != NSURLErrorCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private static func text(for status: DriveTrackStatus) -> String {
        switch status {
        case .onPhone: return "Está no iPhone"
        case .outdated: return "No iPhone, com versão nova no Drive"
        case .maybe: return "Talvez você já tenha"
        case .missing: return "Só no Drive"
        }
    }

    private static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Com os bytes exatos: é o que mostra que dois arquivos de "45 MB" são diferentes.
    private static func size(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        return "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) (\(bytes.formatted()) bytes)"
    }
}
