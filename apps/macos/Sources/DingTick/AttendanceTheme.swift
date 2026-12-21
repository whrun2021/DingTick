import SwiftUI
import DingTickCore

private struct AppSkinKey: EnvironmentKey {
    nonisolated static let defaultValue: AppSkin = .standard
}

extension EnvironmentValues {
    var appSkin: AppSkin {
        get { self[AppSkinKey.self] }
        set { self[AppSkinKey.self] = newValue }
    }
}

struct SkinPalette {
    let skin: AppSkin
    let colorScheme: ColorScheme

    private var dark: Bool { colorScheme == .dark }

    // MARK: - Panel & Ambient Tokens

    var panelTint: Color {
        switch skin {
        case .standard:
            .clear
        case .christmas:
            dark ? Color(hex: 0x0B241C, opacity: 0.72) : Color(hex: 0xEFF9F4, opacity: 0.74)
        case .springFestival:
            Color(hex: 0xB8141E, opacity: 0.86)
        }
    }

    var panelSolidBackground: Color {
        switch skin {
        case .standard:
            Color(nsColor: .windowBackgroundColor)
        case .christmas:
            dark ? Color(hex: 0x0D221B) : Color(hex: 0xEFF8F3)
        case .springFestival:
            Color(hex: 0x9E1019)
        }
    }

    var ambientPrimary: Color? {
        switch skin {
        case .standard:
            nil
        case .christmas:
            dark ? Color(hex: 0x10B981, opacity: 0.10) : Color(hex: 0x15803D, opacity: 0.06)
        case .springFestival:
            Color(hex: 0xEF4444, opacity: 0.28)
        }
    }

    var ambientSecondary: Color? {
        switch skin {
        case .standard:
            nil
        case .christmas:
            dark ? Color(hex: 0xFBBF24, opacity: 0.08) : Color(hex: 0xD97706, opacity: 0.05)
        case .springFestival:
            Color(hex: 0xF59E0B, opacity: 0.22)
        }
    }

    var topHairline: Color {
        switch skin {
        case .standard:
            Color.white.opacity(dark ? 0.14 : 0.65)
        case .christmas:
            dark ? Color(hex: 0xFCD34D, opacity: 0.24) : Color(hex: 0x15803D, opacity: 0.18)
        case .springFestival:
            Color(hex: 0xFDE047, opacity: 0.45)
        }
    }

    // MARK: - Brand & Swatch Tokens

    var brandPrimary: Color {
        switch skin {
        case .standard:
            Color(hex: 0x0A84FF)
        case .christmas:
            dark ? Color(hex: 0x10B981) : Color(hex: 0x15803D)
        case .springFestival:
            Color(hex: 0xF59E0B)
        }
    }

    var brandSecondary: Color {
        switch skin {
        case .standard:
            Color(hex: 0x6366F1)
        case .christmas:
            dark ? Color(hex: 0xD97706) : Color(hex: 0xB45309)
        case .springFestival:
            Color(hex: 0xFDE047)
        }
    }

    var prominentForeground: Color {
        switch skin {
        case .standard, .christmas:
            .white
        case .springFestival:
            Color(hex: 0x4A070C)
        }
    }

    var swatchGradient: [Color] {
        switch skin {
        case .standard:
            dark
                ? [Color(hex: 0x1E293B), Color(hex: 0x0F172A)]
                : [Color(hex: 0xEFF6FF), Color(hex: 0xE0E7FF)]
        case .christmas:
            dark
                ? [Color(hex: 0x0F3B2E), Color(hex: 0x0A241C)]
                : [Color(hex: 0xDCFCE7), Color(hex: 0xFEF3C7)]
        case .springFestival:
            [Color(hex: 0xDC2626), Color(hex: 0x8F0E16)]
        }
    }

    var swatchAccent: Color {
        switch skin {
        case .standard:
            dark ? Color(hex: 0x60A5FA) : Color(hex: 0x2563EB)
        case .christmas:
            dark ? Color(hex: 0x34D399) : Color(hex: 0x15803D)
        case .springFestival:
            dark ? Color(hex: 0xFCD34D) : Color(hex: 0xDC2626)
        }
    }

