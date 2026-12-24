import SwiftUI
import TipKit

/// Dica do Palco (TipKit, o sistema de dicas da Apple): aparece até a pessoa fechar ou usar
/// o gesto pela primeira vez, no lugar de uma instrução fixa na tela.
struct StageTip: Tip {
    var title: Text { Text("Mude cada canal") }
    var message: Text? { Text("Toque num canal para mutar. Segure para ouvir só ele (solo).") }
    var image: Image? { Image(systemName: "hand.tap") }

    /// Usou o gesto: a dica não precisa mais aparecer.
    static func done() {
        StageTip().invalidate(reason: .actionPerformed)
    }
}

/// A mesma dica na lista de stems, que tem os mesmos gestos.
struct StemsTip: Tip {
    var title: Text { Text("Tire e coloque instrumentos") }
    var message: Text? { Text("Toque num grupo para tirar ou colocar. Segure para ouvir só ele.") }
    var image: Image? { Image(systemName: "hand.tap") }

    static func done() {
        StemsTip().invalidate(reason: .actionPerformed)
    }
}
