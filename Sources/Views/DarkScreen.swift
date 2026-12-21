import SwiftUI
import UIKit

/// Telas com fundo escuro próprio que estão visíveis agora. Um conjunto (e não um Bool) porque, ao ir
/// de um álbum para outro, o novo aparece antes de o antigo sair.
@MainActor
@Observable
final class ScreenBackdrop {
    private var darkScreens: Set<UUID> = []
    var isDark: Bool { !darkScreens.isEmpty }

    func set(_ id: UUID, isDark: Bool) {
        if isDark { darkScreens.insert(id) } else { darkScreens.remove(id) }
    }
}

extension View {
    /// Tela com fundo escuro (álbum pintado com a cor da capa) mesmo com o app no modo claro:
    /// escurece as barras e avisa a transição do player para combinar com ela.
    func darkScreen(_ isDark: Bool) -> some View {
        modifier(DarkScreenModifier(isDark: isDark))
    }
}

private struct DarkScreenModifier: ViewModifier {
    @Environment(ScreenBackdrop.self) private var backdrop: ScreenBackdrop?
    @State private var id = UUID()
    /// Começou a sair (voltar, mesmo ainda com o dedo na tela).
    @State private var isLeaving = false
    let isDark: Bool

    private var isActive: Bool { isDark && !isLeaving }

    func body(content: Content) -> some View {
        content
            .toolbarColorScheme(isDark ? .dark : nil, for: .navigationBar)
            // A barra de baixo é da tela que vai aparecer: solta o escuro já no começo da volta.
            // Esperando a tela sair de vez, ela ficava cinza quase 1 s sobre a biblioteca clara.
            .toolbarColorScheme(isActive ? .dark : nil, for: .tabBar)
            .background {
                ScreenTransitionReader { isLeaving = $0 }
                    .accessibilityHidden(true)
            }
            .onAppear { backdrop?.set(id, isDark: isActive) }
            .onDisappear { backdrop?.set(id, isDark: false) }
            // A cor da capa pode chegar depois de a tela abrir.
            .onChange(of: isActive) { _, isActive in backdrop?.set(id, isDark: isActive) }
    }
}

/// Avisa quando a tela começa a sair ou a voltar. O SwiftUI só tem `onDisappear`, que chega no fim.
private struct ScreenTransitionReader: UIViewControllerRepresentable {
    let onChange: (_ isLeaving: Bool) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.onChange = onChange
        controller.view.isUserInteractionEnabled = false
        controller.view.backgroundColor = .clear
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onChange = onChange
    }

    final class Controller: UIViewController {
        var onChange: ((Bool) -> Void)?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            report(false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            report(true)
        }

        /// No próximo ciclo: estes avisos podem chegar no meio de uma atualização do SwiftUI.
        private func report(_ isLeaving: Bool) {
            DispatchQueue.main.async { [weak self] in self?.onChange?(isLeaving) }
        }
    }
}
