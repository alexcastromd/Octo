import Foundation

/// Formata durações em `m:ss` para relógios ao vivo (truncando) e metadados (arredondando).
enum DurationFormatter {
    /// Trunca a parte fracionária (`Int(seconds)`), usado nos relógios de reprodução e acessibilidade.
    nonisolated static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// Arredonda para o segundo mais próximo (`Int(seconds.rounded())`), usado na exibição de metadados.
    nonisolated static func rounded(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let roundedSeconds = seconds.rounded()
        guard roundedSeconds.isFinite, roundedSeconds < Double(Int.max) else { return "0:00" }
        let total = Int(roundedSeconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
