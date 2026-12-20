import SwiftUI

/// "Organizar biblioteca": músicas repetidas e metades de pares 7.1.4 sem o outro arquivo.
struct LibraryOrganizerView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    @Environment(Surround714Player.self) private var surround714
    @State private var confirmDeleteExtras = false
    @State private var pendingCopy: DuplicateCopy?

    var body: some View {
        let groups = offline.duplicateGroups
        // Só os grupos com o mesmo nome de arquivo entram no "apagar todas".
        let safeGroups = groups.filter(\.namesMatch)
        let extraCount = safeGroups.reduce(0) { $0 + $1.extras.count }
        let extraBytes = safeGroups.reduce(Int64(0)) { $0 + $1.extraBytes }

        List {
            Section {
                if groups.isEmpty {
                    Label("Nenhuma música repetida", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(groups.count) música(s) repetida(s)")
                            .font(.headline)
                        Text("\(extraCount) cópia(s) a mais · \(ByteCountFormatter.string(fromByteCount: extraBytes, countStyle: .file)) podem ser liberados")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)

                    if extraCount > 0 {
                        Button(role: .destructive) {
                            confirmDeleteExtras = true
                        } label: {
                            Label("Apagar as cópias a mais", systemImage: "trash")
                        }
                    }
                    if safeGroups.count < groups.count {
                        Label("\(groups.count - safeGroups.count) grupo(s) com nomes de arquivo diferentes: podem ser mixagens diferentes. Ouça e apague uma a uma.", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("Duplicadas")
            } footer: {
                Text("Mesmo título, artista, canais e duração. Versões estéreo e multicanal da mesma música não contam como repetidas. Fica a melhor cópia (sem perda e maior); toque numa cópia para ouvir.")
            }

            ForEach(groups) { group in
                Section {
                    ForEach(group.copies) { copy in
                        copyRow(copy, isKeeper: copy.id == group.keeper.id)
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.keeper.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(group.namesMatch ? group.keeper.artist : "\(group.keeper.artist) · nomes diferentes, confira")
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
                        .swipeActions {
                            Button(role: .destructive) {
                                offline.delete(item)
                            } label: {
                                Label("Apagar", systemImage: "trash")
                            }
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
        .confirmationDialog(
            "Apagar \(extraCount) cópia(s) a mais do iPhone?",
            isPresented: $confirmDeleteExtras,
            titleVisibility: .visible
        ) {
            Button("Apagar e manter a melhor de cada", role: .destructive) {
                delete(safeGroups.flatMap(\.extras))
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Os arquivos são apagados do iPhone. No Drive nada muda.")
        }
        .confirmationDialog(
            "Apagar esta cópia do iPhone?",
            isPresented: Binding(get: { pendingCopy != nil }, set: { if !$0 { pendingCopy = nil } }),
            titleVisibility: .visible,
            presenting: pendingCopy
        ) { copy in
            Button("Apagar \(copy.formatLabel)", role: .destructive) {
                delete([copy])
                pendingCopy = nil
            }
        }
    }

    private func copyRow(_ copy: DuplicateCopy, isKeeper: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                play(copy)
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(image: offline.artworkImage(for: copy.main.artworkFilename, size: .thumb), cornerRadius: 6)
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

            Button {
                pendingCopy = copy
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
                    .frame(width: 36, height: 36)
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
        } else {
            Task { await player.play(track: copy.main, in: [copy.main]) }
        }
    }

    private func delete(_ copies: [DuplicateCopy]) {
        for pair in copies.compactMap(\.pair) { surround714.forget(pair) }
        offline.delete(copies.flatMap(\.files))
    }
}
