import Foundation

/// Escala dos controles do Mixer, em dB, como nas mesas de som (curva da norma IEC 60268-18).
/// O volume aplicado ao áudio continua linear (0...1); aqui só se decide em que altura ele aparece.
/// Com a altura igual ao volume linear, a metade do curso tirava só 6 dB: quase nada mudava em
/// cima e tudo mudava no fim. O medidor usa a mesma escala, então os canais se comparam entre si.
enum ChannelFaderScale {
    /// (dB, altura de 0 a 1), de baixo para cima. A parte de cima, onde se ajusta mais, é a mais larga.
    private static let points: [(db: Double, position: Double)] = [
        (-70, 0), (-60, 0.025), (-50, 0.075), (-40, 0.15), (-30, 0.30), (-20, 0.50), (0, 1)
    ]
    /// Marcas desenhadas no controle.
    static let marks: [Double] = [-10, -20, -30, -40]

    static func position(db: Double) -> Double {
        guard db > points[0].db else { return 0 }
        for (low, high) in zip(points, points.dropFirst()) where db <= high.db {
            return low.position + (db - low.db) / (high.db - low.db) * (high.position - low.position)
        }
        return 1
    }

    static func position(gain: Double) -> Double {
        gain > 0 ? position(db: 20 * log10(gain)) : 0
    }

    /// Volume para a altura do botão. As pontas grudam: em cima é o original, embaixo é silêncio.
    static func gain(position: Double) -> Double {
        guard position > 0.01 else { return 0 }
        guard position < 0.985 else { return 1 }
        for (low, high) in zip(points, points.dropFirst()) where position <= high.position {
            let db = low.db + (position - low.position) / (high.position - low.position) * (high.db - low.db)
            return pow(10, db / 20)
        }
        return 1
    }

    /// Altura do nível lido pelo `ChannelMeter` (0...1 numa faixa de 60 dB, já com o volume aplicado).
    static func position(meterLevel: Double) -> Double {
        meterLevel > 0 ? position(db: meterLevel * 60 - 60) : 0
    }

    /// "0 dB", "−12 dB" ou "−∞" (sem som).
    static func text(gain: Double) -> String {
        guard gain > 0 else { return "−∞" }
        let db = Int((20 * log10(gain)).rounded())
        return db >= 0 ? "0 dB" : "−\(-db) dB"
    }

    /// O mesmo, para o VoiceOver.
    static func spokenText(gain: Double) -> String {
        guard gain > 0 else { return "sem som" }
        let db = Int((20 * log10(gain)).rounded())
        return db >= 0 ? "volume original" : "menos \(-db) decibéis"
    }
}
