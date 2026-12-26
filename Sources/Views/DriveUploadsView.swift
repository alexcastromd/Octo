import SwiftUI

/// Fila de envio para o Google Drive, aberta em Fontes.
struct DriveUploadsView: View {
    @Environment(GoogleAuthService.self) private var auth
    @Environment(DriveUploadManager.self) private var uploads

    var body: some View {
        @Bindable var uploads = uploads
        List {
            if !auth.canUpload {
                Section {
                    Button {
                        Task {
                            await auth.signIn(forUpload: true)
                            uploads.start()
                        }
                    } label: {
                        Label("Permitir envio para o Drive", systemImage: "lock.open")
                    }
                    .disabled(auth.isAuthenticating)
                    if let error = auth.errorMessage {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                } footer: {
                    Text("O Google vai pedir para você entrar de novo e aceitar mais uma permissão. Ela só vale para os arquivos que o Octo criar; o resto do seu Drive continua só para leitura.")
                }
            } else if uploads.isWaitingForWiFi {
                Section { Label("Esperando o Wi-Fi", systemImage: "wifi.slash").foregroundStyle(.orange) }
            } else if let reason = uploads.pauseReason, !uploads.pending.isEmpty {
                Section {
                    Label(reason, systemImage: "pause.circle").foregroundStyle(.orange)
                    Button("Tentar de novo") { uploads.start() }
                }
            }

            Section {
                NavigationLink {
                    DriveBackupView()
                } label: {
                    Label("Escolher álbuns para enviar", systemImage: "square.stack")
                }
            } footer: {
                Text("Mostra o que está no iPhone e ainda não tem cópia no seu Drive.")
            }

            if uploads.entries.isEmpty {
                ContentUnavailableView(
                    "Nenhum envio",
                    systemImage: "icloud.and.arrow.up",
                    description: Text("Toque em Escolher álbuns para enviar. Também dá para segurar uma música na Biblioteca ou no Estúdio.")
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(uploads.entries) { DriveUploadRow(entry: $0) }
                } footer: {
                    Text("As músicas vão para a pasta Octo do seu Drive. Nada é apagado nem alterado no iPhone.")
                }
            }

            Section {
                Toggle("Usar dados móveis", isOn: $uploads.allowsCellular)
            } footer: {
                Text("Desligado, o envio espera o Wi-Fi.")
            }
        }
        .navigationTitle("Envios para o Drive")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !uploads.entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Limpar terminados", systemImage: "checkmark.circle") { uploads.clearFinished() }
                        Button("Cancelar envios", systemImage: "xmark.circle", role: .destructive) { uploads.cancelPending() }
                            .disabled(uploads.pending.isEmpty)
                    } label: {
                        Label("Mais", systemImage: "ellipsis")
                    }
                }
            }
        }
    }
}

private struct DriveUploadRow: View {
    @Environment(DriveUploadManager.self) private var uploads
    let entry: DriveUploadEntry

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).lineLimit(2)
                status
            }
            Spacer(minLength: 8)
            if entry.state.isPending {
                Button { uploads.cancel(entry) } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancelar envio de \(entry.title)")
            } else if case .failed = entry.state {
                Button("Tentar de novo") { uploads.retry(entry) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var status: some View {
        switch entry.state {
        case .waiting, .sending:
            if uploads.currentID == entry.id {
                let size = entry.size ?? 0
                if uploads.sentBytes > 0, size > 0 {
                    ProgressView(value: min(Double(uploads.sentBytes) / Double(size), 1))
                    // O último byte ainda não é o fim: falta conferir a cópia.
                    caption(uploads.sentBytes >= size ? "Conferindo a cópia…" : "Enviando… \(Self.size(uploads.sentBytes)) de \(Self.size(size))")
                } else {
                    caption("Preparando…")
                }
            } else {
                caption("Na fila")
            }
        case .saved:
            Label("Salva no Drive", systemImage: "checkmark.icloud").font(.caption).foregroundStyle(.green)
        case .alreadyThere:
            // Com a data dá para ver de onde veio a cópia (ex.: um envio anterior).
            Label(
                entry.foundAt.map { "Já tinha cópia no Drive, de \($0.formatted(date: .numeric, time: .shortened))" }
                    ?? "Já estava no Drive",
                systemImage: "checkmark.icloud"
            )
            .font(.caption)
            .foregroundStyle(.green)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Linha "Envios para o Drive" em Fontes, com quantas faltam.
struct DriveUploadsLinkLabel: View {
    @Environment(DriveUploadManager.self) private var uploads

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "icloud.and.arrow.up")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 36)
            Text("Envios para o Drive")
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
            let count = uploads.pending.count
            if count > 0 {
                Text(count == 1 ? "falta 1" : "faltam \(count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Confirmação antes de enviar; pede a permissão do Google na primeira vez.
private struct DriveUploadPrompt: ViewModifier {
    @Environment(GoogleAuthService.self) private var auth
    @Environment(OfflineManager.self) private var offline
    @Environment(DriveUploadManager.self) private var uploads
    @Binding var tracks: [DriveItem]?
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content
            // Alerta, no centro: um `confirmationDialog` apontaria para o meio da lista, longe da música.
            .alert(
                title,
                isPresented: Binding(get: { tracks != nil }, set: { if !$0 { tracks = nil } }),
                presenting: tracks
            ) { chosen in
                Button(auth.canUpload ? "Enviar" : "Permitir e enviar") {
                    Task { await send(chosen) }
                }
                Button("Cancelar", role: .cancel) {}
            } message: { chosen in
                Text(message(for: chosen))
            }
            .alert("Não foi possível enviar", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }

    private var title: String {
        let count = tracks?.count ?? 0
        return count == 1 ? "Enviar 1 música para o Drive?" : "Enviar \(count) músicas para o Drive?"
    }

    private func message(for chosen: [DriveItem]) -> String {
        let bytes = chosen.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        var text = "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)), na pasta Octo do seu Drive. No iPhone nada muda. O arquivo vai como está: nome e capa editados no Octo ficam só aqui."
        if !auth.canUpload { text += " O Google vai pedir mais uma permissão: marque todas as opções." }
        return text
    }

    private func send(_ chosen: [DriveItem]) async {
        if !auth.canUpload {
            await auth.signIn(forUpload: true)
            guard auth.canUpload else {
                // Sem mensagem = a pessoa fechou o login.
                errorMessage = auth.errorMessage
                return
            }
        }
        let count = uploads.enqueue(chosen)
        offline.importNotice = ImportNotice(
            kind: count > 0 ? .done : .already,
            title: count > 0 ? "Na fila de envio" : "Já estava na fila",
            detail: "Acompanhe em Fontes › Envios para o Drive"
        )
    }
}

extension View {
    /// Pergunta antes de enviar estas músicas para o Drive.
    func driveUploadPrompt(_ tracks: Binding<[DriveItem]?>) -> some View {
        modifier(DriveUploadPrompt(tracks: tracks))
    }
}
