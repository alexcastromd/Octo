import SwiftUI

/// Uma música na lista de Minhas versões: quantas versões tem e em quais formatos.
struct VersionGroupRow: View {
    let group: SongVersionGroup

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(filename: group.artwork, size: .thumb, cornerRadius: 10, symbolName: "square.on.square")
                .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title)
                    .lineLimit(1)
                if !group.artist.isEmpty {
                    Text(group.artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(Self.summary(group))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "3 versões · Estéreo, 7.1, Stems"
    static func summary(_ group: SongVersionGroup) -> String {
        var badges: [String] = []
        for track in group.tracks {
            let badge = SongVersions.badge(for: track)
            if !badges.contains(badge) { badges.append(badge) }
        }
        return "\(Plural.count(group.count, "versão", "versões")) · \(badges.joined(separator: ", "))"
    }
}

/// Músicas com mais de uma versão na Biblioteca e no Estúdio.
struct VersionsListView: View {
    @Environment(OfflineManager.self) private var offline
    /// Busca da tela da Biblioteca que mostra esta lista.
    var searchText = ""
    @State private var creating = false

    var body: some View {
        List {
            Section {
                ForEach(Self.search(offline.versionGroups, query: searchText)) { group in
                    NavigationLink {
                        VersionDetailView(groupID: group.id)
                    } label: {
                        VersionGroupRow(group: group)
                    }
                }
            } footer: {
                if !offline.versionGroups.isEmpty, searchText.isEmpty {
                    Text("Músicas que você tem em mais de uma versão: estúdio, ao vivo, 7.1, stems… Faltou alguma? Toque em + para juntar.")
                }
            }
        }
        .listStyle(.plain)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    creating = true
                } label: {
                    Label("Juntar versões", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $creating) {
            VersionGroupComposerView()
        }
        .overlay {
            if offline.versionGroups.isEmpty {
                ContentUnavailableView {
                    Label("Nenhuma música com versões", systemImage: "square.on.square")
                } description: {
                    Text("Quando você tiver a mesma música em mais de uma versão, elas aparecem juntas aqui.")
                } actions: {
                    Button { creating = true } label: {
                        Text("Juntar versões").foregroundStyle(Color(.systemBackground))
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    /// Pelo nome da música, pelo artista ou por qualquer versão dela.
    static func search(_ groups: [SongVersionGroup], query: String) -> [SongVersionGroup] {
        guard !query.isEmpty else { return groups }
        return groups.filter { group in
            group.title.localizedStandardContains(query)
                || group.artist.localizedStandardContains(query)
                || group.tracks.contains {
                    $0.name.localizedStandardContains(query) || $0.displayAlbum.localizedStandardContains(query)
                }
        }
    }
}

/// Todas as versões de uma música. Tocar numa linha toca aquela versão.
struct VersionDetailView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    @Environment(\.dismiss) private var dismiss
    let groupID: String
    @State private var compareFrom: DriveItem?
    @State private var editing: DriveItem?
    @State private var adding = false
    @State private var renaming = false
    @State private var newName = ""

    private var group: SongVersionGroup? {
        offline.versionGroups.first { $0.id == groupID }
    }

    var body: some View {
        List {
            if let group {
                header(group)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                if group.studio.isEmpty {
                    Section { rows(group.library, in: group) }
                } else {
                    if !group.library.isEmpty {
                        Section("Na Biblioteca") { rows(group.library, in: group) }
                    }
                    Section("No Estúdio") { rows(group.studio, in: group) }
                }

                Section {
                    Button { adding = true } label: {
                        Label("Adicionar versão…", systemImage: "plus")
                    }
                } footer: {
                    Text("Alguma não é esta música? Segure nela e toque em “Não é esta música”.")
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(group?.title ?? "Versões")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let group {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            newName = group.title
                            renaming = true
                        } label: {
                            Label("Renomear", systemImage: "pencil")
                        }
                    } label: {
                        Label("Mais", systemImage: "ellipsis")
                    }
                }
            }
        }
        .sheet(isPresented: $adding) {
            if let group { VersionGroupComposerView(addingTo: group) }
        }
        // A música ficou com uma versão só (ou foi juntada a outra): volta em vez de mostrar uma tela vazia.
        .onChange(of: group == nil) { _, gone in
            if gone { dismiss() }
        }
        .alert("Nome da música", isPresented: $renaming) {
            TextField("Nome", text: $newName)
            Button("Cancelar", role: .cancel) {}
            Button("Salvar") { offline.renameVersionGroup(groupID, to: newName) }
        } message: {
            Text("Só muda o nome aqui; as faixas continuam como estão.")
        }
        .sheet(item: $compareFrom) { first in
            CompareFlowView(first: first, suggested: group?.library)
        }
        .sheet(item: $editing) { TrackEditView(track: $0) }
    }

    private func header(_ group: SongVersionGroup) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ArtworkView(filename: group.artwork, size: .thumb, cornerRadius: 14, symbolName: "square.on.square")
                    .frame(width: 92, height: 92)
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    if !group.artist.isEmpty {
                        Text(group.artist)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(Plural.count(group.count, "versão", "versões"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            // Os stems tocam em outro player e não entram no A/B.
            if group.library.count > 1 {
                Button {
                    compareFrom = group.library.first
                } label: {
                    Label("Comparar no mesmo ponto", systemImage: "arrow.left.arrow.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
        .padding(.vertical, 6)
    }

    private func rows(_ tracks: [DriveItem], in group: SongVersionGroup) -> some View {
        ForEach(tracks) { track in
            Button {
                Task { await player.play(track: track, in: group.tracks) }
            } label: {
                LibraryTrackRow(
                    track: track,
                    title: SongVersions.label(for: track),
                    subtitle: SongVersions.detail(for: track, among: group.tracks),
                    badge: SongVersions.badge(for: track)
                )
            }
            .buttonStyle(.plain)
            .contextMenu { menu(track, in: group) }
        }
    }

    @ViewBuilder
    private func menu(_ track: DriveItem, in group: SongVersionGroup) -> some View {
        if !StemsLibrary.isStemsFile(track) {
            QueueContextMenu(track: track)
            if group.library.count > 1 {
                Button { compareFrom = track } label: {
                    Label("Comparar com…", systemImage: "arrow.left.arrow.right")
                }
            }
        }
        Button { editing = track } label: {
            Label("Editar informações", systemImage: "pencil")
        }
        Divider()
        Button { offline.separateVersion(track) } label: {
            Label("Não é esta música", systemImage: "square.slash")
        }
        if offline.hasManualVersionGroup(track) {
            Button { offline.resetVersionGroup(track) } label: {
                Label("Voltar ao agrupamento automático", systemImage: "arrow.uturn.backward")
            }
        }
    }
}

// MARK: - A partir de uma música

/// Música a mostrar na folha de versões.
struct VersionGroupRef: Identifiable {
    let id: String
}

/// No menu de uma música: mostra as versões dela ou, se não tem outras, deixa juntar.
struct VersionsMenuButton: View {
    @Environment(OfflineManager.self) private var offline
    let track: DriveItem
    @Binding var actions: TrackActionState

    var body: some View {
        if let group = offline.versionGroup(containing: track) {
            Button { actions.versions = VersionGroupRef(id: group.id) } label: {
                Label("Ver as \(group.count) versões", systemImage: "square.on.square")
            }
        } else {
            Button { actions.version = track } label: {
                Label("Juntar com outra versão…", systemImage: "square.on.square")
            }
        }
    }
}

/// As versões de uma música numa folha, abertas pelo menu dela.
struct VersionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let groupID: String

    var body: some View {
        NavigationStack {
            VersionDetailView(groupID: groupID)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Fechar") { dismiss() }
                    }
                }
        }
    }
}

// MARK: - Juntar à mão

/// Junta faixas como versões da mesma música (ou adiciona a uma que já existe).
/// As faixas continuam nos álbuns delas.
struct VersionGroupComposerView: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(\.dismiss) private var dismiss

    /// Música que recebe as faixas (nil = juntar as escolhidas).
    var addingTo: SongVersionGroup? = nil
    var onDone: () -> Void = {}

    @State private var name: String
    @State private var selected: [DriveItem]
    @State private var query = ""
    /// Nome de música de cada faixa, lido uma vez (a cada letra digitada só compara textos).
    @State private var songKeys: [String: String] = [:]

    init(initialTracks: [DriveItem] = [], addingTo: SongVersionGroup? = nil, onDone: @escaping () -> Void = {}) {
        self.addingTo = addingTo
        self.onDone = onDone
        _selected = State(initialValue: initialTracks)
        _name = State(initialValue: initialTracks.first.map { SongVersions.parse($0.displayTitle).song } ?? "")
    }

    private var allTracks: [DriveItem] { offline.libraryTracks + offline.stemsTracks.map(\.item) }
    private var selectedIDs: Set<String> { Set(selected.map(\.id)) }
    private var excludedIDs: Set<String> { Set(addingTo?.tracks.map(\.id) ?? []) }

    /// Com nome parecido (ex.: "Catedral" acha "Catedral (5.1)" do álbum).
    private var suggestions: [DriveItem] {
        guard query.isEmpty else { return [] }
        let key = SongVersions.key(addingTo?.title ?? name)
        guard key.count >= 2 else { return [] }
        return allTracks.filter { t in
            !selectedIDs.contains(t.id) && !excludedIDs.contains(t.id)
                && (songKeys[t.id] ?? "").contains(key)
        }
    }

    private var results: [DriveItem] {
        guard !query.isEmpty else { return [] }
        return allTracks.filter { t in
            !excludedIDs.contains(t.id)
                && (t.displayTitle.localizedStandardContains(query)
                    || t.displayArtist.localizedStandardContains(query)
                    || t.displayAlbum.localizedStandardContains(query)
                    || t.name.localizedStandardContains(query))
        }
    }

    /// As escolhidas e as outras versões que cada uma já tem: juntar duas músicas não deixa nenhuma para trás.
    private var tracksToSave: [DriveItem] {
        var seen = excludedIDs
        return selected
            .flatMap { [$0] + (offline.versionGroup(containing: $0)?.tracks ?? []) }
            .filter { seen.insert($0.id).inserted }
    }

    private var canSave: Bool {
        if addingTo != nil { return !selected.isEmpty }
        return tracksToSave.count > 1 && !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            List {
                if addingTo == nil {
                    Section("Nome da música") {
                        TextField("Ex.: Catedral", text: $name)
                            .textInputAutocapitalization(.words)
                    }
                }

                Section {
                    if selected.isEmpty {
                        Text("Busque ou toque nas parecidas para escolher as versões.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(selected) { row($0, isSelected: true) }
                } header: {
                    Text(selected.isEmpty ? "Versões" : "Versões escolhidas (\(selected.count))")
                } footer: {
                    if addingTo == nil, tracksToSave.count == 1 {
                        Text("Escolha pelo menos mais uma.")
                    }
                }

                if !suggestions.isEmpty {
                    Section("Parecidas") {
                        ForEach(suggestions) { row($0, isSelected: false) }
                    }
                }

                if !query.isEmpty {
                    Section("Resultados") {
                        ForEach(results) { row($0, isSelected: selectedIDs.contains($0.id)) }
                    }
                }
            }
            .task {
                songKeys = Dictionary(
                    allTracks.map { ($0.id, SongVersions.key($0.displayTitle)) },
                    uniquingKeysWith: { a, _ in a }
                )
            }
            .navigationTitle(addingTo == nil ? "Juntar versões" : "Adicionar versão")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Buscar músicas")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(addingTo == nil ? "Juntar" : "Adicionar") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
        }
    }

    private func row(_ track: DriveItem, isSelected: Bool) -> some View {
        Button {
            withAnimation(.snappy) {
                if isSelected {
                    selected.removeAll { $0.id == track.id }
                } else if !selectedIDs.contains(track.id) {
                    selected.append(track)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                LibraryTrackRow(track: track, subtitle: rowDetail(track), badge: SongVersions.badge(for: track))
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Artista e álbum (sem álbum, o arquivo) e, se ela já tem versões, quantas vêm junto.
    private func rowDetail(_ track: DriveItem) -> String {
        let place = track.displayAlbum == DriveItem.noAlbumTitle ? track.name : track.displayAlbum
        let base = "\(track.displayArtist) · \(place)"
        if let other = offline.versionGroup(containing: track), other.id != addingTo?.id {
            return "Traz as \(other.count) versões · \(base)"
        }
        return base
    }

    private func save() {
        let tracks = tracksToSave
        if let addingTo {
            offline.moveVersions(tracks, toGroup: addingTo.id)
        } else {
            offline.createVersionGroup(named: name, tracks: tracks)
        }
        dismiss()
        onDone()
    }
}
