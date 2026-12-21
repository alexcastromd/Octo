import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// Edição de informações da biblioteca. Tudo fica salvo no app, por cima das tags:
// o arquivo de música não é alterado, e "Restaurar" volta às tags do arquivo.
//
// Visual (v4): capa grande no topo com a cor dela ao fundo, prévia ao vivo do nome e do
// artista, campos com ícone e rótulo em cima (em vez de "rótulo … valor" numa linha só).

/// Editar uma faixa: nome, artista, álbum, número e capa.
struct TrackEditView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss

    let track: DriveItem

    @State private var title: String
    @State private var artist: String
    @State private var album: String
    @State private var albumArtist: String
    @State private var trackNumber: String
    @State private var discNumber: String
    @State private var newArtwork: UIImage?

    init(track: DriveItem) {
        self.track = track
        _title = State(initialValue: track.displayTitle)
        _artist = State(initialValue: track.metaArtist ?? "")
        _album = State(initialValue: track.metaAlbum ?? "")
        _albumArtist = State(initialValue: track.metaAlbumArtist ?? "")
        _trackNumber = State(initialValue: track.trackNumber.map(String.init) ?? "")
        _discNumber = State(initialValue: track.discNumber.map(String.init) ?? "")
    }

    private var currentArtwork: UIImage? {
        newArtwork ?? offline.artworkImage(for: track.artworkFilename, size: .medium)
    }

    private var hasUnsavedChanges: Bool {
        title != track.displayTitle
            || artist != (track.metaArtist ?? "")
            || album != (track.metaAlbum ?? "")
            || albumArtist != (track.metaAlbumArtist ?? "")
            || trackNumber != (track.trackNumber.map(String.init) ?? "")
            || discNumber != (track.discNumber.map(String.init) ?? "")
            || newArtwork != nil
    }

    var body: some View {
        EditorScaffold(
            title: "Editar faixa",
            artwork: currentArtwork,
            hasUnsavedChanges: hasUnsavedChanges,
            onSave: save
        ) {
            Section {
                EditorHeader(
                    artwork: currentArtwork,
                    selection: $newArtwork,
                    title: title.isEmpty ? track.displayTitle : title,
                    subtitle: [artist, album].filter { !$0.isEmpty }.joined(separator: " — "),
                    searchQuery: ArtworkSearch.query(
                        artist: albumArtist.isEmpty ? (artist.isEmpty ? track.displayArtist : artist) : albumArtist,
                        album: album.isEmpty ? track.displayAlbum : album,
                        title: title.isEmpty ? track.displayTitle : title
                    ),
                    note: "A capa nova vale para esta faixa (e aparece no álbum se ela for a primeira com capa). Para o álbum inteiro, edite pelo álbum."
                )
            }
            .editorHeaderRow()

            Section("Faixa") {
                FieldRow(icon: "music.note", label: "Nome", text: $title)
                FieldRow(icon: "music.mic", label: "Artista", text: $artist, prompt: track.displayArtist)
                NumberPairRow(trackNumber: $trackNumber, discNumber: $discNumber)
            }

            Section("Álbum") {
                FieldRow(icon: "square.stack", label: "Álbum", text: $album, prompt: track.displayAlbum) {
                    AlbumSuggestionMenu { picked in
                        album = picked.title
                        albumArtist = picked.artist
                    }
                }
                FieldRow(icon: "person.2", label: "Artista do álbum", text: $albumArtist, prompt: "Igual ao artista")
            }

            Section("Arquivo") {
                FileInfoRows(track: track)
            }

            if track.userEdits != nil {
                Section {
                    RestoreButton("Restaurar informações do arquivo") {
                        await offline.resetEdits(for: [track.id])
                        dismiss()
                    }
                } footer: {
                    Text("Desfaz as edições e volta às tags gravadas no arquivo.")
                }
            }
        }
    }

    private func save() {
        var edits = TrackEdits()
        edits.title = changed(title, from: track.displayTitle)
        edits.artist = changed(artist, from: track.metaArtist ?? "")
        edits.album = changed(album, from: track.metaAlbum ?? "")
        edits.albumArtist = changed(albumArtist, from: track.metaAlbumArtist ?? "")
        edits.trackNumber = changedNumber(trackNumber, from: track.trackNumber)
        edits.discNumber = changedNumber(discNumber, from: track.discNumber)
        guard !edits.isEmpty || newArtwork != nil else { return }
        if !edits.isEmpty {
            offline.applyEdits(edits, to: [track.id])
        }
        if let artwork = newArtwork {
            let id = track.id
            Task { @MainActor in
                await offline.applyEdits(TrackEdits(), to: [id], artwork: artwork)
            }
        }
    }
}

