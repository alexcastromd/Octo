import Foundation

/// Faixas "gêmeas": mesmo título, artista e álbum (ex.: duas versões do mesmo upmix).
/// Para cada uma, descreve só o que as diferencia, na ordem: formato/canais, pasta,
/// nome do arquivo e data em que entrou. Faixas sem gêmea não ganham rótulo.
enum TwinLabels {
    static func build(for tracks: [DriveItem]) -> [String: String] {
        let groups = Dictionary(grouping: tracks, by: key)
        var result: [String: String] = [:]
        let describers: [(DriveItem) -> String] = [format, folder, fileName, added]

        for (_, group) in groups where group.count > 1 {
            var parts: [String: [String]] = [:]
            for describe in describers {
                let values = group.map(describe)
                guard Set(values).count > 1 else { continue }
                for track in group {
                    parts[track.id, default: []].append(describe(track))
                }
                // Já dá para distinguir todas? Para por aqui (rótulo curto).
                let combined = group.map { (parts[$0.id] ?? []).joined(separator: " · ") }
                if Set(combined).count == group.count { break }
            }
            for track in group {
                let label = (parts[track.id] ?? []).joined(separator: " · ")
                result[track.id] = label.isEmpty ? track.name : label
            }
        }
        return result
    }

    private static func key(_ t: DriveItem) -> String {
        [t.displayTitle, t.displayArtist, t.displayAlbum]
            .map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "\u{1F}")
    }

    private static func format(_ t: DriveItem) -> String {
        let channels: String
        if let badge = t.channelBadge {
            channels = badge
        } else if let n = t.channelCount {
            channels = n == 1 ? "1.0" : "2.0"
        } else {
            channels = ""
        }
        return channels.isEmpty ? t.formatBadge : "\(t.formatBadge) · \(channels)"
    }

    private static func folder(_ t: DriveItem) -> String {
        if let path = t.localRelativePath {
            let dir = (path as NSString).deletingLastPathComponent
            return dir.isEmpty ? "Pasta principal" : dir
        }
        return t.folderName ?? "Drive"
    }

    private static func fileName(_ t: DriveItem) -> String {
        t.name
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "pt_BR")
        f.dateFormat = "dd/MM HH:mm"
        return f
    }()

    private static func added(_ t: DriveItem) -> String {
        guard let date = t.addedAt, date != .distantPast else { return "data desconhecida" }
        return "adicionada \(dateFormatter.string(from: date))"
    }
}
