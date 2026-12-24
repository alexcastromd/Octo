import Foundation

/// Versão escrita no fim do nome da música ou no nome do arquivo: "Hold On (Live) [AoVivo3D]" →
/// "AoVivo3D"; "17 As I Am (7.1 v12 Rear).m4a" → "v12".
enum VersionTag {
    static func tag(for track: DriveItem) -> String? {
        var file = (track.name as NSString).deletingPathExtension
        if StemsLibrary.isStemsFile(track) { file = StemsLibrary.nameWithoutTag(track.name) }
        for text in [track.displayTitle, file] {
            guard let range = text.range(of: #"\[[^\[\]]+\]\s*$"#, options: .regularExpression) else { continue }
            let tag = text[range].trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
            if !tag.isEmpty, !isFormat(tag) { return tag }
        }
        guard let range = file.range(of: #"\bv\d{1,3}\b"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return file[range].lowercased()
    }

    /// "[7.1]", "[Atmos]", "[stems]": formato do arquivo, não versão da música.
    private static func isFormat(_ tag: String) -> Bool {
        ["7.1", "5.1", "atmos", "stems", "stereo", "estéreo"].contains { tag.lowercased().hasPrefix($0) }
    }

    struct Group: Identifiable {
        let name: String
        let trackIDs: Set<String>
        var id: String { name.lowercased() }
    }

    /// Versões misturadas na mesma lista. Vazio quando não há o que separar (nenhuma, ou todas iguais).
    static func groups(in tracks: [DriveItem]) -> [Group] {
        var names: [String: String] = [:]
        var ids: [String: Set<String>] = [:]
        for track in tracks {
            guard let tag = Self.tag(for: track) else { continue }
            let key = tag.lowercased()
            names[key] = names[key] ?? tag
            ids[key, default: []].insert(track.id)
        }
        return ids.map { Group(name: names[$0.key] ?? $0.key, trackIDs: $0.value) }
            .filter { $0.trackIDs.count < tracks.count }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Nome sugerido para o álbum extraído: "Justice World Tour [v12]".
    static func suggestedAlbumTitle(_ title: String, for tracks: [DriveItem]) -> String {
        let tags = tracks.map { Self.tag(for: $0) }
        if let first = tags.first, let tag = first,
           tags.allSatisfy({ $0?.lowercased() == tag.lowercased() }),
           !title.localizedCaseInsensitiveContains("[\(tag)]") {
            return "\(title) [\(tag)]"
        }
        return "\(title) (versão 2)"
    }
}
