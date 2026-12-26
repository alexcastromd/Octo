import Foundation
import SwiftUI
import UIKit

/// Botões do cabeçalho do álbum (Biblioteca e Estúdio): voltar, tocar, aleatório e, se houver, "Mais".
/// Voltar e editar ficam aqui, e não no alto da tela, para a capa poder ser maior.
struct AlbumHeaderActions<MenuItems: View>: View {
    @Environment(\.dismiss) private var dismiss
    let isEmpty: Bool
    let onPlay: () -> Void
    let onShuffle: () -> Void
    @ViewBuilder let menuItems: () -> MenuItems

    var body: some View {
        OctoGlassContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button { dismiss() } label: { icon("chevron.left", label: "Voltar") }
                    .buttonBorderShape(.circle)

                Button(action: onPlay) {
                    Label("Reproduzir", systemImage: "play.fill")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                }
                .buttonBorderShape(.capsule)
                .disabled(isEmpty)

                Button(action: onShuffle) { icon("shuffle", label: "Aleatório") }
                    .buttonBorderShape(.circle)
                    .disabled(isEmpty)

                if MenuItems.self != EmptyView.self {
                    Menu { menuItems() } label: { icon("ellipsis", label: "Mais") }
                        .menuStyle(.button)
                        .buttonBorderShape(.circle)
                        .disabled(isEmpty)
                }
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(.primary)
            .buttonStyle(.glass)
        }
    }

    private func icon(_ name: String, label: String) -> some View {
        Image(systemName: name)
            .frame(width: 30, height: 36)
            .accessibilityLabel(label)
    }
}

/// Conteúdo dos botões da barra de seleção (ícone e nome embaixo), na Biblioteca e no Estúdio.
struct BatchBarLabel: View {
    let title: String
    let icon: String
    var isDestructive = false

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .frame(height: 22)
            Text(title)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(isDestructive ? Color.red : Color.primary)
        .frame(maxWidth: .infinity)
        .frame(height: 50)
        .contentShape(Rectangle())
    }
}

extension AlbumHeaderActions where MenuItems == EmptyView {
    init(isEmpty: Bool, onPlay: @escaping () -> Void, onShuffle: @escaping () -> Void) {
        self.init(isEmpty: isEmpty, onPlay: onPlay, onShuffle: onShuffle) { EmptyView() }
    }
}

extension View {
    /// Esconde o voltar da barra (há outro no cabeçalho) sem perder o gesto de voltar pela borda, que o
    /// iOS desliga junto com o botão.
    func albumBackButton(isHidden: Bool, allowsSwipe: Bool) -> some View {
        navigationBarBackButtonHidden(isHidden)
            .background { SwipeBackKeeper(isEnabled: allowsSwipe).accessibilityHidden(true) }
    }
}

private struct SwipeBackKeeper: UIViewControllerRepresentable {
    let isEnabled: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.allowsSwipe = isEnabled
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var allowsSwipe = true
        private weak var navigation: UINavigationController?
        private weak var original: UIGestureRecognizerDelegate?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let gesture = navigationController?.interactivePopGestureRecognizer,
                  gesture.delegate !== self else { return }
            navigation = navigationController
            original = gesture.delegate
            gesture.delegate = self
        }

        /// As outras telas voltam a usar a regra do sistema.
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let gesture = navigation?.interactivePopGestureRecognizer, gesture.delegate === self else { return }
            gesture.delegate = original
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            allowsSwipe && (navigation?.viewControllers.count ?? 0) > 1
        }
    }
}

/// Selo de formato sobre a capa nas grades da Biblioteca e do Estúdio.
struct ArtworkFormatBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .padding(8)
    }
}

/// Formata o rodapé de contagem e duração total dos álbuns (ex.: "16 músicas, 47 minutos").
/// Álbuns curtos com duração positiva abaixo de 30s exibem "1 minuto" em vez de "0 minutos".
enum AlbumFooterFormatter {
    static func format(trackCount: Int, totalDurationSeconds: Double) -> String {
        let songs = trackCount == 1 ? "1 música" : "\(trackCount) músicas"
        guard totalDurationSeconds.isFinite, totalDurationSeconds > 0 else { return songs }
        let minutes = Int((totalDurationSeconds / 60).rounded())
        if minutes >= 60 {
            return "\(songs), \(minutes / 60) h \(minutes % 60) min"
        }
        let clamped = max(minutes, 1)
        return "\(songs), \(clamped) \(clamped == 1 ? "minuto" : "minutos")"
    }

    static func format(trackCount: Int, durations: [Double?]) -> String {
        let total = durations.compactMap { $0 }.filter { $0.isFinite && $0 > 0 }.reduce(0, +)
        return format(trackCount: trackCount, totalDurationSeconds: total)
    }
}
