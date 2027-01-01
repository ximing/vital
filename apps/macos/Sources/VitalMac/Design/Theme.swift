import AppKit
import SwiftUI

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Mineral Garden semantic palette matching Vital Web & HarmonyOS (`apps/harmony/DESIGN.md`).
enum Theme {
    static func dynamicNS(light: UInt32, dark: UInt32, alphaLight: CGFloat = 1, alphaDark: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? alphaDark : alphaLight
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: alpha
            )
        }
    }

    private static func dynamic(light: UInt32, dark: UInt32, alphaLight: CGFloat = 1, alphaDark: CGFloat = 1) -> Color {
        Color(nsColor: dynamicNS(light: light, dark: dark, alphaLight: alphaLight, alphaDark: alphaDark))
    }

    static let nsCanvas = dynamicNS(light: 0xF3F5F2, dark: 0x0F1210)
    static let nsSurface = dynamicNS(light: 0xFFFFFF, dark: 0x161B18)
    static let nsSurfaceMuted = dynamicNS(light: 0xE9EEE9, dark: 0x1E2521)
    static let nsInk = dynamicNS(light: 0x1B211D, dark: 0xECEFEB)
    static let nsMuted = dynamicNS(light: 0x4F5A52, dark: 0xABB5AC)
    static let nsTertiary = dynamicNS(light: 0x7A877D, dark: 0x768279)
    static let nsAccent = dynamicNS(light: 0x186E47, dark: 0x5FD3A1)
    static let nsAccentSoft70 = dynamicNS(light: 0x186E47, dark: 0x5FD3A1, alphaLight: 0.70, alphaDark: 0.70)
    static let nsAccentSoft32 = dynamicNS(light: 0x186E47, dark: 0x5FD3A1, alphaLight: 0.32, alphaDark: 0.32)
    static let nsAccentSoft22 = dynamicNS(light: 0x186E47, dark: 0x5FD3A1, alphaLight: 0.22, alphaDark: 0.22)
    static let nsSelected = dynamicNS(light: 0xEAF4EE, dark: 0x1C3529)

    static let canvas = dynamic(light: 0xF3F5F2, dark: 0x0F1210)
    static let railSurface = dynamic(light: 0xFFFFFF, dark: 0x121614)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x161B18)
    static let surfaceMuted = dynamic(light: 0xE9EEE9, dark: 0x1E2521)
    static let hoverFill = dynamic(light: 0x1B211D, dark: 0xECEFEB, alphaLight: 0.045, alphaDark: 0.06)
    static let cardShadow = dynamic(light: 0x1B211D, dark: 0x000000, alphaLight: 0.045, alphaDark: 0.16)
    static let ink = dynamic(light: 0x1B211D, dark: 0xECEFEB)
    static let muted = dynamic(light: 0x4F5A52, dark: 0xABB5AC)
    static let tertiary = dynamic(light: 0x7A877D, dark: 0x768279)
    static let accent = dynamic(light: 0x186E47, dark: 0x5FD3A1)
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x0B1D15)
    static let selected = dynamic(light: 0xEAF4EE, dark: 0x1C3529)
    static let hairline = dynamic(light: 0x1B211D, dark: 0xECEFEB, alphaLight: 0.095, alphaDark: 0.10)
    static let danger = dynamic(light: 0xB93834, dark: 0xF5918A)
    static let dangerSoft = dynamic(light: 0xB93834, dark: 0xF5918A, alphaLight: 0.12, alphaDark: 0.16)
    static let warning = dynamic(light: 0xB4690E, dark: 0xF2B968)
    static let warningSoft = dynamic(light: 0xB4690E, dark: 0xF2B968, alphaLight: 0.13, alphaDark: 0.16)

    /// Vital server priority scale (`apps/server/src/db/schema/tasks.ts`):
    /// `0` = P0 紧急 (highest), `1` = P1 高, `2` = P2 中, `3` = P3 普通 (default).
    static let defaultTaskPriority = 3

    static func isElevatedPriority(_ priority: Int) -> Bool {
        (0...2).contains(priority)
    }

    static func priorityColor(_ priority: Int) -> Color {
        switch priority {
        case 0: return danger
        case 1: return warning
        case 2: return accent
        default: return tertiary
        }
    }

    static func priorityLabel(_ priority: Int) -> String {
        switch priority {
        case 0: return "紧急"
        case 1: return "高"
        case 2: return "中"
        default: return "普通"
        }
    }
}

struct VitalBrandMark: View {
    var size: CGFloat = 24
    var cornerRadius: CGFloat = 6