/// Editar um álbum inteiro: nome, artista do álbum, artista das faixas e capa.
struct AlbumEditView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss

    let album: AlbumGroup
    /// Avisado ao salvar (a tela do álbum usa para se reencontrar se o nome mudou).
    var onSaved: () -> Void = {}

    @State private var title: String
    @State private var albumArtist: String
    @State private var trackArtist: String
    @State private var newArtwork: UIImage?
    private let initialTrackArtist: String

    init(album: AlbumGroup, onSaved: @escaping () -> Void = {}) {
        self.album = album
        self.onSaved = onSaved
        _title = State(initialValue: album.title)
        _albumArtist = State(initialValue: album.artist)
        // Só preenche se todas as faixas tiverem o mesmo artista.
        let artists = Set(album.tracks.map(\.displayArtist))
        let commonArtist = artists.count == 1 ? (artists.first ?? "") : ""
        initialTrackArtist = commonArtist
        _trackArtist = State(initialValue: commonArtist)
    }

    private var trackIDs: Set<String> { Set(album.tracks.map(\.id)) }
    private var hasEdits: Bool { album.tracks.contains { $0.userEdits != nil } }

    private var currentArtwork: UIImage? {
        newArtwork ?? offline.artworkImage(for: album.artworkFilename, size: .medium)
    }

    private var hasUnsavedChanges: Bool {
        title != album.title
            || albumArtist != album.artist
            || trackArtist != initialTrackArtist
            || newArtwork != nil
    }

    var body: some View {
        EditorScaffold(
            title: "Editar álbum",
            artwork: currentArtwork,
            hasUnsavedChanges: hasUnsavedChanges,
            onSave: { save(); onSaved() }
        ) {
            Section {
                EditorHeader(
                    artwork: currentArtwork,
                    selection: $newArtwork,
                    title: title.isEmpty ? album.title : title,
                    subtitle: albumArtist.isEmpty ? album.artist : albumArtist,
                    searchQuery: ArtworkSearch.query(
                        artist: albumArtist.isEmpty ? album.artist : albumArtist,
                        album: title.isEmpty ? album.title : title
                    ),
                    note: "A capa é aplicada às \(album.tracks.count) faixas do álbum."
                )
            }
            .editorHeaderRow()

            Section {
                FieldRow(icon: "square.stack", label: "Álbum", text: $title)
                FieldRow(icon: "person.2", label: "Artista do álbum", text: $albumArtist)
                FieldRow(icon: "music.mic", label: "Artista das faixas", text: $trackArtist, prompt: "Vários (não alterar)")
            } footer: {
                Text("\"Artista das faixas\" em branco mantém o artista de cada faixa.")
            }

            Section("Faixas") {
                ForEach(album.tracks) { track in
                    HStack(spacing: 10) {
                        Text(track.trackNumber.map(String.init) ?? "–")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                        Text(track.displayTitle)
                            .lineLimit(1)
                        Spacer()
                        if let badge = track.channelBadge {
                            ChannelChip(text: badge)
                        }
                    }
                }
            }

            if hasEdits {
                Section {
                    RestoreButton("Restaurar informações dos arquivos") {
                        await offline.resetEdits(for: trackIDs)
                        onSaved()
                        dismiss()
                    }
                }
            }
        }
    }

    private func save() {
        var edits = TrackEdits()
        edits.album = changed(title, from: album.title)
        edits.albumArtist = changed(albumArtist, from: album.artist)
        let originalArtists = Set(album.tracks.map(\.displayArtist))
        if originalArtists.count == 1 {
            edits.artist = changed(trackArtist, from: originalArtists.first ?? "")
        } else {
            let typed = trackArtist.trimmingCharacters(in: .whitespacesAndNewlines)
            edits.artist = typed.isEmpty ? nil : typed
        }
        guard !edits.isEmpty || newArtwork != nil else { return }
        let ids = trackIDs
        if !edits.isEmpty {
            offline.applyEdits(edits, to: ids)
        }
        if let artwork = newArtwork {
            Task { @MainActor in
                await offline.applyEdits(TrackEdits(), to: ids, artwork: artwork)
            }
        }
    }
}

