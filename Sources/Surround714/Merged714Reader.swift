import AVFoundation
import Foundation

/// Lê os FLACs de base (8 canais) e alturas (4 canais) e une quadro a quadro em UM
/// fluxo de 12 canais. Como há um único fluxo, as metades não dessincronizam; o seek move
/// os dois arquivos para o mesmo quadro. Verificado bit a bit contra o render 7.1.4 original.
final class Merged714Reader: @unchecked Sendable {
    let base: AVAudioFile
    let heights: AVAudioFile
    let sampleRate: Double
    let length: AVAudioFramePosition
    private let baseBuf: AVAudioPCMBuffer
    private let altBuf: AVAudioPCMBuffer

    init(base baseURL: URL, heights heightsURL: URL, chunk: AVAudioFrameCount) throws {
        base = try AVAudioFile(forReading: baseURL)
        heights = try AVAudioFile(forReading: heightsURL)
        let validated = try Self.validate(
            baseFormat: base.processingFormat,
            heightsFormat: heights.processingFormat,
            chunk: chunk
        )
        sampleRate = validated.sampleRate
        length = min(base.length, heights.length)
        baseBuf = validated.baseBuffer
        altBuf = validated.heightsBuffer
    }

    /// Valida contagem de canais, taxa de amostragem (> 0 e finita) e tamanho de bloco.
    static func validateFormats(
        baseChannelCount: AVAudioChannelCount,
        heightsChannelCount: AVAudioChannelCount,
        baseSampleRate: Double,
        heightsSampleRate: Double,
        chunk: AVAudioFrameCount
    ) throws -> Double {
        guard baseChannelCount == 8 else {
            throw Surround714Error.badFile("A base precisa ter 8 canais (tem \(baseChannelCount)).")
        }
        guard heightsChannelCount == 4 else {
            throw Surround714Error.badFile("O arquivo de alturas precisa ter 4 canais (tem \(heightsChannelCount)).")
        }
        guard baseSampleRate == heightsSampleRate else {
            throw Surround714Error.badFile("Base e alturas têm taxas de amostragem diferentes.")
        }
        guard baseSampleRate.isFinite, baseSampleRate > 0 else {
            throw Surround714Error.badFile("Taxa de amostragem inválida no arquivo.")
        }
        guard chunk > 0 else {
            throw Surround714Error.badFile("Tamanho de bloco inválido para leitura do áudio.")
        }
        return baseSampleRate
    }

    /// Valida os formatos dos dois arquivos e aloca os buffers de leitura sem force unwrap.
    static func validate(
        baseFormat: AVAudioFormat,
        heightsFormat: AVAudioFormat,
        chunk: AVAudioFrameCount
    ) throws -> (sampleRate: Double, baseBuffer: AVAudioPCMBuffer, heightsBuffer: AVAudioPCMBuffer) {
        let rate = try validateFormats(
            baseChannelCount: baseFormat.channelCount,
            heightsChannelCount: heightsFormat.channelCount,
            baseSampleRate: baseFormat.sampleRate,
            heightsSampleRate: heightsFormat.sampleRate,
            chunk: chunk
        )
        guard let bBuf = AVAudioPCMBuffer(pcmFormat: baseFormat, frameCapacity: chunk),
              let aBuf = AVAudioPCMBuffer(pcmFormat: heightsFormat, frameCapacity: chunk) else {
            throw Surround714Error.badFile("Não foi possível alocar os buffers de áudio.")
        }
        return (rate, bBuf, aBuf)
    }

    var position: AVAudioFramePosition { base.framePosition }

    func seek(to frame: AVAudioFramePosition) {
        let f = max(0, min(frame, length))
        base.framePosition = f
        heights.framePosition = f
    }

    /// Lê o próximo bloco em `channels` (12 arrays na ordem do arquivo). Retorna a quantidade de quadros, 0 no fim.
    func read(into channels: inout [[Float]]) throws -> Int {
        let remaining = length - base.framePosition
        guard remaining > 0 else { return 0 }
        let n = AVAudioFrameCount(min(Int64(baseBuf.frameCapacity), remaining))
        try base.read(into: baseBuf, frameCount: n)
        try heights.read(into: altBuf, frameCount: n)
        let frames = Int(min(baseBuf.frameLength, altBuf.frameLength))
        guard frames > 0, let b = baseBuf.floatChannelData, let a = altBuf.floatChannelData else { return 0 }
        for c in 0..<8 {
            channels[c].withUnsafeMutableBufferPointer { dst in
                guard let baseAddress = dst.baseAddress, dst.count >= frames else { return }
                baseAddress.update(from: b[c], count: frames)
            }
        }
        for c in 0..<4 {
            channels[8 + c].withUnsafeMutableBufferPointer { dst in
                guard let baseAddress = dst.baseAddress, dst.count >= frames else { return }
                baseAddress.update(from: a[c], count: frames)
            }
        }
        return frames
    }

    /// Lê o próximo bloco sem copiar para arrays intermediários, entregando os ponteiros
    /// internos dos buffers (válidos apenas durante `body`). Retorna a quantidade de quadros, 0 no fim.
    func readDirect(
        _ body: (
            _ base: UnsafePointer<UnsafeMutablePointer<Float>>,
            _ heights: UnsafePointer<UnsafeMutablePointer<Float>>,
            _ frames: Int
        ) -> Void
    ) throws -> Int {
        let remaining = length - base.framePosition
        guard remaining > 0 else { return 0 }
        let n = AVAudioFrameCount(min(Int64(baseBuf.frameCapacity), remaining))
        try base.read(into: baseBuf, frameCount: n)
        try heights.read(into: altBuf, frameCount: n)
        let frames = Int(min(baseBuf.frameLength, altBuf.frameLength))
        guard frames > 0, let b = baseBuf.floatChannelData, let a = altBuf.floatChannelData else { return 0 }
        body(b, a, frames)
        return frames
    }
}

enum Surround714Error: LocalizedError {
    case badFile(String)
    case missingFile(String)
    var errorDescription: String? {
        switch self {
        case .badFile(let message): return message
        case .missingFile(let name): return "Arquivo não encontrado no iPhone: \(name)"
        }
    }
}