    var festiveTagFill: Color {
        switch skin {
        case .standard:
            Color.primary.opacity(0.08)
        case .christmas:
            dark ? Color(hex: 0xFBBF24, opacity: 0.22) : Color(hex: 0xDC2626, opacity: 0.14)
        case .springFestival:
            Color(hex: 0xFDE047, opacity: 0.24)
        }
    }

    var festiveTagForeground: Color {
        switch skin {
        case .standard:
            .secondary
        case .christmas:
            dark ? Color(hex: 0xFDE68A) : Color(hex: 0xB91C1C)
        case .springFestival:
            Color(hex: 0xFEF08A)
        }
    }

    // MARK: - Card Tokens

    func cardFill(reduceTransparency: Bool) -> Color {
        switch skin {
        case .standard:
            if reduceTransparency {
                return dark ? Color.white.opacity(0.11) : Color(nsColor: .controlBackgroundColor)
            }
            return dark ? Color.white.opacity(0.055) : Color.white.opacity(0.62)
        case .christmas:
            if reduceTransparency {
                return dark ? Color(hex: 0x14352A) : Color(hex: 0xFAFEFC)
            }
            return dark ? Color(hex: 0x13382C, opacity: 0.56) : Color.white.opacity(0.74)
        case .springFestival:
            if reduceTransparency {
                return Color(hex: 0x7A0C14)
            }
            return Color(hex: 0x6E0A12, opacity: 0.62)
        }
    }

    var cardBorderColors: [Color] {
        switch skin {
        case .standard:
            [
                Color.white.opacity(dark ? 0.22 : 0.85),
                Color.white.opacity(dark ? 0.06 : 0.25),
                Color.black.opacity(dark ? 0.20 : 0.06),
            ]
        case .christmas:
            [
                dark ? Color(hex: 0xFCD34D, opacity: 0.28) : Color.white.opacity(0.92),
                dark ? Color(hex: 0x34D399, opacity: 0.14) : Color(hex: 0x16A34A, opacity: 0.18),
                dark ? Color.black.opacity(0.28) : Color(hex: 0x064E3B, opacity: 0.08),
            ]
        case .springFestival:
            [
                Color(hex: 0xFDE047, opacity: 0.48),
                Color(hex: 0xF59E0B, opacity: 0.20),
                Color(hex: 0x3F0509, opacity: 0.38),
            ]
        }
    }

    var cardShadowColor: Color {
        switch skin {
        case .standard:
            Color.black.opacity(dark ? 0.28 : 0.05)
        case .christmas:
            dark ? Color.black.opacity(0.34) : Color(hex: 0x064E3B, opacity: 0.07)
        case .springFestival:
            Color(hex: 0x260205, opacity: 0.42)
        }
    }

    // MARK: - Control & Chrome Tokens

    var pillFill: Color {
        switch skin {
        case .standard:
            Color.primary.opacity(dark ? 0.08 : 0.05)
        case .christmas:
            dark ? Color(hex: 0x34D399, opacity: 0.14) : Color(hex: 0x15803D, opacity: 0.08)
        case .springFestival:
            Color(hex: 0xFDE047, opacity: 0.16)
        }
    }

    var pillBorder: Color {
        switch skin {
        case .standard:
            Color.primary.opacity(dark ? 0.12 : 0.07)
        case .christmas:
            dark ? Color(hex: 0xFCD34D, opacity: 0.22) : Color(hex: 0x15803D, opacity: 0.16)
        case .springFestival:
            Color(hex: 0xFDE047, opacity: 0.34)
        }
    }

    var divider: Color {
        switch skin {
        case .standard:
            Color.primary.opacity(dark ? 0.12 : 0.10)
        case .christmas:
            dark ? Color(hex: 0x34D399, opacity: 0.18) : Color(hex: 0x15803D, opacity: 0.14)
        case .springFestival:
            Color(hex: 0xFDE047, opacity: 0.22)
        }
    }

    var footerBackground: Color {
        switch skin {
        case .standard:
            Color.primary.opacity(dark ? 0.03 : 0.02)
        case .christmas:
            dark ? Color(hex: 0x061912, opacity: 0.42) : Color(hex: 0xDCFCE7, opacity: 0.28)
        case .springFestival:
            Color(hex: 0x56070D, opacity: 0.56)
        }
    }

