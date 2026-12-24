import SwiftUI

/// "Organizar biblioteca": buscar e apagar vários arquivos, músicas repetidas e metades de pares 7.1.4 sem o outro arquivo.
struct LibraryOrganizerView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    @Environment(Surround714Player.self) private var surround714
    @Environment(StemsPlayer.self) private var stems
    /// Apagar várias de uma vez passa pelo código (ver `LibraryCleanupView.swift`).
    @State private var request: DeleteRequest?
    @State private var pendingOrphan: DriveItem?

    var body: some View {
        let groups = offline.duplicateGroups
        // Só os grupos com o mesmo nome de arquivo entram no "apagar todas".
        let safeGroups = groups.filter(\.namesMatch)
        let extraCount = safeGroups.reduce(0) { $0 + $1.extras.count }
        let extraBytes = safeGroups.reduce(Int64(0)) { $0 + $1.extraBytes }

        List {
            Section {
                NavigationLink {
                    LibraryCleanupView()
                } label: {
                    Label("Buscar e apagar", systemImage: "checklist")
                }
            } footer: {
                Text("Todos os arquivos do iPhone: busque, marque vários e apague juntos.")
            }

            Section {
                if groups.isEmpty {
                    Label("Nenhuma música repetida", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    // As que podem sair sem ouvir, separadas das que precisam ser conferidas: um total só
                    // ("18 repetidas · 2 cópias a mais") parecia conta errada.
                    if extraCount > 0 {
                        summary(
                            Plural.count(extraCount, "cópia igual", "cópias iguais"),
                            "Mesmo nome de arquivo. Apagar libera \(ByteCountFormatter.string(fromByteCount: extraBytes, countStyle: .file))."
                        )
                        DeleteCopiesButton(copies: safeGroups.flatMap(\.extras), request: $request) {
                            Label(extraCount == 1 ? "Apagar a cópia a mais" : "Apagar as cópias a mais", systemImage: "trash")
                                .foregroundStyle(.red)
                        }
                    }
                    if safeGroups.count < groups.count {
                        summary(
                            Plural.count(groups.count - safeGroups.count, "música para conferir", "músicas para conferir"),
                            "Os nomes dos arquivos são diferentes: podem ser outras mixagens. Ouça e apague uma a uma."
                        )
                    }
                }
            } header: {
                Text("Duplicadas")
            } footer: {
                Text("Mesmo título, artista, canais e duração. Versões estéreo e multicanal da mesma música não contam como repetidas. Nas cópias iguais, fica a melhor (sem perda e maior). Toque numa cópia para ouvir.")
            }

            ForEach(groups) { group in
                Section {
                    ForEach(group.copies) { copy in
                        copyRow(copy, isKeeper: group.namesMatch && copy.id == group.keeper.id)
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.keeper.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(group.namesMatch ? group.keeper.artist : "\(group.keeper.artist) · confira antes de apagar")
                            .font(.caption)
                    }
                    .textCase(nil)
                }
            }

            if !offline.surroundOrphans.isEmpty {
                Section {
                    ForEach(offline.surroundOrphans) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.footnote).lineLimit(2)
                            Text(DuplicateFinder.location(of: item)).font(.caption2).foregroundStyle(.secondary)
                        }
                        .confirmDelete("Apagar “\(item.name)” do iPhone?", isPresented: $pendingOrphan.isRow(item)) {
                            offline.deleteCopies([DuplicateFinder.copy(of: item)], surround714: surround714, stems: stems)
                        }
                        .swipeActions {
                            // Sem role .destructive: a linha só pode sair depois da confirmação.
                            Button {
                                pendingOrphan = item
                            } label: {
                                Label("Apagar", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                    }
                } header: {
                    Text("7.1.4 sem a outra metade")
                } footer: {
                    Text("Cada faixa 7.1.4 precisa do arquivo [7.1.4 base] e do [7.1.4 alturas]. Envie a metade que falta ou deslize para apagar.")
                }
            }
        }
        .navigationTitle("Organizar biblioteca")
        .navigationBarTitleDisplayMode(.inline)
        .deleteWithCode($request)
    }

    private func summary(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func copyRow(_ copy: DuplicateCopy, isKeeper: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                play(copy)
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(filename: copy.main.artworkFilename, size: .thumb, cornerRadius: 6)
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(copy.formatLabel).font(.subheadline.weight(.semibold))
                            if isKeeper {
                                Text("Fica")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.16), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        Text(details(copy))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(copy.location)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            DeleteCopiesButton(copies: [copy], request: $request) {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Apagar esta cópia")
        }
    }

    private func details(_ copy: DuplicateCopy) -> String {
        var parts: [String] = []
        if copy.bytes > 0 { parts.append(ByteCountFormatter.string(fromByteCount: copy.bytes, countStyle: .file)) }
        if let d = copy.duration, d.isFinite, d > 0 {
            parts.append(DurationFormatter.rounded(d))
        }
        parts.append(copy.album)
        return parts.joined(separator: " · ")
    }

    private func play(_ copy: DuplicateCopy) {
        if let pair = copy.pair {
            surround714.play(pair, in: [pair])
        } else if StemsLibrary.isStemsFile(copy.main) {
            // No player comum só soaria a primeira faixa do arquivo (a voz).
            let track = StemsTrack(item: copy.main)
            stems.play(track, in: [track])
        } else {
            Task { await player.play(track: copy.main, in: [copy.main]) }
        }
    }
}
