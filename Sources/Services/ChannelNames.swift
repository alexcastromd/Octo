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
}
