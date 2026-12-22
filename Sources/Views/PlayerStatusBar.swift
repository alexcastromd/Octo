import UIKit

/// Deixa a hora e a bateria brancas enquanto o player de tela cheia (sempre escuro) está aberto.
///
/// O SwiftUI só muda a barra de status trocando a aparência da janela inteira
/// (`preferredColorScheme`): todas as abas eram refeitas ao abrir e ao puxar o player, e a animação
/// engasgava. Uma janela transparente por cima, que não recebe toques, muda só a barra.
@MainActor
final class PlayerStatusBar {
    private var window: UIWindow?

    func setLight(_ isLight: Bool) {
        guard isLight else {
            window?.isHidden = true
            window = nil
            return
        }
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = false
        window.accessibilityElementsHidden = true
        window.rootViewController = LightStatusBarController()
        // Sem `makeKey`: a janela do app continua recebendo teclado e apresentações.
        window.isHidden = false
        self.window = window
    }
}

private final class LightStatusBarController: UIViewController {
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }
}
