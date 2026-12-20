import SwiftUI

/// Aviso no topo depois de abrir uma música no Octo (Compartilhar, AirDrop, Arquivos, "+"):
/// "Importando…", "Música importada" (com Tocar), "Já estava na Biblioteca" ou erro.
/// Some sozinho depois de alguns segundos; tocar no aviso fecha.
struct ImportNoticeBanner: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    @Environment(StemsPlayer.self) private var stems

    var body: some View {
        ZStack(alignment: .top) {
            if let notice = offline.importNotice {
                content(notice)
                    .id(notice.id)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: notice.id) {
                        // "Importando…" fica até terminar; os outros somem sozinhos.
                        guard notice.kind != .importing else { return }
                        try? await Task.sleep(for: .seconds(notice.tracks.isEmpty ? 3.5 : 6))
                        if offline.importNotice?.id == notice.id {
                            withAnimation(.snappy) { offline.importNotice = nil }
                        }
                    }
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: offline.importNotice)
        .sensoryFeedback(trigger: offline.importNotice) { _, new in
            switch new?.kind {
            case .done: return .success
            case .already: return .impact(weight: .light)
            case .failed: return .error
            default: return nil
            }
        }
    }

    private func content(_ notice: ImportNotice) -> some View {
        let canPlay = notice.kind != .importing && notice.kind != .failed && !notice.tracks.isEmpty
        let canDismiss = notice.kind != .importing

        return HStack(spacing: 12) {
            leading(notice)
                .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 1) {
                Text(notice.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if let detail = notice.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if canPlay {
                Button {
                    play(notice)
                } label: {
                    Label("Tocar", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(.accentColor)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: 460)
        .octoGlass(in: Capsule(), interactive: true)
        .padding(.horizontal, 16)
        .contentShape(Capsule())
        .onTapGesture {
            guard canDismiss else { return }
            dismissNotice()
        }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if canPlay {
                Button("Tocar") { play(notice) }
            }
            if canDismiss {
                Button("Fechar aviso") { dismissNotice() }
            }
        }
    }

    private func play(_ notice: ImportNotice) {
        let tracks = notice.tracks
        guard !tracks.isEmpty else { return }
        dismissNotice()
        // Música em stems vai para o player de stems (no player normal só a
        // primeira faixa, a voz, tocaria).
        let normal = tracks.filter { !StemsLibrary.isStemsFile($0) }
        if normal.isEmpty {
            let stemsTracks = tracks.map(StemsTrack.init)
            stems.play(stemsTracks[0], in: stemsTracks)
        } else {
            Task { await player.play(track: normal[0], in: normal) }
        }
    }

    private func dismissNotice() {
        withAnimation(.snappy) { offline.importNotice = nil }
    }

    @ViewBuilder
    private func leading(_ notice: ImportNotice) -> some View {
        switch notice.kind {
        case .importing:
            ProgressView()
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
        case .done, .already:
            if let image = offline.artworkImage(for: notice.artworkFilename, size: .thumb) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                Image(systemName: notice.kind == .done ? "checkmark.circle.fill" : "music.note")
                    .font(.title2)
                    .foregroundStyle(notice.kind == .done ? Color.green : Color.secondary)
            }
        }
    }
}
