import SwiftUI
import UniformTypeIdentifiers

/// Seção da aba Fontes: pastas do iCloud Drive (ou de outro app do Arquivos) vinculadas.
struct LinkedFoldersSection: View {
    let manager: LinkedFoldersManager
    @State private var showPicker = false
    /// Faixas novas (ainda não importadas) por pasta vinculada.
    @State private var newCounts: [UUID: Int] = [:]

    var body: some View {
        Section {
            ForEach(manager.folders) { folder in
                NavigationLink {
                    LinkedFolderBrowserView(manager: manager, folder: folder, subpath: "", title: folder.name)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill.badge.person.crop")
                            .symbolRenderingMode(.hierarchical)
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.name)
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                            if let n = newCounts[folder.id], n > 0 {
                                Text(Plural.count(n, "música nova", "músicas novas"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            } else if newCounts[folder.id] != nil {
                                Text("Tudo importado")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .swipeActions {
                    Button("Desvincular", role: .destructive) { manager.unlink(folder) }
                }
                .contextMenu {
                    Button(role: .destructive) {
                        manager.unlink(folder)
                    } label: {
                        Label("Desvincular pasta", systemImage: "link.badge.minus")
                    }
                }
            }

            Button {
                showPicker = true
            } label: {
                // Mesma coluna de ícones das pastas acima.
                HStack(spacing: 12) {
                    Image(systemName: "folder.badge.plus")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 36)
                    Text("Vincular pasta do iCloud Drive…")
                }
            }
            .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    manager.link(url)
                    Task { await refreshCounts() }
                }
            }
            .task(id: manager.folders.map(\.id)) { await refreshCounts() }

            if let error = manager.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Pastas vinculadas")
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)
                .textCase(nil)
        } footer: {
            Text("Escolha uma vez uma pasta do iCloud Drive (ou de outro app do Arquivos). Depois é só abrir aqui e importar o que for novo. Os arquivos são copiados para o app; o original continua no iCloud.")
        }
    }

    private func refreshCounts() async {
        var counts: [UUID: Int] = [:]
        for folder in manager.folders {
            let files = await manager.allAudioFiles(of: folder, subpath: "")
            counts[folder.id] = files.filter { !manager.isImported($0, in: folder) }.count
        }
        newCounts = counts
    }
}

/// Conteúdo de uma pasta vinculada: subpastas, faixas (com o que já foi importado) e
/// "Importar novas" para a pasta inteira (inclusive subpastas).
struct LinkedFolderBrowserView: View {
    @Environment(OfflineManager.self) private var offline
    let manager: LinkedFoldersManager
    let folder: LinkedFolder
    let subpath: String
    let title: String

    @State private var entries: [LinkedEntry] = []
    @State private var newFiles: [LinkedEntry] = []
    @State private var isLoading = true

    var body: some View {
        List {
            if let progress = manager.progress {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Importando \(progress.done) de \(progress.total)…")
                            .font(.subheadline.weight(.semibold))
                        ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                        Text("Arquivos que estão só no iCloud são baixados antes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } else if !newFiles.isEmpty {
                Section {
                    Button {
                        Task { await importNow(newFiles) }
                    } label: {
                        Label("Importar \(Plural.count(newFiles.count, "música nova", "músicas novas"))", systemImage: "square.and.arrow.down.on.square")
                            .font(.body.weight(.semibold))
                    }
                } footer: {
                    Text("Inclui as subpastas.")
                }
            }

            if let error = manager.errorMessage {
                Section {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            let folders = entries.filter(\.isFolder)
            let files = entries.filter { !$0.isFolder }

            if !folders.isEmpty {
                Section("Pastas") {
                    ForEach(folders) { entry in
                        NavigationLink {
                            LinkedFolderBrowserView(manager: manager, folder: folder, subpath: entry.relativePath, title: entry.name)
                        } label: {
                            Label(entry.name, systemImage: "folder.fill")
                        }
                    }
                }
            }

            if !files.isEmpty {
                Section("Faixas") {
                    ForEach(files) { entry in
                        let imported = manager.isImported(entry, in: folder)
                        if imported {
                            fileRowContent(entry, imported: true)
                        } else {
                            Button {
                                Task { await importNow([entry]) }
                            } label: {
                                fileRowContent(entry, imported: false)
                            }
                            .buttonStyle(.plain)
                            .disabled(manager.progress != nil)
                        }
                    }
                }
            }
        }
        .overlay {
            if isLoading {
                ProgressView()
            } else if entries.isEmpty {
                ContentUnavailableView(
                    "Pasta vazia",
                    systemImage: "folder",
                    description: Text("Nenhuma música nem pasta aqui.")
                )
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func fileRowContent(_ entry: LinkedEntry, imported: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: imported ? "checkmark.circle.fill" : (entry.isCloudOnly ? "icloud.and.arrow.down" : "arrow.down.circle"))
                .font(.title3)
                .foregroundStyle(imported ? Color.green : Color.accentColor)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let size = entry.size {
                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    }
                    if imported {
                        Text("• na biblioteca")
                    } else if entry.isCloudOnly {
                        Text("• só no iCloud")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        isLoading = true
        entries = await manager.entries(of: folder, subpath: subpath)
        let all = await manager.allAudioFiles(of: folder, subpath: subpath)
        newFiles = all.filter { !manager.isImported($0, in: folder) }
        isLoading = false
    }

    private func importNow(_ files: [LinkedEntry]) async {
        let count = await manager.importFiles(files, from: folder)
        if count > 0 {
            await offline.scanDocumentsFolder()
        }
        await load()
    }
}