    func buttonSecondaryFill(hovered: Bool) -> Color {
        switch skin {
        case .standard:
            let alpha = hovered ? (dark ? 0.14 : 0.085) : (dark ? 0.08 : 0.045)
            return Color.primary.opacity(alpha)
        case .christmas:
            if hovered {
                return dark ? Color(hex: 0x34D399, opacity: 0.20) : Color(hex: 0x15803D, opacity: 0.12)
            }
            return dark ? Color(hex: 0x34D399, opacity: 0.11) : Color(hex: 0x15803D, opacity: 0.065)
        case .springFestival:
            return Color(hex: 0xFDE047, opacity: hovered ? 0.26 : 0.15)
        }
    }

    var buttonSecondaryBorder: Color {
        switch skin {
        case .standard:
            Color.primary.opacity(dark ? 0.16 : 0.12)
        case .christmas:
            dark ? Color(hex: 0x34D399, opacity: 0.26) : Color(hex: 0x15803D, opacity: 0.18)
        case .springFestival:
            Color(hex: 0xFDE047, opacity: 0.34)
        }
    }

    var prominentSheenOpacity: Double {
        switch skin {
        case .standard: 0.22
        case .christmas, .springFestival: 0.28
        }
    }

    // MARK: - Semantic Status & Punch Card Tokens

    var success: Color {
        switch skin {
        case .standard:
            dark ? Color(hex: 0x34D399) : Color(hex: 0x16A34A)
        case .christmas:
            dark ? Color(hex: 0x34D399) : Color(hex: 0x15803D)
        case .springFestival:
            Color(hex: 0x34D399)
        }
    }

    var warning: Color {
        switch skin {
        case .standard:
            dark ? Color(hex: 0xFBBF24) : Color(hex: 0xD97706)
        case .christmas:
            dark ? Color(hex: 0xFCD34D) : Color(hex: 0xCA8A04)
        case .springFestival:
            Color(hex: 0xFDE047)
        }
    }

    var overtime: Color {
        switch skin {
        case .standard:
            dark ? Color(hex: 0xFB923C) : Color(hex: 0xEA580C)
        case .christmas:
            dark ? Color(hex: 0xFB923C) : Color(hex: 0xC2410C)
        case .springFestival:
            Color(hex: 0xFDBA74)
        }
    }

    var danger: Color {
        switch skin {
        case .standard, .christmas:
            dark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626)
        case .springFestival:
            Color(hex: 0xFCA5A5)
        }
    }

    var teal: Color {
        switch skin {
        case .standard, .christmas:
            dark ? Color(hex: 0x2DD4BF) : Color(hex: 0x0D9488)
        case .springFestival:
            Color(hex: 0x34D399)
        }
    }

    var startPunchAccent: Color {
        switch skin {
        case .standard:
            dark ? Color(hex: 0x60A5FA) : Color(hex: 0x2563EB)
        case .christmas:
            dark ? Color(hex: 0x38BDF8) : Color(hex: 0x0284C7)
        case .springFestival:
            Color(hex: 0xFDE047)
        }
    }

    var endPunchAccent: Color {
        switch skin {
        case .standard:
            dark ? Color(hex: 0xFB923C) : Color(hex: 0xEA580C)
        case .christmas:
            dark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626)
        case .springFestival:
            Color(hex: 0xFDBA74)
        }
    }

    // MARK: - Timeline Tokens

    var timelineTrackFill: Color {
        switch skin {
        case .standard:
            dark ? Color.white.opacity(0.09) : Color.black.opacity(0.065)
        case .christmas:
            dark ? Color(hex: 0x34D399, opacity: 0.14) : Color(hex: 0x15803D, opacity: 0.09)
        case .springFestival:
            Color(hex: 0x2A0306, opacity: 0.42)
        }
    }

    var timelineTrackStroke: Color {
        switch skin {
        case .standard:
            dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
        case .christmas:
            dark ? Color(hex: 0xFCD34D, opacity: 0.16) : Color(hex: 0x15803D, opacity: 0.12)
        case .springFestival:
            Color(hex: 0xFDE047, opacity: 0.26)
        }
    }

    var timelineSurfaceDivider: Color {
        switch skin {
        case .standard:
            dark ? Color(hex: 0x1F242D) : Color(hex: 0xF3F6FA)
        case .christmas:
            dark ? Color(hex: 0x123127) : Color(hex: 0xECFDF5)
        case .springFestival:
            Color(hex: 0x700A12)
        }
    }

    var timelineBreakColor: Color {
        switch skin {
        case .standard:
            dark ? Color(hex: 0xFBBF24) : Color(hex: 0xF59E0B)
        case .christmas:
            dark ? Color(hex: 0xFCD34D) : Color(hex: 0xD97706)
        case .springFestival:
            Color(hex: 0xFDE047)
        }
    }

    var timelineCompletedBase: Color {
        switch skin {
        case .standard:
            dark ? Color(hex: 0x34D399).opacity(0.62) : Color(hex: 0x16A34A).opacity(0.58)
        case .christmas:
            dark ? Color(hex: 0x10B981).opacity(0.66) : Color(hex: 0x15803D).opacity(0.60)
        case .springFestival:
            Color(hex: 0x34D399, opacity: 0.72)
        }
    }

    var timelineCursorRing: Color {
        switch skin {
        case .standard:
            dark ? Color.black.opacity(0.65) : Color.white
        case .christmas:
            dark ? Color(hex: 0x062016) : Color.white
        case .springFestival:
            Color(hex: 0x5C070E)
        }
    }
}

