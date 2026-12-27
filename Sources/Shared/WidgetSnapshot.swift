import Foundation

/// O que o app deixa pronto para o widget (tela de início e CarPlay): a última música e os botões das
/// playlists. O widget é outro processo e só enxerga a pasta do App Group.
struct WidgetSnapshot: Codable, Equatable {
    struct Button: Codable, Equatable, Identifiable {
        let id: String
        let name: String
    }

    /// Cabem dois botões grandes o bastante para tocar dirigindo.
    static let buttonLimit = 2
    static let widgetKind = "OctoPlaylists"

    var title = ""
    var artist = ""
    /// Capa reduzida (JPEG), dentro do próprio arquivo para nunca ficar trocada com o título.
    var cover: Data?
    var playlists: [Button] = []

    private static let filename = "widget.json"

    /// nil = a instalação não liberou a pasta compartilhada.
    static func load() -> WidgetSnapshot? {
        guard let folder = SharedFolder.url else { return nil }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(filename)) else { return WidgetSnapshot() }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    func save() throws {
        guard let folder = SharedFolder.url else { return }
        // Legível com o iPhone bloqueado: é como ele costuma estar no carro.
        try JSONEncoder().encode(self).write(
            to: folder.appendingPathComponent(Self.filename),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }
}

/// Pasta comum ao app e ao widget.
enum SharedFolder {
    static let group = "group.com.mixandmaster.drive71player"

    static let url: URL? = candidates(
        profile: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) },
        altGroups: Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
    )
    .lazy
    .compactMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    .first

    /// SideStore e AltStore assinam com outro nome de grupo ("group.….TIME"). O nome que vale está no
    /// perfil de instalação, e o app e o widget têm cada um a sua cópia dele.
    static func candidates(profile: Data?, altGroups: [String]) -> [String] {
        let granted = (profile.map(groups(inProfile:)) ?? []) + altGroups
        // Os do Octo antes e em ordem fixa: os dois processos precisam escolher o mesmo.
        let own = granted.filter { $0.hasPrefix(group) }.sorted()
        let others = granted.filter { !$0.hasPrefix(group) }.sorted()
        return own + [group] + others
    }

    /// O perfil é um arquivo assinado com um plist de texto no meio.
    static func groups(inProfile data: Data) -> [String] {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: Data(data[start.lowerBound..<end.upperBound]), format: nil
              ) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }
}