/// Editar várias faixas juntas (ex.: as "Sem informações" ou as escolhidas num álbum):
/// artista, álbum e capa de uma vez. Se o álbum digitado não existir, ele passa a existir.
struct BatchEditView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss

    let tracks: [DriveItem]
    var onSaved: () -> Void = {}

    @State private var artist = ""
    @State private var album = ""
    @State private var albumArtist = ""
    @State private var numberTracks = false
    @State private var newArtwork: UIImage?
    /// Valores com que a tela abriu: só o que for MUDADO é gravado (antes, abrir só para
    /// trocar a capa gravava artista e álbum como edição em todas as faixas).
    private let initialArtist: String
    private let initialAlbum: String
    private let initialAlbumArtist: String

    init(tracks: [DriveItem], onSaved: @escaping () -> Void = {}) {
        self.tracks = tracks
        self.onSaved = onSaved
        // Se todas já têm o mesmo valor, começa preenchido.
        func common(_ values: [String?]) -> String {
            let set = Set(values.map { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines) })
            return set.count == 1 ? (set.first ?? "") : ""
        }
        let a = common(tracks.map(\.metaArtist))
        let al = common(tracks.map(\.metaAlbum))
        let aa = common(tracks.map(\.metaAlbumArtist))
        initialArtist = a
        initialAlbum = al
        initialAlbumArtist = aa
        _artist = State(initialValue: a)
        _album = State(initialValue: al)
        _albumArtist = State(initialValue: aa)
    }

    /// Ordem para numerar: pelo nome do arquivo (normalmente "01 …", "02 …").
    private var orderedTracks: [DriveItem] {
        tracks.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Texto inicial do "Internet": o que está nos campos (que já abrem com o valor em comum).
    private var batchSearchQuery: String {
        ArtworkSearch.query(
            artist: albumArtist.isEmpty ? artist : albumArtist,
            album: album,
            title: tracks.count == 1 ? (tracks.first?.displayTitle ?? "") : ""
        )
    }

    /// Capa em comum (se todas usam a mesma), para a prévia.
    private var sharedArtwork: UIImage? {
        let files = Set(tracks.map { $0.artworkFilename ?? "" })
        guard files.count == 1, let file = files.first, !file.isEmpty else { return nil }
        return offline.artworkImage(for: file, size: .medium)
    }

    private var hasUnsavedChanges: Bool {
        artist != initialArtist
            || album != initialAlbum
            || albumArtist != initialAlbumArtist
            || numberTracks
            || newArtwork != nil
    }

    var body: some View {
        EditorScaffold(
            title: tracks.count == 1 ? "Editar 1 faixa" : "Editar \(tracks.count) faixas",
            artwork: newArtwork ?? sharedArtwork,
            hasUnsavedChanges: hasUnsavedChanges,
            onSave: { save(); onSaved() },
            saveDisabled: tracks.isEmpty
        ) {
            Section {
                EditorHeader(
                    artwork: newArtwork ?? sharedArtwork,
                    selection: $newArtwork,
                    title: album.isEmpty ? "\(tracks.count) faixas" : album,
                    subtitle: artist.isEmpty ? "Vários artistas" : artist,
                    searchQuery: batchSearchQuery,
                    note: "Só o que você mudar é gravado; campos em branco não mudam nada."
                )
            }
            .editorHeaderRow()

            Section {
                FieldRow(icon: "music.mic", label: "Artista", text: $artist, prompt: "Manter o de cada faixa")
                FieldRow(icon: "square.stack", label: "Álbum", text: $album, prompt: "Manter o de cada faixa") {
                    AlbumSuggestionMenu { picked in
                        album = picked.title
                        albumArtist = picked.artist
                        if artist.isEmpty { artist = picked.artist }
                    }
                }
                FieldRow(icon: "person.2", label: "Artista do álbum", text: $albumArtist, prompt: "Igual ao artista")
            } footer: {
                Text("Um álbum novo é criado com o nome que você digitar.")
            }

            Section {
                Toggle(isOn: $numberTracks) {
                    Label("Numerar as faixas (1, 2, 3…)", systemImage: "list.number")
                }
            } footer: {
                Text("Na ordem do nome do arquivo: \(orderedTracks.prefix(3).map(\.name).joined(separator: ", "))\(tracks.count > 3 ? "…" : "")")
            }
        }
    }

    private func save() {
        func filled(_ s: String) -> String? {
            let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? nil : v
        }
        var edits = TrackEdits()
        edits.artist = changed(artist, from: initialArtist)
        edits.album = changed(album, from: initialAlbum)
        edits.albumArtist = changed(albumArtist, from: initialAlbumArtist)
        // Álbum novo sem "artista do álbum": usa o artista digitado, para o álbum ficar
        // agrupado num lugar só.
        if edits.album != nil, edits.albumArtist == nil, filled(albumArtist) == nil {
            edits.albumArtist = filled(artist)
        }
        let ids = Set(tracks.map(\.id))
        if !edits.isEmpty {
            offline.applyEdits(edits, to: ids)
        }
        if numberTracks {
            var numbers: [String: TrackEdits] = [:]
            for (idx, track) in orderedTracks.enumerated() {
                numbers[track.id] = TrackEdits(trackNumber: idx + 1)
            }
            offline.applyEdits(perTrack: numbers)
        }
        if let artwork = newArtwork {
            Task { @MainActor in
                await offline.applyEdits(TrackEdits(), to: ids, artwork: artwork)
            }
        }
    }
}