struct PhaseStyle {
    let accent: Color
    let secondaryAccent: Color
    let isLiveCounting: Bool

    init(timer: AttendanceTimer, colorScheme: ColorScheme, skin: AppSkin = .standard) {
        let dark = colorScheme == .dark
        switch skin {
        case .standard:
            switch timer {
            case .beforeStart:
                accent = dark ? Color(hex: 0x60A5FA) : Color(hex: 0x2563EB)
                secondaryAccent = dark ? Color(hex: 0x7DD3FC) : Color(hex: 0x38BDF8)
                isLiveCounting = true
            case .startDue, .flexibleStart:
                accent = dark ? Color(hex: 0xFBBF24) : Color(hex: 0xD97706)
                secondaryAccent = dark ? Color(hex: 0xFDE68A) : Color(hex: 0xF59E0B)
                isLiveCounting = true
            case .pastFlexibleStart:
                accent = dark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626)
                secondaryAccent = dark ? Color(hex: 0xFCA5A5) : Color(hex: 0xF97316)
                isLiveCounting = true
            case .beforeEnd(_, .dingtalk), .beforeEnd(_, .manual):
                accent = dark ? Color(hex: 0x0A84FF) : Color(hex: 0x007AFF)
                secondaryAccent = dark ? Color(hex: 0x6366F1) : Color(hex: 0x4F46E5)
                isLiveCounting = true
            case .beforeEnd(_, .reference), .needsEndConfirmation:
                accent = dark ? Color(hex: 0xF59E0B) : Color(hex: 0xEA580C)
                secondaryAccent = dark ? Color(hex: 0x818CF8) : Color(hex: 0x6366F1)
                isLiveCounting = timer != .needsEndConfirmation
            case .endDue:
                accent = dark ? Color(hex: 0x34D399) : Color(hex: 0x10B981)
                secondaryAccent = dark ? Color(hex: 0x2DD4BF) : Color(hex: 0x06B6D4)
                isLiveCounting = true
            case .overtime:
                accent = dark ? Color(hex: 0xFB923C) : Color(hex: 0xEA580C)
                secondaryAccent = dark ? Color(hex: 0xFBBF24) : Color(hex: 0xF59E0B)
                isLiveCounting = true
            case .completed:
                accent = dark ? Color(hex: 0x34D399) : Color(hex: 0x16A34A)
                secondaryAccent = dark ? Color(hex: 0x2DD4BF) : Color(hex: 0x0D9488)
                isLiveCounting = false
            case .rest:
                accent = dark ? Color(hex: 0xA78BFA) : Color(hex: 0x7C3AED)
                secondaryAccent = dark ? Color(hex: 0xC4B5FD) : Color(hex: 0x6366F1)
                isLiveCounting = false
            case .pending, .disconnected:
                accent = dark ? Color(hex: 0x94A3B8) : Color(hex: 0x64748B)
                secondaryAccent = dark ? Color(hex: 0xCBD5E1) : Color(hex: 0x94A3B8)
                isLiveCounting = false
            }

        case .christmas:
            switch timer {
            case .beforeStart:
                accent = dark ? Color(hex: 0x38BDF8) : Color(hex: 0x0284C7)
                secondaryAccent = dark ? Color(hex: 0x7DD3FC) : Color(hex: 0x0EA5E9)
                isLiveCounting = true
            case .startDue, .flexibleStart:
                accent = dark ? Color(hex: 0xD97706) : Color(hex: 0xB45309)
                secondaryAccent = dark ? Color(hex: 0xFBBF24) : Color(hex: 0xD97706)
                isLiveCounting = true
            case .pastFlexibleStart:
                accent = dark ? Color(hex: 0xEF4444) : Color(hex: 0xDC2626)
                secondaryAccent = dark ? Color(hex: 0xFCA5A5) : Color(hex: 0xEF4444)
                isLiveCounting = true
            case .beforeEnd(_, .dingtalk), .beforeEnd(_, .manual):
                accent = dark ? Color(hex: 0x10B981) : Color(hex: 0x15803D)
                secondaryAccent = dark ? Color(hex: 0x0F766E) : Color(hex: 0x0D9488)
                isLiveCounting = true
            case .beforeEnd(_, .reference), .needsEndConfirmation:
                accent = dark ? Color(hex: 0xD97706) : Color(hex: 0xB45309)
                secondaryAccent = dark ? Color(hex: 0x10B981) : Color(hex: 0x15803D)
                isLiveCounting = timer != .needsEndConfirmation
            case .endDue:
                accent = dark ? Color(hex: 0x10B981) : Color(hex: 0x16A34A)
                secondaryAccent = dark ? Color(hex: 0xFBBF24) : Color(hex: 0xD97706)
                isLiveCounting = true
            case .overtime:
                accent = dark ? Color(hex: 0xEA580C) : Color(hex: 0xC2410C)
                secondaryAccent = dark ? Color(hex: 0xFBBF24) : Color(hex: 0xD97706)
                isLiveCounting = true
            case .completed:
                accent = dark ? Color(hex: 0x10B981) : Color(hex: 0x15803D)
                secondaryAccent = dark ? Color(hex: 0xFBBF24) : Color(hex: 0xCA8A04)
                isLiveCounting = false
            case .rest:
                accent = dark ? Color(hex: 0xC084FC) : Color(hex: 0x9333EA)
                secondaryAccent = dark ? Color(hex: 0xF472B6) : Color(hex: 0xBE185D)
                isLiveCounting = false
            case .pending, .disconnected:
                accent = dark ? Color(hex: 0x6EE7B7) : Color(hex: 0x475569)
                secondaryAccent = dark ? Color(hex: 0xA7F3D0) : Color(hex: 0x64748B)
                isLiveCounting = false
            }

        case .springFestival:
            switch timer {
            case .beforeStart:
                accent = Color(hex: 0xFDE68A)
                secondaryAccent = Color(hex: 0xFBBF24)
                isLiveCounting = true
            case .startDue, .flexibleStart:
                accent = Color(hex: 0xFDBA74)
                secondaryAccent = Color(hex: 0xF59E0B)
                isLiveCounting = true
            case .pastFlexibleStart:
                accent = Color(hex: 0xFCA5A5)
                secondaryAccent = Color(hex: 0xF87171)
                isLiveCounting = true
            case .beforeEnd(_, .dingtalk), .beforeEnd(_, .manual):
                accent = Color(hex: 0xFCD34D)
                secondaryAccent = Color(hex: 0xF59E0B)
                isLiveCounting = true
            case .beforeEnd(_, .reference), .needsEndConfirmation:
                accent = Color(hex: 0xFDBA74)
                secondaryAccent = Color(hex: 0xFCD34D)
                isLiveCounting = timer != .needsEndConfirmation
            case .endDue:
                accent = Color(hex: 0x34D399)
                secondaryAccent = Color(hex: 0xFCD34D)
                isLiveCounting = true
            case .overtime:
                accent = Color(hex: 0xFDBA74)
                secondaryAccent = Color(hex: 0xF59E0B)
                isLiveCounting = true
            case .completed:
                accent = Color(hex: 0x34D399)
                secondaryAccent = Color(hex: 0xFCD34D)
                isLiveCounting = false
            case .rest:
                accent = Color(hex: 0xF9A8D4)
                secondaryAccent = Color(hex: 0xFCD34D)
                isLiveCounting = false
            case .pending, .disconnected:
                accent = Color(hex: 0xFDE68A)
                secondaryAccent = Color(hex: 0xF59E0B)
                isLiveCounting = false
            }
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

private struct GlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appSkin) private var skin

