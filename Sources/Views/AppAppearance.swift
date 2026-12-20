import SwiftUI

// MARK: - Personalização (Ajustes → Aparência)

/// Cor de destaque do app inteiro (abas, botões, interruptores, faixa tocando...).
/// Não acompanha mais a capa: "Cor do álbum" pintava o app todo a cada música, e isso
/// confundia. A cor da capa fica só no player (Ajustes → Tocando agora → Cores do álbum).
/// Quem tinha "Cor do álbum" salvo cai no Azul (valor desconhecido → .system).
enum AppAccent: String, CaseIterable, Identifiable {
    case system, sky, teal, mint, green, yellow, orange, red, pink, magenta, purple, indigo, brown, graphite, custom
    var id: String { rawValue }

    static let storageKey = "appAccent"
    /// Cor personalizada, em hex (#RRGGBB).
    static let customStorageKey = "appAccent.custom"
    static let defaultCustomHex = "#FF2D55"

    var label: String {
        switch self {
        case .system: return "Azul"
        case .sky: return "Céu"
        case .teal: return "Turquesa"
        case .mint: return "Menta"
        case .green: return "Verde"
        case .yellow: return "Amarelo"
        case .orange: return "Laranja"
        case .red: return "Vermelho"
        case .pink: return "Rosa"
        case .magenta: return "Magenta"
        case .purple: return "Roxo"
        case .indigo: return "Anil"
        case .brown: return "Marrom"
        case .graphite: return "Grafite"
        case .custom: return "Personalizada"
        }
    }

    /// Cor fixa; nil em "Azul" (cor do app). A personalizada vem dos Ajustes.
    var fixedColor: Color? {
        switch self {
        case .system: return nil
        case .sky: return .cyan
        case .teal: return .teal
        case .mint: return .mint
        case .green: return .green
        case .yellow: return .yellow
        case .orange: return .orange
        case .red: return .red
        case .pink: return .pink
        case .magenta: return Color(red: 0.85, green: 0.20, blue: 0.75)
        case .purple: return .purple
        case .indigo: return .indigo
        case .brown: return .brown
        case .graphite: return Color(.systemGray)
        case .custom: return Self.customColor
        }
    }

    /// Cor personalizada guardada (ou a padrão, se ainda não escolheram).
    static var customColor: Color {
        Color(hex: UserDefaults.standard.string(forKey: customStorageKey) ?? defaultCustomHex)
            ?? Color(hex: defaultCustomHex)!
    }

    /// Resolve a cor de destaque em sRGB estável (os players forçados em modo escuro não
    /// herdam uma versão de modo claro vinda da raiz do app). nil = azul do app.
    static func resolve(raw: String) -> Color? {
        (AppAccent(rawValue: raw) ?? .system).fixedColor.map { ArtworkTint.stableSRGB($0) }
    }

    /// Amostra mostrada no seletor.
    var swatch: AnyShapeStyle {
        switch self {
        case .system: return AnyShapeStyle(Color("AccentColor"))
        default: return AnyShapeStyle(fixedColor ?? .accentColor)
        }
    }
}

extension Color {
    /// "#RRGGBB" → cor sRGB.
    init?(hex: String) {
        let digits = hex.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(.sRGB,
                  red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    /// Cor → "#RRGGBB" (sRGB), para guardar a personalizada.
    var hexString: String {
        let c = UIColor(self).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}

/// Fundo da tela "Tocando agora".
enum PlayerBackgroundStyle: String, CaseIterable, Identifiable {
    case blur, color, plain
    var id: String { rawValue }

    static let storageKey = "nowPlaying.background"

    var label: String {
        switch self {
        case .blur: return "Capa desfocada"
        case .color: return "Cor do álbum"
        case .plain: return "Simples"
        }
    }
}

/// Aplica a cor de destaque escolhida no app inteiro (sempre a dos Ajustes, nunca a da capa).
struct AppAccentModifier: ViewModifier {
    @AppStorage(AppAccent.storageKey) private var accentRaw = AppAccent.system.rawValue
    /// Observado para a personalizada atualizar na hora.
    @AppStorage(AppAccent.customStorageKey) private var customHex = AppAccent.defaultCustomHex

    private var resolved: Color? {
        let accent = AppAccent(rawValue: accentRaw) ?? .system
        if accent == .custom { return Color(hex: customHex) }
        return accent.fixedColor
    }

    func body(content: Content) -> some View {
        content
            // .tint pinta os controles; .accentColor também muda o Color.accentColor que as
            // telas usam direto (faixa tocando, ícones ativos).
            .tint(resolved)
            .accentColor(resolved)
    }
}

extension View {
    func appAccent() -> some View { modifier(AppAccentModifier()) }
}

// MARK: - Peças visuais dos Ajustes (no jeito do app Ajustes do iOS)

/// Ícone em quadrado colorido arredondado, como nas linhas do app Ajustes.
struct SettingsIcon: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Linha "ícone + título", com valor opcional à direita.
struct SettingsRow: View {
    let title: String
    let icon: String
    let color: Color
    var value: String? = nil

    var body: some View {
        if let value {
            LabeledContent {
                Text(value)
            } label: {
                label
            }
        } else {
            label
        }
    }

    private var label: some View {
        Label {
            Text(title)
        } icon: {
            SettingsIcon(systemName: icon, color: color)
        }
    }
}

/// Bolinhas de cor para escolher o destaque.
struct AccentSwatchPicker: View {
    @Binding var selection: String
    @AppStorage(AppAccent.customStorageKey) private var customHex = AppAccent.defaultCustomHex

    private let columns = [GridItem(.adaptive(minimum: 40), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(AppAccent.allCases) { accent in
                    let selected = accent.rawValue == selection
                    Button {
                        withAnimation(.snappy) { selection = accent.rawValue }
                    } label: {
                        Circle()
                            .fill(accent == .custom ? AnyShapeStyle(Color(hex: customHex) ?? AppAccent.customColor) : accent.swatch)
                            .frame(width: 32, height: 32)
                            // Personalizada: aro de arco-íris, para se distinguir das fixas.
                            .overlay {
                                if accent == .custom {
                                    Circle().strokeBorder(AngularGradient(
                                        colors: [.pink, .orange, .yellow, .green, .teal, .indigo, .purple, .pink],
                                        center: .center
                                    ), lineWidth: 3)
                                }
                            }
                            .overlay {
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .padding(3)
                            .overlay(
                                Circle().stroke(Color.primary.opacity(selected ? 0.35 : 0), lineWidth: 2)
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(accent.label)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            if selection == AppAccent.custom.rawValue {
                ColorPicker("Escolher a cor", selection: Binding(
                    get: { Color(hex: customHex) ?? AppAccent.customColor },
                    set: { customHex = $0.hexString }
                ), supportsOpacity: false)
            } else {
                Text((AppAccent(rawValue: selection) ?? .system).label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}
