import Foundation

/// "1 música", "18 músicas": no lugar de "música(s)", que parece texto inacabado.
enum Plural {
    static func count(_ n: Int, _ one: String, _ many: String) -> String {
        "\(n) \(n == 1 ? one : many)"
    }
}
