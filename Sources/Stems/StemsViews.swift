import SwiftUI
import UIKit

// MARK: - Player

/// Player dos stems: o MESMO desenho e o mesmo comportamento do "Tocando agora" (grabber, quadrado
/// fixo no meio, fundo escolhido em Ajustes, cores do álbum, animação de abrir). A única diferença:
/// no lugar do Palco (o arquivo é estéreo: não há canais) o painel é "Stems", a lista dos grupos.
struct StemsPlayerView: View {
    @Environment(StemsPlayer.self) private var player
    @AppStorage("stems.panel") private var panelRaw = Panel.stems.rawValue

    enum Panel: String, CaseIterable, Identifiable {
        case capa, stems
        var id: String { rawValue }
        var title: String { self == .capa ? "Capa" : "Stems" }
    }

    private var panel: Panel { Panel(rawValue: panelRaw) ?? .stems }

    private var subtitle: String {
        guard let track = player.current else { return "" }
        if track.artist.isEmpty { return track.album }
        return track.album.isEmpty ? track.artist : "\(track.artist) — \(track.album)"
    }

    var body: some View {
        FullPlayerLayout(
            artwork: player.artwork,
            title: player.current?.title ?? "Nenhuma faixa",
            subtitle: subtitle,
            isPlaying: player.isPlaying,
            isLoading: player.isLoading,
            isPlayPauseDisabled: player.isLoading || !player.isReady,
            isProgressDisabled: !player.isReady,
            loadingAccessibilityLabel: "Carregando",
            showAlternatePanel: panel == .stems,
            clock: player.clock,
            duration: player.duration,
            onSeek: { player.seek(to: $0) },
            onPrevious: { player.previous() },
            onPlayPause: { player.togglePlayPause() },
            onNext: { player.next() },
            panelTitles: Panel.allCases.map(\.title),
            selectedPanelIndex: Panel.allCases.firstIndex(of: panel) ?? 1,
            onSelectPanel: { index in
                panelRaw = Panel.allCases[index].rawValue
            },
            alternatePanel: {
                StemsGroupList()
            },
            underStage: {
                EmptyView()
            },
            formatRow: {
                HStack(spacing: 10) {
                    PlayerFormatBadge(
                        icon: "square.stack.3d.up.fill",
                        title: "Stems",
                        detail: stemsDetail
                    )
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                }
            },
            notices: {
                if let error = player.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                } else if let warning = player.warningMessage {
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }
            },
            secondaryControls: {
                EmptyView()
            },
            barTrailing: {
                Button {
                    withAnimation(.snappy) { player.resetMix() }
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.body.weight(.medium))
                        .foregroundStyle(player.isReady && player.hasEdits ? Color.primary : Color.secondary.opacity(0.5))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!player.isReady || !player.hasEdits)
                .accessibilityLabel("Restaurar a mistura original")
            }
        )
    }

    private var stemsDetail: String {
        // Com algo desligado ou com volume alterado, avisa também com a Capa aberta.
        if player.isReady && player.hasEdits { return "Editada" }
        let count = player.manifest?.grupos.count ?? 0
        return count > 0 ? "\(count) grupos" : ""
    }
}

/// Lista dos grupos num cartão translúcido, que ocupa a altura toda do quadrado: com poucos grupos as
/// linhas crescem, em vez de sobrar espaço embaixo. Linha clara = ligada.
///
/// Tocar tira/coloca o grupo; segurar deixa só ele (os mesmos gestos das caixas do Palco). Grupo de um
/// instrumento só: deslizar na linha muda o volume. Com mais de um, o ícone abre a janela com eles.
private struct StemsGroupList: View {
    @Environment(StemsPlayer.self) private var player

