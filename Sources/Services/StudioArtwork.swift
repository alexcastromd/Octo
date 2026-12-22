import Observation
import UIKit

/// Capa da faixa aberta num player do Estúdio (Stems ou 7.1.4), lida fora da thread da tela.
///
/// Os players e as telas liam a capa grande na hora de abrir a música: numa capa de 3000 px isso
/// parava a tela por dezenas de ms, justamente durante a animação de abertura.
@MainActor
@Observable
final class StudioArtwork {
    private(set) var image: UIImage?
    @ObservationIgnored private var filename: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Mostra na hora a melhor versão já em memória e troca pela grande quando ela chegar.
    /// - Parameter onLoaded: a capa grande chegou depois (para atualizar a tela bloqueada).
    func load(_ filename: String?, from offline: OfflineManager?, onLoaded: @escaping @MainActor () -> Void) {
        task?.cancel()
        task = nil
        let isSameCover = filename != nil && filename == self.filename
        self.filename = filename

        if let ready = offline?.cachedArtworkImage(for: filename, size: .full) {
            image = ready
            return
        }
        // Mesma capa (outra faixa do álbum): a que já está na tela fica, em vez de piscar uma menor.
        if !isSameCover || image == nil {
            image = offline?.cachedArtworkPreview(for: filename)
        }
        guard let offline, let filename, !filename.isEmpty else { return }

        task = Task { [weak self] in
            guard let full = await offline.loadArtworkImage(for: filename, size: .full) else { return }
            // O fundo desfocado do player também fica pronto aqui, fora da thread da tela.
            await ArtworkBackdrop.prepare(full)
            guard let self, !Task.isCancelled else { return }
            self.image = full
            self.task = nil
            onLoaded()
        }
    }

    func clear() {
        task?.cancel()
        task = nil
        filename = nil
        image = nil
    }
}