/// Mudar faixas de álbum: para um álbum que já existe ou para um novo.
/// Só muda a informação no app; os arquivos continuam onde estão.
struct MoveToAlbumView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss

    let tracks: [DriveItem]
    /// Álbum de onde as faixas saem (não aparece na lista).
    var currentAlbumID: String? = nil
    var onDone: () -> Void = {}

    @State private var newTitle = ""
    @State private var newArtist: String
    @State private var query = ""

    init(tracks: [DriveItem], currentAlbumID: String? = nil, onDone: @escaping () -> Void = {}) {
        self.tracks = tracks
        self.currentAlbumID = currentAlbumID
        self.onDone = onDone
        let artists = Set(tracks.map(\.displayArtist))
        _newArtist = State(initialValue: artists.count == 1 ? (artists.first ?? "") : "")
    }

    private var albums: [AlbumGroup] {
        offline.albums.filter { a in
            a.id != currentAlbumID && a.title != DriveItem.noAlbumTitle
                && (query.isEmpty || a.title.localizedStandardContains(query) || a.artist.localizedStandardContains(query))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        ArtworkStack(images: tracks.prefix(3).map { offline.artworkImage(for: $0.artworkFilename, size: .thumb) })
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tracks.count == 1 ? tracks[0].displayTitle : "\(tracks.count) faixas")
                                .font(.headline)
                                .lineLimit(1)
                            Text(tracks.prefix(3).map(\.displayTitle).joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if query.isEmpty {
                    Section {
                        FieldRow(icon: "plus.square.on.square", label: "Nome do álbum novo", text: $newTitle, prompt: "Ex.: Memórias Póstumas (Upmix)")
                        FieldRow(icon: "person.2", label: "Artista do álbum", text: $newArtist, prompt: "Artista")
                        Button {
                            move(to: newTitle, artist: newArtist)
                        } label: {
                            Label("Criar álbum e mover", systemImage: "arrow.right.circle.fill")
                                .fontWeight(.semibold)
                        }
                        .disabled(newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                    } header: {
                        Text("Novo álbum")
                    }
                }

                Section {
                    ForEach(albums) { album in
                        Button {
                            move(to: album.title, artist: album.artist)
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(
                                    image: offline.artworkImage(for: album.artworkFilename, size: .thumb),
                                    cornerRadius: 8,
                                    symbolName: "square.stack.fill"
                                )
                                .frame(width: 46, height: 46)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(album.title).foregroundStyle(.primary).lineLimit(1)
                                    Text("\(album.artist) · \(album.tracks.count) faixa\(album.tracks.count == 1 ? "" : "s")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Álbuns da biblioteca")
                }
            }
            .navigationTitle("Mudar de álbum")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Buscar álbum")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
            }
        }
    }

    private func move(to title: String, artist: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var edits = TrackEdits()
        edits.album = name
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        edits.albumArtist = a.isEmpty ? nil : a
        offline.applyEdits(edits, to: Set(tracks.map(\.id)))
        dismiss()
        onDone()
    }
}