    private static let cachedLogo: NSImage? = {
        guard let path = Bundle.main.path(forResource: "brand-logo", ofType: "png") else { return nil }
        return NSImage(contentsOfFile: path)
    }()

    var body: some View {
        Group {
            if let nsImage = Self.cachedLogo {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Theme.accent)
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: size * 0.5, weight: .semibold))
                        .foregroundStyle(Theme.onAccent)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct VitalHoverModifier: ViewModifier {
    var cornerRadius: CGFloat = 7
    var active: Bool = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering: Bool = false

    func body(content: Content) -> some View {
        let effectiveHover = isEnabled && isHovering
        content
            .background(
                (active ? Theme.selected : (effectiveHover ? Theme.hoverFill : .clear)),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { hovering in
                let next = isEnabled && hovering
                if isHovering != next {
                    withAnimation(.easeOut(duration: 0.12)) {
                        isHovering = next
                    }
                }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled && isHovering {
                    isHovering = false
                }
            }
    }
}

extension View {
    /// Subtle macOS desktop hover highlight that preserves active selection styling.
    func vitalHover(cornerRadius: CGFloat = 7, active: Bool = false) -> some View {
        modifier(VitalHoverModifier(cornerRadius: cornerRadius, active: active))
    }

    /// Unified Mineral Garden elevated card surface with crisp hairline and subtle ambient depth.
    /// Shadow is applied strictly to the background shape so SwiftUI never offscreen-rasterizes child subtrees.
    func vitalCard(cornerRadius: CGFloat = 14) -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Theme.surface)
                    .shadow(color: Theme.cardShadow, radius: 6, x: 0, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            )
    }
}

struct VitalPrimaryButtonStyle: ButtonStyle {
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        VitalHoverButtonBody(configuration: configuration, compact: compact, kind: .primary)
    }
}

struct VitalSecondaryButtonStyle: ButtonStyle {
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        VitalHoverButtonBody(configuration: configuration, compact: compact, kind: .secondary)
    }
}

struct VitalDangerButtonStyle: ButtonStyle {
    var compact: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        VitalHoverButtonBody(configuration: configuration, compact: compact, kind: .danger)
    }
}

private struct VitalHoverButtonBody: View {
    enum Kind { case primary, secondary, danger }
    let configuration: ButtonStyle.Configuration
    let compact: Bool
    let kind: Kind
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering: Bool = false

    private var effectiveHover: Bool {
        isEnabled && isHovering
    }

    private var font: Font {
        switch kind {
        case .primary: return .system(size: compact ? 12.5 : 13.5, weight: .semibold)
        case .secondary: return .system(size: compact ? 12.5 : 13, weight: .medium)
        case .danger: return .system(size: compact ? 12 : 13, weight: .medium)
        }
    }

    private var foreground: Color {
        switch kind {
        case .primary: return Theme.onAccent
        case .secondary: return Theme.ink
        case .danger: return Theme.danger
        }
    }

    private var background: Color {
        switch kind {
        case .primary:
            return Theme.accent.opacity(configuration.isPressed ? 0.80 : (effectiveHover ? 0.90 : 1.0))
        case .secondary:
            return configuration.isPressed
                ? Theme.surfaceMuted.opacity(0.68)
                : (effectiveHover ? Theme.surfaceMuted.opacity(0.86) : Theme.surfaceMuted)
        case .danger:
            if configuration.isPressed {
                return Theme.dangerSoft.opacity(0.65)
            }
            return effectiveHover ? Theme.danger.opacity(0.22) : Theme.dangerSoft
        }
    }

    private var borderColor: Color {
        guard effectiveHover else { return .clear }
        switch kind {
        case .primary:
            return .clear
        case .secondary:
            return Theme.hairline
        case .danger:
            return Theme.danger.opacity(0.45)
        }
    }

    var body: some View {
        configuration.label
            .font(font)
            .foregroundStyle(foreground)
            .padding(.horizontal, kind == .primary ? (compact ? 11 : 14) : (compact ? 10 : 12))
            .padding(.vertical, kind == .primary ? (compact ? 5.5 : 7.5) : (compact ? 5 : 6.5))
            .background(background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .onHover { hovering in
                let next = isEnabled && hovering
                if isHovering != next {
                    withAnimation(.easeOut(duration: 0.12)) { isHovering = next }
                }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled && isHovering {
                    isHovering = false
                }
            }
            .opacity(isEnabled ? 1.0 : 0.42)
    }
}
