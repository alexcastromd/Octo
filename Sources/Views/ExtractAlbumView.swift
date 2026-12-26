import SwiftUI

/// Marca de uma vez as músicas de uma versão ("v12 · 14 músicas"), para extrair ou editar juntas.
/// Só aparece no álbum que mistura versões.
struct SelectVersionMenu: View {
    let tracks: [DriveItem]
    let onSelect: (Set<String>) -> Void

    var body: some View {
        let groups = VersionTag.groups(in: tracks)
        if !groups.isEmpty {
            Menu {
                ForEach(groups) { group in
                    Button("\(group.name) · \(Plural.count(group.trackIDs.count, "música", "músicas"))") {
                        onSelect(group.trackIDs)
                    }
                }
            } label: {
                Label("Selecionar uma versão", systemImage: "square.on.square")
            }
        }
    }
}

/// "Extrair para novo álbum": as músicas escolhidas viram outro álbum, igual ao de origem (artista,
/// capa e números), só com outro nome. Os arquivos não mudam. Vale para a Biblioteca e o Estúdio.
struct ExtractAlbumView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss

    let tracks: [DriveItem]
    let albumTitle: String
    let albumArtist: String
    let artworkFilename: String?
    /// Nomes dos outros álbuns do mesmo artista: repetir um juntaria as músicas a ele.
    let existingTitles: [String]
    let onDone: () -> Void

    @State private var title: String

    init(
        tracks: [DriveItem], albumTitle: String, albumArtist: String, artworkFilename: String?,
        existingTitles: [String], onDone: @escaping () -> Void
    ) {
        self.tracks = tracks
        self.albumTitle = albumTitle
        self.albumArtist = albumArtist
        self.artworkFilename = artworkFilename
        self.existingTitles = existingTitles
        self.onDone = onDone
        _title = State(initialValue: VersionTag.suggestedAlbumTitle(albumTitle, for: tracks))
    }

    private var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func isSame(_ a: String, _ b: String) -> Bool {
        LibraryGrouping.normalize(a) == LibraryGrouping.normalize(b)
    }

    private var footer: String {
        if isSame(name, albumTitle) { return "Use um nome diferente do álbum atual." }
        if existingTitles.contains(where: { isSame($0, name) }) {
            return "Já existe um álbum com esse nome: as músicas vão entrar nele."
        }
        return "Mesmo artista, capa e números das faixas. Os arquivos não mudam; para voltar, use Restaurar em Editar informações."
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        ArtworkView(
                            filename: tracks.compactMap(\.artworkFilename).first ?? artworkFilename,
                            size: .medium, cornerRadius: 10, symbolName: "square.stack.fill"
                        )
                        .frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(name.isEmpty ? albumTitle : name)
                                .font(.headline)
                                .lineLimit(2)
                            Text("\(albumArtist) · \(Plural.count(tracks.count, "música", "músicas"))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    TextField("Nome do novo álbum", text: $title, axis: .vertical)
                } header: {
                    Text("Nome do novo álbum")
                } footer: {
                    Text(footer)
                }

                Section("Músicas") {
                    ForEach(tracks) { track in
                        Text(track.displayTitle)
                            .font(.subheadline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            .navigationTitle("Extrair para novo álbum")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Extrair") { extract() }
                        .fontWeight(.semibold)
                        .disabled(name.isEmpty || isSame(name, albumTitle))
                }
            }
        }
    }

    private func extract() {
        var changes: [String: TrackEdits] = [:]
        for track in tracks {
            var edits = TrackEdits()
            edits.album = name
            edits.albumArtist = albumArtist
            // Grava a capa mostrada: a que não tem capa própria usava a do álbum, que ficou para trás.
            edits.artworkFilename = track.artworkFilename ?? artworkFilename
            changes[track.id] = edits
        }
        offline.applyEdits(perTrack: changes)
        dismiss()
        onDone()
    }
}