    let cornerRadius: CGFloat
    let tint: Color?
    let isHero: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let dark = colorScheme == .dark
        let palette = SkinPalette(skin: skin, colorScheme: colorScheme)

        content
            .background {
                ZStack {
                    shape.fill(palette.cardFill(reduceTransparency: reduceTransparency))
                    if let tint {
                        shape.fill(
                            RadialGradient(
                                colors: [tint.opacity(dark ? 0.09 : 0.065), .clear],
                                center: .topTrailing,
                                startRadius: 8,
                                endRadius: 210
                            )
                        )
                    }
                    if isHero {
                        HeroSkinOverlay(skin: skin, cornerRadius: cornerRadius)
                    }
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: palette.cardBorderColors,
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            }
            .shadow(
                color: palette.cardShadowColor,
                radius: dark ? 10 : 8,
                x: 0,
                y: dark ? 4 : 3
            )
    }
}

extension View {
    func bentoCard(cornerRadius: CGFloat = 16, tint: Color? = nil, isHero: Bool = false) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius, tint: tint, isHero: isHero))
    }
}

struct LivePulseDot: View {
    let color: Color
    var active: Bool = true
    var size: CGFloat = 6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shouldPulse = active && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !shouldPulse)) { timeline in
            let phase = shouldPulse
                ? 0.5 - 0.5 * cos(timeline.date.timeIntervalSinceReferenceDate * (.pi / 1.35))
                : 0.5
            let haloOpacity = shouldPulse ? (0.14 + 0.22 * phase) : 0.24
            let haloDiameter = size * 2 * (shouldPulse ? (0.85 + 0.30 * phase) : 1.0)
            ZStack {
                if active {
                    Circle()
                        .fill(color.opacity(haloOpacity))
                        .frame(width: haloDiameter, height: haloDiameter)
                }
                Circle()
                    .fill(color)
                    .frame(width: size, height: size)
            }
            .frame(width: size * 2, height: size * 2)
        }
        .frame(width: size * 2, height: size * 2)
    }
}