    var body: some View {
        if player.isLoading {
            ProgressView()
        } else if let groups = player.manifest?.grupos, !groups.isEmpty {
            // Cabe na tela: sem rolagem. Muitos grupos (arquivo sem manifesto): rola.
            ViewThatFits(in: .vertical) {
                rows(groups)
                ScrollView { rows(groups) }
                    .scrollIndicators(.hidden)
            }
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .disabled(!player.isReady)
        } else {
            Text("Nenhum stem carregado")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func rows(_ groups: [StemsManifest.Group]) -> some View {
        VStack(spacing: 0) {
            ForEach(groups) { group in
                StemsGroupRow(group: group)
                    .frame(minHeight: 50, maxHeight: 80)
                    .overlay(alignment: .top) {
                        if group.id != groups.first?.id {
                            Divider().padding(.leading, 50) // alinhada ao nome, depois do ícone
                        }
                    }
            }
        }
    }
}

private struct StemsGroupRow: View {
    @Environment(StemsPlayer.self) private var player
    let group: StemsManifest.Group

    var body: some View {
        let isOn = player.isGroupOn(group)
        let fill = Color.white.opacity(player.mix.solo == group.nome ? 0.3 : 0.1)
        Group {
            if group.stems.count == 1, let stem = group.stems.first {
                StemVolumeSurface(stem: stem, group: group, isMuted: !isOn, fill: fill) { percent in
                    name(isOn: percent > 0, value: percent > 0 && percent < 100 ? "\(percent)%" : nil)
                }
            } else {
                HStack(spacing: 4) {
                    // Só quando algo dentro do grupo foi mexido.
                    name(isOn: isOn, summary: player.mix.summary(for: group))
                    StemsGroupButton(group: group)
                }
                .background(isOn ? fill : .clear)
            }
        }
        .disabled(!player.isReady)
    }

    private func name(isOn: Bool, value: String? = nil, summary: String? = nil) -> some View {
        let isSolo = player.mix.solo == group.nome
        return HStack(spacing: 12) {
            Image(systemName: Self.symbol(for: group.nome))
                .font(.system(size: 18, weight: .medium))
                .frame(width: 24)
                .opacity(isOn ? 1 : 0.35)
            VStack(alignment: .leading, spacing: 1) {
                Text(group.nome)
                    .font(.body.weight(isSolo ? .bold : .semibold))
                    .foregroundStyle(isOn ? Color.primary : Color.secondary.opacity(0.7))
                    .lineLimit(1)
                if let summary {
                    Text(summary)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let value {
                Text(value)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 14)
            }
        }
        .padding(.leading, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .gesture(
            LongPressGesture(minimumDuration: 0.4)
                .exclusively(before: TapGesture())
                .onEnded { value in
                    guard player.isReady else { return }
                    switch value {
                    case .first:
                        withAnimation(.snappy) { player.solo(group) }
                    case .second:
                        withAnimation(.snappy) { player.toggleGroup(group) }
                    }
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.nome)
        .accessibilityValue([isSolo ? "Só ele" : (isOn ? "Ligado" : "Desligado"), value ?? summary]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Toque para tirar ou colocar. Segure para ouvir só ele.")
        .accessibilityAction(named: "Ouvir só ele") {
            guard player.isReady else { return }
            player.solo(group)
        }
    }

    /// Ícone de cada grupo (monocromático, como o Palco: a cor fica com a capa).
    static func symbol(for name: String) -> String {
        switch name {
        case "Voz principal": return "music.mic"
        case "Backing vocals": return "person.2"
        case "Bateria": return "metronome"
        case "Percussão": return "sparkles"
        case "Baixo": return "waveform"
        case "Guitarras": return "guitars"
        case "Teclados e synth": return "pianokeys"
        case "Cordas e sopros": return "music.quarternote.3"
        default: return "music.note"
        }
    }
}

// MARK: - Stems dentro do grupo

/// Botão que abre a janela do grupo. Popover do sistema: sai do próprio botão, já com o vidro e a
/// animação do iOS, e fecha tocando fora.
private struct StemsGroupButton: View {
    @Environment(StemsPlayer.self) private var player
    let group: StemsManifest.Group
    @State private var isShown = false

    var body: some View {
        Button {
            isShown = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 44)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!player.isReady)
        .accessibilityLabel("Stems de \(group.nome)")
        .popover(isPresented: $isShown) {
            StemsGroupPopover(group: group)
                .environment(player)
                .preferredColorScheme(.dark)
                .presentationCompactAdaptation(.popover)
        }
        // Trocou a música: a janela era do arquivo anterior.
        .onChange(of: player.current?.id) { _, _ in isShown = false }
    }
}

private struct StemsGroupPopover: View {
    let group: StemsManifest.Group

    var body: some View {
        // Do tamanho exato dos instrumentos. Restaurar fica só na barra de baixo do player: um botão
        // aqui, escondido até algo mudar, deixava um vão embaixo da lista.
        // Sem rolagem quando cabe, para ela não disputar o dedo com o volume.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(width: 274)
    }

    private var content: some View {
        VStack(spacing: 6) {
            ForEach(group.stems) { stem in
                StemVolumeRow(stem: stem, group: group)
            }
        }
        .padding(12)
    }
}

/// Um stem dentro da janela: tocar liga ou desliga; deslizar para os lados muda o volume.
private struct StemVolumeRow: View {
    @Environment(StemsPlayer.self) private var player
    let stem: StemsManifest.Stem
    let group: StemsManifest.Group

    var body: some View {
        StemVolumeSurface(stem: stem, group: group, fill: .white.opacity(0.35)) { percent in
            HStack {
                Text(stem.nome)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(percent == 0 ? "Desligado" : (percent < 100 ? "\(percent)%" : ""))
                    .font(.footnote.monospacedDigit())
            }
            .foregroundStyle(percent > 0 ? .primary : .secondary)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
            .onTapGesture { player.toggleStem(stem, in: group) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(stem.nome)
            .accessibilityValue(percent > 0 ? "\(percent)%" : "Desligado")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Toque para ligar ou desligar.")
            .accessibilityAction { player.toggleStem(stem, in: group) }
        }
        .background(.black.opacity(0.18))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Volume de um stem na própria linha: deslizar para os lados enche ou esvazia o fundo (como o brilho
/// na Central de Controle, que o iOS não oferece pronto para os apps).
private struct StemVolumeSurface<Content: View>: View {
    @Environment(StemsPlayer.self) private var player
    let stem: StemsManifest.Stem
    let group: StemsManifest.Group
    /// Sem som agora por causa do grupo (desligado, ou outro em "só ele"): a linha aparece vazia.
    var isMuted = false
    let fill: Color
    /// Recebe a porcentagem do momento, inclusive durante o arraste.
    @ViewBuilder let content: (Int) -> Content

    /// Quanto o dedo andou (nil = parado).
    @State private var dragged: CGFloat?
    @State private var width: CGFloat = 300

    private var saved: Double {
        isMuted ? 0 : Double(player.mix.level(of: stem, in: group))
    }

    /// Durante o arraste a linha segue o dedo ponto a ponto; `saved` só muda ao soltar.
    private func value(dragged: CGFloat?) -> Double {
        min(1, max(0, saved + Double((dragged ?? 0) / max(width, 1))))
    }

    var body: some View {
        let value = value(dragged: dragged)
        content(Int((value * 100).rounded()))
            .background(alignment: .leading) {
                Rectangle()
                    .fill(fill)
                    .frame(width: width * value)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .gesture(HorizontalPan(onChanged: { drag(to: $0) }, onEnded: { endDrag() }))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: player.setStemGain(Float(min(1, saved + 0.1)), for: stem, in: group)
                case .decrement: player.setStemGain(Float(max(0, saved - 0.1)), for: stem, in: group)
                @unknown default: break
                }
            }
    }

    private func drag(to translation: CGFloat) {
        guard player.isReady else { return }
        // O som acompanha de 5 em 5%; mais que isso não se ouve e só gastaria bateria.
        let step = (value(dragged: translation) * 20).rounded() / 20
        if step != (value(dragged: dragged) * 20).rounded() / 20 {
            player.previewStemGain(Float(step), for: stem, in: group)
        }
        dragged = translation
    }

    private func endDrag() {
        guard let last = dragged else { return }
        dragged = nil
        // Porcentagem inteira, igual à mostrada: perto de zero é desligado, não "0%".
        player.setStemGain(Float((value(dragged: last) * 100).rounded() / 100), for: stem, in: group)
    }
}

/// Deslizar para os lados. Gesto do UIKit, como o de fechar o player (`PlayerDismissPan`): só começa
/// quando o dedo vai mais para o lado, então puxar para baixo em cima da lista continua fechando.
private struct HorizontalPan: UIGestureRecognizerRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            onChanged(recognizer.translation(in: recognizer.view).x)
        case .ended, .cancelled, .failed:
            onEnded()
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }
}