// MARK: - Peças compartilhadas

/// Texto novo só se mudou e não está vazio (campo apagado = mantém o do arquivo).
private func changed(_ value: String, from original: String) -> String? {
    let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !v.isEmpty, v != original.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
    return v
}

private func changedNumber(_ value: String, from original: Int?) -> Int? {
    guard let n = Int(value.trimmingCharacters(in: .whitespaces)), n > 0, n != original else { return nil }
    return n
}

/// Moldura comum das telas de edição: fundo com a cor da capa, Cancelar e Salvar.
private struct EditorScaffold<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDiscard = false
    let title: String
    let artwork: UIImage?
    var hasUnsavedChanges = false
    let onSave: () -> Void
    var saveDisabled = false
    let content: Content
    @State private var tint: Color?

    init(
        title: String,
        artwork: UIImage?,
        hasUnsavedChanges: Bool = false,
        onSave: @escaping () -> Void,
        saveDisabled: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.artwork = artwork
        self.hasUnsavedChanges = hasUnsavedChanges
        self.onSave = onSave
        self.saveDisabled = saveDisabled
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            Form { content }
                .scrollContentBackground(.hidden)
                .background {
                    ArtworkTintBackground(tint: tint)
                        .ignoresSafeArea()
                }
                .onChange(of: artwork.map(ObjectIdentifier.init), initial: true) { _, _ in
                    tint = ArtworkTint.color(from: artwork).map { Color($0) }
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancelar") {
                            if hasUnsavedChanges {
                                confirmDiscard = true
                            } else {
                                dismiss()
                            }
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Salvar") {
                            onSave()
                            dismiss()
                        }
                        .fontWeight(.semibold)
                        .disabled(saveDisabled)
                    }
                }
                .confirmationDialog(
                    "Descartar alterações?",
                    isPresented: $confirmDiscard,
                    titleVisibility: .visible
                ) {
                    Button("Descartar alterações", role: .destructive) {
                        dismiss()
                    }
                    Button("Continuar editando", role: .cancel) {}
                } message: {
                    Text("As edições que você fez ainda não foram salvas.")
                }
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
    }
}

