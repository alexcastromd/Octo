import SwiftUI

/// Botão do timer para dormir. O timer é um só para o app: vale para o player que estiver tocando.
struct SleepTimerMenu: View {
    @Environment(AudioPlayerManager.self) private var player
    var side: CGFloat = 40

    private var isActive: Bool { player.sleepTimerEnd != nil || player.sleepAtEndOfTrack }

    var body: some View {
        Menu {
            if isActive {
                Button(role: .destructive) {
                    player.cancelSleepTimer()
                } label: {
                    Label("Desligar timer", systemImage: "moon.zzz")
                }
            }
            Button {
                player.setSleepAtEndOfTrack()
            } label: {
                Label("No fim desta faixa", systemImage: "text.line.last.and.arrowtriangle.forward")
            }
            ForEach([5, 15, 30, 45, 60, 90], id: \.self) { minutes in
                Button("\(minutes) minutos") {
                    player.setSleepTimer(minutes: minutes)
                }
            }
        } label: {
            PlayerModeIcon(name: isActive ? "moon.fill" : "moon", isOn: isActive, side: side)
        }
        .accessibilityLabel("Timer para dormir")
    }
}

/// Ícone de aleatório, repetir e timer: com o círculo atrás quando está ligado.
struct PlayerModeIcon: View {
    let name: String
    let isOn: Bool
    var side: CGFloat = 40

    var body: some View {
        Image(systemName: name)
            .foregroundStyle(Color.white.opacity(isOn ? 1 : 0.8))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: side, height: side)
            .background(isOn ? Color.white.opacity(0.24) : .clear, in: Circle())
            .contentShape(Circle())
    }
}

/// "Para em 12:30", embaixo do selo do formato.
struct SleepTimerNotice: View {
    @Environment(AudioPlayerManager.self) private var player

    var body: some View {
        if player.sleepTimerEnd != nil || player.sleepAtEndOfTrack {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Label(label(now: context.date), systemImage: "moon.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 6)
        }
    }

    private func label(now: Date) -> String {
        if player.sleepAtEndOfTrack { return "Para no fim desta faixa" }
        guard let end = player.sleepTimerEnd else { return "" }
        let remaining = max(Int(end.timeIntervalSince(now)), 0)
        return String(format: "Para em %d:%02d", remaining / 60, remaining % 60)
    }
}