struct TactileActionButtonStyle: ButtonStyle {
    enum Variant {
        case prominent(accent: Color)
        case secondary
        case tinted(Color)
        case destructive
    }

    let variant: Variant
    var compact: Bool = false
    var fullWidth: Bool = false
    var scale: CGFloat = 1.0
    var iconOnly: Bool = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appSkin) private var skin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let cornerRadius: CGFloat = (compact ? 8 : 9) * scale
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let dark = colorScheme == .dark
        let palette = SkinPalette(skin: skin, colorScheme: colorScheme)
        let labelFont: Font = (scale == 1.0 && !iconOnly)
            ? (compact ? Font.caption : Font.callout).weight(.semibold)
            : .system(size: (compact ? 11.5 : 13) * scale, weight: .semibold)

        configuration.label
            .font(labelFont)
            .lineLimit(1)
            .modifier(ButtonSizingModifier(fullWidth: fullWidth))
            .padding(.horizontal, iconOnly ? 0 : (compact ? 9 : 11) * scale)
            .frame(
                width: iconOnly ? (compact ? 26 : 30) * scale : nil,
                height: iconOnly ? (compact ? 24 : 28) * scale : nil
            )
            .frame(minHeight: iconOnly ? nil : (compact ? 24 : 29) * scale)
            .foregroundStyle(foregroundColor(dark: dark, palette: palette))
            .background {
                background(shape: shape, dark: dark, pressed: configuration.isPressed, palette: palette)
            }
            .overlay {
                border(shape: shape, dark: dark, palette: palette)
            }
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.97 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
            .onHover { hovered = $0 }
    }

    private func foregroundColor(dark: Bool, palette: SkinPalette) -> Color {
        guard isEnabled else {
            switch variant {
            case .prominent:
                return palette.prominentForeground.opacity(0.55)
            default:
                return .primary.opacity(0.4)
            }
        }
        switch variant {
        case .prominent:
            return palette.prominentForeground
        case .secondary:
            return .primary
        case let .tinted(color):
            return color
        case .destructive:
            if hovered {
                return skin == .springFestival
                    ? Color(hex: 0xFDE047)
                    : (dark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626))
            }
            return .primary
        }
    }

    @ViewBuilder
    private func background(shape: RoundedRectangle, dark: Bool, pressed: Bool, palette: SkinPalette) -> some View {
        switch variant {
        case let .prominent(accent):
            let base = isEnabled ? accent : accent.opacity(0.45)
            shape.fill(
                LinearGradient(
                    colors: [
                        base.opacity(hovered ? 0.92 : 1.0),
                        base.opacity(hovered ? 0.82 : 0.88),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                if isEnabled {
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(pressed ? 0.08 : palette.prominentSheenOpacity), .clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                }
            }
            .shadow(color: isEnabled ? accent.opacity(dark ? 0.32 : 0.24) : .clear, radius: 5, x: 0, y: 2)
        case .secondary:
            shape.fill(palette.buttonSecondaryFill(hovered: hovered))
        case let .tinted(color):
            let alpha = hovered ? (dark ? 0.24 : 0.16) : (dark ? 0.16 : 0.11)
            shape.fill(color.opacity(isEnabled ? alpha : 0.06))
        case .destructive:
            let tint = skin == .springFestival
                ? Color(hex: 0xFDE047)
                : (dark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626))
            if hovered {
                shape.fill(tint.opacity(dark ? 0.18 : 0.10))
            } else {
                shape.fill(Color.primary.opacity(dark ? 0.06 : 0.04))
            }
        }
    }

    @ViewBuilder
    private func border(shape: RoundedRectangle, dark: Bool, palette: SkinPalette) -> some View {
        switch variant {
        case .prominent:
            shape.strokeBorder(Color.white.opacity(isEnabled ? 0.22 : 0.08), lineWidth: 0.75)
        case .secondary:
            shape.strokeBorder(palette.buttonSecondaryBorder, lineWidth: 0.75)
        case let .tinted(color):
            shape.strokeBorder(color.opacity(isEnabled ? (dark ? 0.35 : 0.25) : 0.12), lineWidth: 0.75)
        case .destructive:
            let tint = skin == .springFestival
                ? Color(hex: 0xFDE047)
                : (dark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626))
            shape.strokeBorder(hovered ? tint.opacity(0.42) : Color.primary.opacity(dark ? 0.14 : 0.10), lineWidth: 0.75)
        }
    }
}