private extension View {
    /// Linha do cabeçalho sem o cartão branco do Form.
    func editorHeaderRow() -> some View {
        listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
    }
}

/// Capa grande, botões para trocar e prévia ao vivo do nome e do artista.
private struct EditorHeader: View {
    let artwork: UIImage?
    @Binding var selection: UIImage?
    let title: String
    let subtitle: String
    /// Texto inicial do "Internet" (artista e álbum, sem os textos de exemplo da tela).
    let searchQuery: String
    let note: String

    @State private var photoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var showWebSearch = false
    @State private var loadError: String?

    var body: some View {
        VStack(spacing: 14) {
            ArtworkView(image: artwork, cornerRadius: 18, symbolName: "square.stack.fill")
                .frame(width: 176, height: 176)
                .shadow(color: .black.opacity(0.28), radius: 22, y: 12)
                .overlay(alignment: .topTrailing) {
                    if selection != nil {
                        Text("Nova")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor, in: Capsule())
                            .foregroundStyle(.white)
                            .offset(x: 8, y: -8)
                    }
                }
                .animation(.snappy, value: selection != nil)

            VStack(spacing: 3) {
                Text(title)
                    .font(.title3.weight(.bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 24)
            .contentTransition(.opacity)

            OctoGlassContainer(spacing: 10) {
                HStack(spacing: 10) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        capsule("Fotos", icon: "photo.on.rectangle")
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        capsule("Arquivos", icon: "folder")
                    }
                    Button {
                        showWebSearch = true
                    } label: {
                        capsule("Internet", icon: "globe")
                    }
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
            }

            // Fica numa linha própria: com quatro botões a linha passava da largura do iPhone.
            if selection != nil {
                Button {
                    selection = nil
                    photoItem = nil
                } label: {
                    Label("Desfazer nova capa", systemImage: "arrow.uturn.backward")
                        .font(.footnote.weight(.semibold))
                }
            }

            if let loadError {
                Text(loadError)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .task(id: photoItem) {
            guard let item = photoItem else { return }
            let data = try? await item.loadTransferable(type: Data.self)
            // SwiftUI cancela automaticamente a carga anterior se outra foto for escolhida.
            guard !Task.isCancelled else { return }
            if let data, let image = UIImage(data: data) {
                selection = image
                loadError = nil
            } else {
                loadError = "Não foi possível abrir essa imagem."
            }
        }
        .sheet(isPresented: $showWebSearch) {
            // Busca com o que está na tela (artista + álbum); dá para mudar o texto lá.
            ArtworkSearchView(initialQuery: searchQuery) { image in
                selection = image
                photoItem = nil
                loadError = nil
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                selection = image
                loadError = nil
            } else {
                loadError = "Não foi possível abrir essa imagem."
            }
        }
    }

    private func capsule(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
    }
}

/// Campo com ícone e rótulo em cima do valor.
private struct FieldRow<Accessory: View>: View {
    let icon: String
    let label: String
    @Binding var text: String
    var prompt: String?
    var numeric = false
    let accessory: Accessory

    init(
        icon: String, label: String, text: Binding<String>, prompt: String? = nil, numeric: Bool = false,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.icon = icon
        self.label = label
        self._text = text
        self.prompt = prompt
        self.numeric = numeric
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 12) {
            FieldIcon(name: icon)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(prompt ?? label, text: $text)
                    .font(.body)
                    .keyboardType(numeric ? .numberPad : .default)
                    .textInputAutocapitalization(numeric ? .never : .words)
            }
            accessory
        }
        .padding(.vertical, 2)
    }
}

private extension FieldRow where Accessory == EmptyView {
    init(icon: String, label: String, text: Binding<String>, prompt: String? = nil, numeric: Bool = false) {
        self.init(icon: icon, label: label, text: text, prompt: prompt, numeric: numeric) { EmptyView() }
    }
}

