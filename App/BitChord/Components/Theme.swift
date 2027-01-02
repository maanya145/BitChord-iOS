import BitChordCore
import SwiftUI

// Ports ui/theme/Theme.kt. Android shipped SF Pro Display and hand-picked colours to look like
// Apple Music; on iOS the system font and semantic colours are that look already, so the palette
// only names the few values the app draws that iOS has no semantic colour for.

enum AppTheme {
    /// Apple Music's red, kept for the spots that want it whatever the theme (Replay's rank badge).
    static let accentRed = Color(red: 0xFA / 255, green: 0x2D / 255, blue: 0x48 / 255)

    /// Inverted monochrome ink for text/icons rendered over filled `Color.accentColor` pills
    /// (black on white in Dark Mode, white on black in Light Mode, matching Android `onPrimary`).
    static let onAccent = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .black : .white })

    /// System iOS green kept on switch toggles now that global `AccentColor` is monochrome.
    static let switchTint = Color.green

    /// Subtle specular hairline around elevated glass / fallback pills.
    static let glassEdgeColor = Color.primary.opacity(0.10)

    /// Specular rim gradient shared by custom Liquid Glass capsules.
    static let glassRimGradient = LinearGradient(
        colors: [Color.white.opacity(0.32), Color.white.opacity(0.06), Color.white.opacity(0.16)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// The page gutter every shelf and row lines up on (Android's `PAGE_GUTTER`).
    static let gutter: CGFloat = 16
    /// Thumbnail corner shared by rows, the mini player and cards (Android's 8 dp).
    static let artCorner: CGFloat = 8
    /// The floating bars never run wider than this on an iPad or in landscape
    /// (Android's `FLOATING_BAR_MAX_WIDTH`).
    static let floatingBarMaxWidth: CGFloat = 640

    /// Android's default scale: each emphasis step is one softer, and body text stays regular.
    @MainActor
    enum Typeface {
        static func styled(_ base: Font, _ emphasis: Font.Weight) -> Font {
            switch emphasis {
            case .heavy: return base.weight(.bold)
            case .bold: return base.weight(.semibold)
            case .semibold: return base.weight(.medium)
            case .medium: return base.weight(.regular)
            default: return base.weight(emphasis)
            }
        }

        static var display: Font { styled(.system(size: 34), .heavy) }
        static var headlineLarge: Font { styled(.system(size: 30), .heavy) }
        static var headline: Font { styled(.system(size: 22), .bold) }
        static var titleLarge: Font { styled(.system(size: 20), .bold) }
        static var title: Font { styled(.system(size: 16), .semibold) }
        static let body = Font.system(size: 16)
        static let bodySmall = Font.system(size: 14)
        static var label: Font { styled(.system(size: 12), .semibold) }
        static var labelSmall: Font { styled(.system(size: 11), .semibold) }
    }
}

extension ThemeMode {
    /// The colour scheme to force on the window: nil follows the system (Android's
    /// `isSystemInDarkTheme()` under `ThemeMode.SYSTEM`).
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// The UIKit style the same choice maps onto, for windows SwiftUI doesn't own (the sign-in
    /// web view, share sheets).
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Prominent monochrome capsule button ensuring crisp inverted ink regardless of host trait mismatches.
struct MonochromeCapsuleButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 18
    var verticalPadding: CGFloat = 10
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let ink: Color = colorScheme == .dark ? .black : .white
        let fill: Color = colorScheme == .dark ? .white : .black
        return configuration.label
            .foregroundStyle(ink)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.35)
    }
}
