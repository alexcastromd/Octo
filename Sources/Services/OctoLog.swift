import Foundation
import os

/// Logs do app por área. O Octo é instalado por sideload, sem Xcode por perto: uma falha
/// gravada aqui aparece no app Console do Mac (filtrando pelo subsistema), em vez de sumir
/// num `try?` silencioso.
extension Logger {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "Octo"

    /// Gravação de dados do app em disco (índice da biblioteca, pastas vinculadas…).
    static let storage = Logger(subsystem: subsystem, category: "storage")
}
