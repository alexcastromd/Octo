import Foundation

/// O que o Google Drive sabe de um arquivo ou pasta, pedido só ao abrir "Informações".
struct DriveFileDetails: Decodable, Equatable {
    struct Person: Decodable, Equatable {
        let displayName: String?
        let me: Bool?

        var label: String? { me == true ? "Você" : displayName }
    }

    let id: String
    let name: String
    let mimeType: String
    let size: String?
    let md5Checksum: String?
    let description: String?
    let createdTime: String?
    let modifiedTime: String?
    let sharedWithMeTime: String?
    let owners: [Person]?
    let lastModifyingUser: Person?
    let shared: Bool?
    let parents: [String]?
    let webViewLink: String?

    static let fields = "id,name,mimeType,size,md5Checksum,description,createdTime,modifiedTime,sharedWithMeTime,"
        + "owners(displayName,me),lastModifyingUser(displayName,me),shared,parents,webViewLink"

    var created: Date? { Self.date(createdTime) }
    var modified: Date? { Self.date(modifiedTime) }
    var sharedWithMe: Date? { Self.date(sharedWithMeTime) }
    var bytes: Int64? { size.flatMap { Int64($0) } }

    /// O Google manda "2026-12-22T20:15:30.123Z".
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}
