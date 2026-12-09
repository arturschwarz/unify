import AppKit
import SwiftUI

/// Unify's colours ("Acid Lime"): a near-black ground, off-white text and a lime accent, with a deeper
/// lime for pressed lime controls and the end of lime gradients. The app is always dark.
enum Theme {
    static let background = Color(rgb: 0x131313)
    static let text = Color(rgb: 0xF5F5F5)
    static let accent = Color(rgb: 0xE3FF77)
    static let accentDeep = Color(rgb: 0xA8CC45)

    /// Text and symbols on the lime accent: off-white on lime cannot be read.
    static let onAccent = background
    /// Raised areas along the edges of the window: the sidebar and the mini player.
    static let raised = Color(rgb: 0x1A1A1A)
    /// Cards and fields on the ground, and the same under the pointer.
    static let card = text.opacity(0.06)
    static let cardHover = text.opacity(0.1)

    static let nsBackground = NSColor(rgb: 0x131313)

    /// Whether selected rows are drawn light. Selections take the system's accent: the theme's lime
    /// only when the accent is set to Multicolor, otherwise the colour chosen there, such as Graphite.
    static var selectionIsLight: Bool {
        guard let color = NSColor.selectedContentBackgroundColor.usingColorSpace(.sRGB) else { return false }
        let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
        return luminance > 0.5
    }
}

extension Color {
    /// A colour from its sRGB hex value, as 0xRRGGBB.
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }
}

extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

extension View {
    /// The theme for a window's content: dark, with the theme's text and accent.
    func unifyTheme() -> some View {
        preferredColorScheme(.dark)
            .tint(Theme.accent)
            .foregroundStyle(Theme.text)
            .containerBackground(Theme.background, for: .window)
    }

    /// Text in a list or table row: dark on a light selection such as the lime, the theme's text otherwise.
    func rowForeground() -> some View { modifier(RowForeground()) }
}

private struct RowForeground: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence

    func body(content: Content) -> some View {
        content.foregroundStyle(prominence == .increased && Theme.selectionIsLight ? Theme.onAccent : Theme.text)
    }
}

/// A lime capsule with dark text, deeper lime while pressed: the main action of a page.
struct AccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AccentButton(configuration: configuration)
    }

    private struct AccentButton: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(configuration.isPressed ? Theme.accentDeep : Theme.accent, in: Capsule())
                .opacity(isEnabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}