private struct FieldIcon: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .frame(width: 30, height: 30)
            .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Nº da faixa e disco lado a lado, com − e +.
private struct NumberPairRow: View {
    @Binding var trackNumber: String
    @Binding var discNumber: String

    var body: some View {
        HStack(spacing: 12) {
            FieldIcon(name: "number")
            NumberField(label: "Faixa", value: $trackNumber)
            Divider().frame(height: 34)
            NumberField(label: "Disco", value: $discNumber)
        }
        .padding(.vertical, 2)
    }
}

private struct NumberField: View {
    let label: String
    @Binding var value: String

    private var number: Int { Int(value) ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                TextField("–", text: $value)
                    .keyboardType(.numberPad)
                    .font(.body.monospacedDigit())
                    .frame(minWidth: 28)
                stepButton("minus") { if number > 1 { value = String(number - 1) } }
                    .disabled(number <= 1)
                stepButton("plus") { value = String(number + 1) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stepButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.caption.weight(.bold))
                .frame(width: 26, height: 26)
                .background(Color.secondary.opacity(0.14), in: Circle())
        }
        .buttonStyle(.borderless)
    }
}

/// Atalho: preencher com um álbum que já existe.
private struct AlbumSuggestionMenu: View {
    @Environment(OfflineManager.self) private var offline
    let onPick: (AlbumGroup) -> Void

    var body: some View {
        let albums = offline.albums.filter { $0.title != DriveItem.noAlbumTitle }
        if !albums.isEmpty {
            Menu {
                ForEach(albums.prefix(60)) { album in
                    Button("\(album.title) — \(album.artist)") { onPick(album) }
                }
            } label: {
                Image(systemName: "chevron.up.chevron.down.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accentColor)
            }
            .accessibilityLabel("Usar um álbum que já existe")
        }
    }
}

/// O que o arquivo é (só leitura): formato, canais, duração, tamanho e onde está.
private struct FileInfoRows: View {
    let track: DriveItem

    var body: some View {
        HStack(spacing: 8) {
            ChannelChip(text: track.formatBadge)
            if let badge = track.channelBadge { ChannelChip(text: badge, accent: true) }
            if let d = track.durationSeconds, d.isFinite, d > 0 {
                ChannelChip(text: DurationFormatter.rounded(d))
            }
            if let size = track.formattedSize { ChannelChip(text: size) }
        }
        LabeledContent("Arquivo") {
            Text(track.name)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.subheadline)
        LabeledContent("Local", value: DuplicateFinder.location(of: track))
            .font(.subheadline)
    }
}

private struct ChannelChip: View {
    let text: String
    var accent = false

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background((accent ? Color.accentColor : Color.secondary).opacity(accent ? 0.16 : 0.12), in: Capsule())
            .foregroundStyle(accent ? Color.accentColor : Color.secondary)
    }
}

/// Até três capas empilhadas (prévia das faixas escolhidas).
private struct ArtworkStack: View {
    let images: [UIImage?]

    var body: some View {
        ZStack {
            ForEach(Array(images.enumerated().reversed()), id: \.offset) { idx, image in
                ArtworkView(image: image, cornerRadius: 8)
                    .frame(width: 48, height: 48)
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                    .offset(x: CGFloat(idx) * 8, y: CGFloat(idx) * -4)
            }
        }
        .frame(width: 66, height: 60, alignment: .leading)
    }
}

private struct RestoreButton: View {
    let title: String
    let action: @MainActor () async -> Void
    @State private var working = false

    init(_ title: String, action: @escaping @MainActor () async -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(role: .destructive) {
            working = true
            Task { await action() }
        } label: {
            HStack {
                Label(title, systemImage: "arrow.counterclockwise")
                Spacer()
                if working { ProgressView() }
            }
        }
        .disabled(working)
    }
}
