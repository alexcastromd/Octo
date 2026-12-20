import Foundation

/// Junta as faixas sem álbum (mixagens, testes, exportações) pelo nome da música.
///
/// "02 Acidente 7.1 v11 voz como…", "Acidente 7.1 (v2 Rear)" e "02. Acidente 7.1" viram
/// "Acidente · 3 versões". O nome da música é o que vem antes do formato de canais
/// (7.1, 5.1…) ou de um marcador de versão (v2, "(… Rear)"); o resto vira o rótulo da versão.
/// O que a detecção não acerta, a pessoa junta ou separa à mão (`overrides`), e a escolha
/// manual vale por cima da automática.
struct SongVersionGroup: Identifiable {
    let id: String
    let title: String
    /// Versões sem álbum, na ordem do nome do arquivo.
    let loose: [DriveItem]
    /// A mesma música em álbuns de verdade (ex.: a oficial no SUPERNOVA).
    let official: [DriveItem]

    var all: [DriveItem] { loose + official }
    var count: Int { all.count }
}

enum SongVersions {
    /// Faixa "solta": sem álbum na biblioteca. Usa o álbum EXIBIDO (tag ou nome da pasta):
    /// antes valia só a tag, e uma faixa numa pasta aparecia ao mesmo tempo no álbum com o
    /// nome da pasta e em Minhas versões.
    static func isLoose(_ t: DriveItem) -> Bool {
        t.displayAlbum == DriveItem.noAlbumTitle
    }

    private static let channelToken = #"^\d{1,2}\.\d(\.\d{1,2})?(ch)?$"#
    private static let versionToken = #"^v\d+[a-z]?$"#
    /// Palavras de mixagem: "Música Binaural" e "Música Dolby" são versões de "Música".
    private static let mixWords: Set<String> = [
        "atmos", "dolby", "binaural", "stereo", "estéreo", "estereo", "spatial", "espacial",
        "surround", "upmix", "mono", "quad"
    ]

    private static func isMarker(_ word: String) -> Bool {
        let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: "()[],")).lowercased()
        return bare.range(of: channelToken, options: .regularExpression) != nil
            || bare.range(of: versionToken, options: .regularExpression) != nil
            || mixWords.contains(bare)
    }

    /// (nome da música, rótulo da versão) a partir do título exibido.
    static func split(_ raw: String) -> (song: String, label: String) {
        // "Scars_7.1_v12_Rear" se lê como "Scars 7.1 v12 Rear".
        var s = raw.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        // Número da faixa no começo: "02 ", "02. ", "1-02 ", "02 - ".
        if let r = s.range(of: #"^\d{1,3}([-.]\d{1,3})?\s*[-.)]?\s+"#, options: .regularExpression) {
            s.removeSubrange(r)
        }
        let words = s.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var cut = words.count
        for (i, w) in words.enumerated() where i > 0 {
            if isMarker(w) {
                cut = i
                break
            }
            // Parênteses com um marcador dentro: "(Instrumental 7.1)", "[Dolby Mix]".
            if w.hasPrefix("(") || w.hasPrefix("[") {
                var j = i
                var inside: [String] = []
                while j < words.count {
                    inside.append(words[j])
                    if words[j].hasSuffix(")") || words[j].hasSuffix("]") { break }
                    j += 1
                }
                if inside.contains(where: isMarker) {
                    cut = i
                    break
                }
            }
        }
        let song = words.prefix(cut).joined(separator: " ")
        var label = words.dropFirst(cut)
            .filter { $0.lowercased().range(of: channelToken, options: .regularExpression) == nil }
            .joined(separator: " ")
        label = label.trimmingCharacters(in: CharacterSet(charactersIn: "()[] -").union(.whitespaces))
        // Parênteses do fim: "(v2 Rear)" → "v2 Rear".
        label = label.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
        return (song.isEmpty ? raw : song, label)
    }

    static func key(_ title: String) -> String {
        LibraryGrouping.normalize(split(title).song)
    }

    /// Rótulo curto de uma versão (para listas); sem rótulo, o nome do arquivo.
    static func label(for t: DriveItem) -> String {
        if !isLoose(t) { return "\(t.displayAlbum) (álbum)" }
        let l = split(t.displayTitle).label
        return l.isEmpty ? t.name : l
    }

    /// Grupo de uma faixa tirada à mão do grupo em que caiu: ela fica sozinha.
    static func soloKey(for trackID: String) -> String { "solo:\(trackID)" }

    /// Grupo criado à mão ("Nova música" em Minhas versões).
    static func newManualKey() -> String { "manual:\(UUID().uuidString)" }

    /// - Parameters:
    ///   - overrides: id da faixa → id do grupo escolhido à mão (vale por cima do nome).
    ///     Uma faixa de álbum posta à mão num grupo também entra nele (na parte "Em álbum").
    ///   - names: nome dado à mão a um grupo (grupos criados pela pessoa ou renomeados).
    static func build(
        from tracks: [DriveItem],
        overrides: [String: String] = [:],
        names: [String: String] = [:]
    ) -> [SongVersionGroup] {
        let groupKey = { (t: DriveItem) in overrides[t.id] ?? key(t.displayTitle) }
        let placedByHand = { (t: DriveItem) in overrides[t.id].map { !$0.hasPrefix("solo:") } ?? false }
        // Quem forma grupo: faixas soltas e faixas de álbum que a pessoa pôs num grupo.
        let members = tracks.filter { isLoose($0) || placedByHand($0) }
        guard !members.isEmpty else { return [] }
        let groups = Dictionary(grouping: members, by: groupKey)
        let officialByKey = Dictionary(grouping: tracks.filter { !isLoose($0) }, by: groupKey)
        return groups.map { k, items in
            let byName = { (a: DriveItem, b: DriveItem) in a.name.localizedStandardCompare(b.name) == .orderedAscending }
            let loose = items.filter(isLoose).sorted(by: byName)
            let official = (officialByKey[k] ?? []).sorted(by: byName)
            // O nome do grupo: o dado à mão; senão o de uma faixa que caiu nele pelo nome.
            let all = loose + official
            let titleSource = all.first { overrides[$0.id] == nil } ?? all[0]
            return SongVersionGroup(
                id: k,
                title: names[k] ?? split(titleSource.displayTitle).song,
                loose: loose,
                official: official
            )
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}