private struct ButtonSizingModifier: ViewModifier {
    let fullWidth: Bool

    func body(content: Content) -> some View {
        if fullWidth {
            content.frame(maxWidth: .infinity)
        } else {
            content.fixedSize()
        }
    }
}

struct DesktopGlassBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let dark = colorScheme == .dark
        let palette = SkinPalette(skin: .standard, colorScheme: colorScheme)

        ZStack {
            if reduceTransparency {
                Rectangle().fill(palette.panelSolidBackground)
            } else {
                Rectangle().fill(
                    dark
                        ? Color(hex: 0x0F1219, opacity: 0.28)
                        : Color(hex: 0xF5F7FB, opacity: 0.48)
                )
            }

            RadialGradient(
                colors: [palette.brandPrimary.opacity(dark ? 0.12 : 0.075), .clear],
                center: .topTrailing,
                startRadius: 24,
                endRadius: 520
            )

            RadialGradient(
                colors: [palette.brandSecondary.opacity(dark ? 0.08 : 0.045), .clear],
                center: .bottomLeading,
                startRadius: 24,
                endRadius: 460
            )
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(palette.topHairline)
                .frame(height: 0.5)
        }
    }
}

struct DesktopPageIcon: View {
    let symbol: String
    var size: CGFloat = 38
    var cornerRadius: CGFloat = 11
    var iconSize: CGFloat = 18

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SkinPalette(skin: .standard, colorScheme: colorScheme)

        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [palette.brandPrimary, palette.brandSecondary],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: palette.brandPrimary.opacity(0.28), radius: max(4, size * 0.16), x: 0, y: 2)
    }
}
