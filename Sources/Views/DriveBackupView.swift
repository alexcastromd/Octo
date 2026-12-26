import SwiftUI

/// Backup no Drive: as músicas do iPhone que ainda não têm cópia lá, por álbum, para enviar aos poucos.
struct DriveBackupView: View {
    @Environment(GoogleAuthService.self) private var auth
    @Environment(OfflineManager.self) private var offline
    @Environment(DriveUploadManager.self) private var uploads

    /// Áudios do Drive inteiro. nil = ainda não comparado.
    @State private var driveItems: [DriveItem]?
    /// Ainda não conferidas: ficam fora da lista até se saber se têm cópia.
    @State private var unread = Set<String>()
    @State private var toRead = 0
    @State private var listed = 0
    @State private var albums: [BackupAlbum] = []
    @State private var selected = Set<String>()
    @State private var expanded = Set<String>()
    @State private var toSend: [DriveItem]?
    @State private var errorMessage: String?

    var body: some View {
        List {
            if !auth.isSignedIn {
                Text("Entre no Google Drive para comparar.").foregroundStyle(.secondary)
            } else if let errorMessage {
                DriveErrorSection(message: errorMessage) { await load() }
            } else if driveItems == nil {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(listed == 0 ? "Lendo o Drive…" : "Lendo o Drive… \(Plural.count(listed, "arquivo", "arquivos"))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
            }

            if auth.isSignedIn, errorMessage == nil, driveItems != nil, !unread.isEmpty {
                Section {
                    ProgressView(value: Double(toRead - unread.count), total: Double(max(toRead, 1))) {
                        Text("Conferindo \(toRead - unread.count) de \(toRead) músicas").font(.footnote)
                    }
                } footer: {
                    Text("Só na primeira vez. Deixe o app aberto; a lista vai aparecendo.")
                }
            }

            if !auth.isSignedIn || errorMessage != nil || driveItems == nil {
                EmptyView()
            } else if albums.isEmpty {
                if unread.isEmpty {
                    ContentUnavailableView(
                        "Tudo guardado",
                        systemImage: "checkmark.icloud",
                        description: Text("Todas as músicas do iPhone têm cópia no seu Drive.")
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(albums) { album in
                        albumRow(album)
                        if expanded.contains(album.id) {
                            ForEach(album.tracks) { trackRow($0) }
                        }
                    }
                } header: {
                    let tracks = albums.flatMap(\.tracks)
                    Text("\(Plural.count(tracks.count, "música fora", "músicas fora")) do Drive · \(Self.size(tracks))")
                        .textCase(nil)
                }
            }
        }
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
        .refreshable { await load() }
        .task(id: auth.isSignedIn) {
            if auth.isSignedIn { await load() }
        }
        // Música apagada ou enviada: a lista se ajusta sem perguntar ao Google de novo.
        .onChange(of: offline.libraryRevision) { rebuild() }
        .onChange(of: finishedIDs) { rebuild() }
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
                        .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.title).lineLimit(2)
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

    private func load() async {
        errorMessage = nil
        do {
            let items = try await GoogleDriveService(auth: auth).myAudioFiles { listed = $0 }
            guard !Task.isCancelled else { return }
            await offline.linkDriveCopies(items, includingCopies: true) { left, total in
                let isFirst = driveItems == nil
                unread = left
                toRead = total
                driveItems = items
                // Refazer a cada música pesaria: a lista anda de dez em dez.
                if isFirst || left.count % 10 == 0 { rebuild() }
            }
        } catch {
            // Saiu da tela no meio: não é um erro para mostrar.
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    private func rebuild() {
        guard let driveItems else { return }
        let done = finishedIDs
        let missing = DriveLibraryIndex.notInDrive(tracks: offline.downloadedTracks, driveItems: driveItems)
            .filter { !done.contains($0.id) && !unread.contains($0.id) }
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
