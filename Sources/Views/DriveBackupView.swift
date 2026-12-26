import SwiftUI

/// Backup no Drive: as músicas do iPhone que ainda não têm cópia lá, por álbum, para enviar aos poucos.
struct DriveBackupView: View {
    @Environment(GoogleAuthService.self) private var auth
    @Environment(OfflineManager.self) private var offline
    @Environment(DriveUploadManager.self) private var uploads

    private let loader = DriveBackupLoader.shared

    @State private var albums: [BackupAlbum] = []
    @State private var selected = Set<String>()
    @State private var expanded = Set<String>()
    @State private var toSend: [DriveItem]?

    var body: some View {
        List {
            if !auth.isSignedIn {
                ContentUnavailableView(
                    "Entre no Google Drive",
                    systemImage: "icloud.slash",
                    description: Text("Em Fontes, para comparar suas músicas com o Drive.")
                )
                .listRowBackground(Color.clear)
            } else if loader.items == nil {
                if let message = loader.errorMessage {
                    DriveErrorSection(message: message) { await refresh() }
                } else {
                    firstRead
                }
            } else {
                Section {
                    summary
                } footer: {
                    if let date = loader.date {
                        Text("Lista do Drive de \(date.formatted(date: .abbreviated, time: .shortened)). Puxe para atualizar.")
                    }
                }

                if let message = loader.errorMessage {
                    DriveErrorSection(message: message) { await refresh() }
                }

                if !albums.isEmpty {
                    Section("Álbuns") {
                        ForEach(albums) { album in
                            albumRow(album)
                            if expanded.contains(album.id) {
                                ForEach(album.tracks) { trackRow($0) }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Fora do Drive")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !albums.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    let all = Set(albums.flatMap { sendable($0).map(\.id) })
                    Button(!all.isEmpty && all.isSubset(of: selected) ? "Limpar" : "Todas") {
                        selected = all.isSubset(of: selected) ? [] : all
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            let chosen = albums.flatMap { sendable($0) }.filter { selected.contains($0.id) }
            if !chosen.isEmpty {
                Button {
                    toSend = chosen
                } label: {
                    Text("Enviar \(Plural.count(chosen.count, "música", "músicas")) · \(Self.size(chosen))")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .padding()
            }
        }
        .driveUploadPrompt($toSend)
        .refreshable { await refresh() }
        .onAppear {
            if auth.isSignedIn { loader.open(auth: auth, offline: offline) }
            rebuild()
        }
        .onChange(of: loader.revision) { rebuild() }
        // Música apagada ou enviada: a lista se ajusta sem perguntar ao Google de novo.
        .onChange(of: offline.libraryRevision) { rebuild() }
        .onChange(of: finishedIDs) { rebuild() }
    }

    /// Primeira leitura: ainda não há nada guardado para mostrar.
    private var firstRead: some View {
        VStack(spacing: 14) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(Color.accentColor)
                .symbolEffect(.pulse)
            Text("Lendo seu Drive")
                .font(.title2.weight(.bold))
            Text(loader.listed == 0 ? "Começando…" : "\(loader.listed.formatted()) arquivos vistos")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
            Text("Só demora na primeira vez: a lista fica guardada. Pode sair desta tela, a leitura continua.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
        .listRowBackground(Color.clear)
    }

    /// Cartão do topo: quanto falta guardar, e o andamento da conferência.
    private var summary: some View {
        let tracks = albums.flatMap(\.tracks)
        let isChecking = !loader.unread.isEmpty
        let isSafe = tracks.isEmpty && !isChecking
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: isSafe ? "checkmark.icloud.fill" : "icloud.and.arrow.up.fill")
                    .font(.title2)
                    .foregroundStyle(isSafe ? Color.green : Color.accentColor)
                    .frame(width: 52, height: 52)
                    .background((isSafe ? Color.green : Color.accentColor).opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(isSafe ? "Tudo guardado" : Plural.count(tracks.count, "música fora", "músicas fora"))
                        .font(.title2.weight(.bold))
                    Text(isSafe
                        ? "Todas as músicas do iPhone têm cópia no Drive."
                        : "\(Plural.count(albums.count, "álbum", "álbuns")) · \(Self.size(tracks))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            // Lendo o Drive de novo, a conferência anterior está parada: a barra dela ficaria congelada.
            if loader.isListing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Atualizando a lista do Drive…").font(.caption).foregroundStyle(.secondary)
                }
            } else if isChecking {
                let done = loader.toRead - loader.unread.count
                ProgressView(value: Double(done), total: Double(max(loader.toRead, 1)))
                Text("Conferindo \(done) de \(loader.toRead) músicas. A lista vai aparecendo.")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    private func albumRow(_ album: BackupAlbum) -> some View {
        let ids = Set(sendable(album).map(\.id))
        let chosen = ids.intersection(selected).count
        let isAll = !ids.isEmpty && chosen == ids.count
        return HStack(spacing: 12) {
            Button {
                if isAll { selected.subtract(ids) } else { selected.formUnion(ids) }
            } label: {
                checkmark(isAll ? "checkmark.circle.fill" : chosen > 0 ? "minus.circle.fill" : "circle", on: chosen > 0)
            }
            .disabled(ids.isEmpty)
            .accessibilityLabel(isAll ? "Desmarcar \(album.title)" : "Marcar \(album.title)")

            Button {
                if expanded.remove(album.id) == nil { expanded.insert(album.id) }
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(filename: album.artworkFilename, size: .thumb, cornerRadius: 8, symbolName: "square.stack.fill")
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.title).font(.body.weight(.medium)).lineLimit(2)
                        Text(subtitle(of: album))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: expanded.contains(album.id) ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }

    private func trackRow(_ track: DriveItem) -> some View {
        let isQueued = queuedIDs.contains(track.id)
        let isSelected = selected.contains(track.id) && !isQueued
        return Button {
            if selected.remove(track.id) == nil { selected.insert(track.id) }
        } label: {
            HStack(spacing: 12) {
                checkmark(isQueued ? "clock" : isSelected ? "checkmark.circle.fill" : "circle", on: isSelected)
                Text(track.displayTitle).lineLimit(2)
                Spacer(minLength: 8)
                Text(isQueued ? "Na fila" : Self.size([track]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isQueued)
        .padding(.leading, 24)
    }

    private func checkmark(_ symbol: String, on: Bool) -> some View {
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(on ? Color.accentColor : Color.secondary)
    }

    private func subtitle(of album: BackupAlbum) -> String {
        var parts = album.artist.isEmpty ? [] : [album.artist]
        parts.append(Plural.count(album.tracks.count, "música", "músicas"))
        parts.append(Self.size(album.tracks))
        let queued = album.tracks.count - sendable(album).count
        if queued > 0 { parts.append("\(queued) na fila") }
        return parts.joined(separator: " · ")
    }

    private var queuedIDs: Set<String> { Set(uploads.pending.map(\.trackID)) }

    /// Enviadas depois da comparação: a lista do Drive guardada ainda não as tem.
    private var finishedIDs: Set<String> {
        Set(uploads.entries.filter { $0.state == .saved || $0.state == .alreadyThere }.map(\.trackID))
    }

    private func sendable(_ album: BackupAlbum) -> [DriveItem] {
        let queued = queuedIDs
        return album.tracks.filter { !queued.contains($0.id) }
    }

    private func refresh() async {
        guard auth.isSignedIn else { return }
        await loader.refresh(auth: auth, offline: offline)
    }

    private func rebuild() {
        guard let driveItems = loader.items else { return }
        let done = finishedIDs
        let missing = DriveLibraryIndex.notInDrive(tracks: offline.downloadedTracks, driveItems: driveItems)
            .filter { !done.contains($0.id) && !loader.unread.contains($0.id) }
        // Mesmo agrupamento das pastas criadas no Drive.
        let groups = Dictionary(grouping: missing) { track in
            DriveUploadEngine.folderName(album: track.displayAlbum, artist: offline.albumArtist(for: track)) ?? ""
        }
        albums = groups.map { key, tracks in
            let first = tracks[0]
            return BackupAlbum(
                id: key,
                title: key.isEmpty ? DriveItem.noAlbumTitle : first.displayAlbum,
                artist: key.isEmpty ? "" : offline.albumArtist(for: first),
                artworkFilename: tracks.lazy.compactMap(\.artworkFilename).first,
                tracks: tracks.sorted {
                    ($0.discNumber ?? 1, $0.trackNumber ?? .max, $0.displayTitle)
                        < ($1.discNumber ?? 1, $1.trackNumber ?? .max, $1.displayTitle)
                }
            )
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        selected.formIntersection(missing.map(\.id))
    }

    private static func size(_ tracks: [DriveItem]) -> String {
        ByteCountFormatter.string(fromByteCount: tracks.reduce(0) { $0 + ($1.size ?? 0) }, countStyle: .file)
    }
}

private struct BackupAlbum: Identifiable {
    let id: String
    let title: String
    let artist: String
    let artworkFilename: String?
    let tracks: [DriveItem]
}
