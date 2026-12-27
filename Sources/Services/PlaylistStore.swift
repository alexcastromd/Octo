import Foundation
import Observation
import os

/// As playlists do app. Cada mudança é gravada na hora: o arquivo é pequeno (só ids e ordem).
@MainActor
@Observable
final class PlaylistStore {
    private(set) var playlists: [Playlist] = []
    /// Falha ao gravar (ex.: iPhone sem espaço), mostrada na tela das playlists.
    private(set) var errorMessage: String?

    /// nil = só na memória (biblioteca de demonstração das capturas de tela).
    @ObservationIgnored private let url: URL?
    @ObservationIgnored private var resolverCache: (revision: Int, resolver: PlaylistResolver)?

    init(url: URL?) {
        self.url = url
        if let url {
            playlists = PlaylistFile.load(from: url)
            updateWidget()
        }
    }

    var byName: [Playlist] {
        playlists.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var byRecentUse: [Playlist] {
        playlists.sorted { $0.updatedAt > $1.updatedAt }
    }

    func playlist(_ id: String) -> Playlist? {
        playlists.first { $0.id == id }
    }

    /// Músicas da playlist que estão na Biblioteca agora, na ordem dela.
    func rows(of playlist: Playlist, in offline: OfflineManager) -> [PlaylistResolver.Row] {
        // Ler a revisão também faz a tela acompanhar as mudanças da biblioteca.
        let revision = offline.libraryRevision
        if let cache = resolverCache, cache.revision == revision {
            return cache.resolver.rows(of: playlist)
        }
        let resolver = PlaylistResolver(tracks: offline.libraryTracks)
        resolverCache = (revision, resolver)
        return resolver.rows(of: playlist)
    }

    @discardableResult
    func create(named name: String, with tracks: [DriveItem] = []) -> Playlist {
        var playlist = Playlist(name: Playlist.uniqueName(name, among: playlists.map(\.name)))
        playlist.add(tracks)
        playlists.append(playlist)
        save()
        return playlist
    }

    func rename(_ id: String, to name: String) {
        // Campo apagado = mantém o nome.
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let unique = Playlist.uniqueName(name, among: playlists.filter { $0.id != id }.map(\.name))
        update(id) {
            $0.name = unique
            $0.updatedAt = Date()
        }
    }

    /// Escolher uma terceira tira a escolhida há mais tempo: o widget só tem dois botões.
    func setInWidget(_ shows: Bool, _ id: String) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].widgetPinnedAt = shows ? Date() : nil
        let pinned = playlists.filter { $0.widgetPinnedAt != nil }
            .sorted { ($0.widgetPinnedAt ?? .distantPast) > ($1.widgetPinnedAt ?? .distantPast) }
        for extra in pinned.dropFirst(WidgetSnapshot.buttonLimit) {
            if let index = playlists.firstIndex(where: { $0.id == extra.id }) { playlists[index].widgetPinnedAt = nil }
        }
        save()
    }

    private func updateWidget() {
        WidgetBridge.shared.update(playlists: Playlist.forWidget(playlists, limit: WidgetSnapshot.buttonLimit))
    }

    func delete(_ id: String) {
        playlists.removeAll { $0.id == id }
        save()
    }

    func add(_ tracks: [DriveItem], to id: String) {
        update(id) { $0.add(tracks) }
    }

    func remove(_ entryIDs: Set<String>, from id: String) {
        update(id) { $0.remove(entryIDs) }
    }

    func move(in id: String, visible: [String], fromOffsets source: IndexSet, toOffset destination: Int) {
        update(id) { $0.move(visible: visible, fromOffsets: source, toOffset: destination) }
    }

    /// `visible` = ids das linhas da tela, na ordem nova.
    func reorder(_ id: String, visible: [String]) {
        update(id) { $0.reorder(visible: visible) }
    }

    /// Playlist que a planilha vai atualizar, se já existir uma com esse nome.
    func existing(named name: String) -> Playlist? {
        playlists.first { Playlist.isSameName($0.name, name) }
    }

    /// Aplica a planilha já conferida na tela. `updatesExisting` = troca o conteúdo das que têm o
    /// mesmo nome; senão, cria outras ao lado.
    func apply(_ imported: [PlaylistCSV.Imported], updatesExisting: Bool, in offline: OfflineManager) {
        // Nada foi encontrado: atualizar deixaria a playlist vazia por engano.
        for item in imported where item.canImport {
            if updatesExisting, let index = playlists.firstIndex(where: { Playlist.isSameName($0.name, item.name) }) {
                let shown = Set(rows(of: playlists[index], in: offline).map(\.id))
                let hidden = playlists[index].entries.filter { !shown.contains($0.id) }
                playlists[index].replace(with: item.tracks, keeping: hidden)
            } else {
                var playlist = Playlist(name: Playlist.uniqueName(item.name, among: playlists.map(\.name)))
                playlist.add(item.tracks)
                playlists.append(playlist)
            }
        }
        save()
    }

    func clearError() { errorMessage = nil }

    private func update(_ id: String, _ change: (inout Playlist) -> Void) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        var playlist = playlists[index]
        change(&playlist)
        guard playlist != playlists[index] else { return }
        playlists[index] = playlist
        save()
    }

    private func save() {
        guard let url else { return }
        updateWidget()
        do {
            try PlaylistFile.save(playlists, to: url)
            errorMessage = nil
        } catch {
            Logger.storage.error("Falha ao gravar as playlists: \(error.localizedDescription, privacy: .public)")
            errorMessage = "Não foi possível salvar as playlists: \(error.localizedDescription)"
        }
    }
}
