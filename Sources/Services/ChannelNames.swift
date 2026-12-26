import Foundation

/// Nome por extenso das siglas dos canais ("Rls" não diz nada para quem não é da área).
enum ChannelNames {
    private static let names: [String: String] = [
        "L": "Frente esquerda", "R": "Frente direita", "C": "Centro", "LFE": "Graves",
        "Ls": "Lateral esquerda", "Rs": "Lateral direita",
        "Rls": "Traseira esquerda", "Rrs": "Traseira direita", "Cs": "Traseira central",
        "Lc": "Frente, centro-esquerda", "Rc": "Frente, centro-direita",
        "Ltf": "Alto, frente esquerda", "Rtf": "Alto, frente direita",
        "Ltm": "Alto, meio esquerda", "Rtm": "Alto, meio direita",
        "Ltb": "Alto, trás esquerda", "Rtb": "Alto, trás direita"
    ]

    static func name(for label: String) -> String? { names[label] }

    /// Uma palavra só, para as colunas estreitas do Mixer.
    static func shortName(for label: String) -> String? {
        switch label {
        case "L", "R", "Lc", "Rc": return "Frente"
        case "C": return "Centro"
        case "LFE", "LFE2": return "Graves"
        case "Ls", "Rs", "Lsd", "Rsd", "Lw", "Rw": return "Lado"
        case "Rls", "Rrs", "Cs": return "Trás"
        case "Ltf", "Rtf", "Ctf", "Ltm", "Rtm", "Ltb", "Rtb", "Ctb", "Ts": return "Teto"
        default: return nil
        }
    }
}
