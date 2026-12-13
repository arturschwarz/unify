import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Unify's colours ("Acid Lime"): #131313 and #F5F5F5 as ground and text (swapped between dark and
/// light), the lime #E3FF77 as the accent and the deeper lime #A8CC45 for pressed lime controls and
/// the end of lime gradients. Each colour follows the appearance of the view it is drawn in.
enum Theme {
    static let background = adaptive(light: 0xF5F5F5, dark: 0x131313)
    static let text = adaptive(light: 0x131313, dark: 0xF5F5F5)
    /// The lime as a fill, always with dark text or symbols on it.
    static let accent = Color(rgb: 0xE3FF77)
    static let accentDeep = Color(rgb: 0xA8CC45)
    /// The lime as text and symbols on the ground. Lime cannot be read on the light ground, so there
    /// it is an olive of the same hue, dark enough for text (4.5:1).
    static let ink = adaptive(light: 0x5A7A0A, dark: 0xE3FF77)

    /// Text and symbols on the lime: off-white on lime cannot be read.
    static let onAccent = Color(rgb: 0x131313)
    /// Text on a dark selection, in either appearance.
    static let onSelection = Color(rgb: 0xF5F5F5)
    /// Raised areas along the edges of the window: the sidebar and the mini player.
    static let raised = adaptive(light: 0xEBEBEB, dark: 0x1A1A1A)
    /// Cards and fields on the ground, and the same under the pointer.
    static let card = text.opacity(0.06)
    static let cardHover = text.opacity(0.1)

    /// Whether selected rows are drawn light. Selections take the system's accent: the theme's lime
    /// only when the accent is set to Multicolor, otherwise the colour chosen there, such as Graphite.
    static var selectionIsLight: Bool {
        #if os(macOS)
        var luminance = 0.0
        NSApplication.shared.effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let color = NSColor.selectedContentBackgroundColor.usingColorSpace(.sRGB) else { return }
            luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
        }
        return luminance > 0.5
        #else
        // The iPhone has no selected rows: a row is highlighted only while it is pressed.
        return false
        #endif
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(rgb: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        })
        #else
        Color(uiColor: UIColor { traits in UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light) })
        #endif
    }
}

/// Whether the app is light or dark: as the system is set, or always one of them.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: Self { self }

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// The choice saved in Settings, System when there is none.
    static var saved: AppearanceMode {
        UserDefaults.standard.string(forKey: Preferences.appearance).flatMap(AppearanceMode.init) ?? .system
    }

    /// Gives every window this appearance, menus, alerts and open panels included.
    @MainActor
    func apply() {
        #if os(macOS)
        NSApplication.shared.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        #else
        let style: UIUserInterfaceStyle = switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] { window.overrideUserInterfaceStyle = style }
        }
        #endif
    }
}

extension Color {
    /// A colour from its sRGB hex value, as 0xRRGGBB.
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }
}

#if os(macOS)
extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
#else
extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
#endif

extension View {
    /// The theme for a window's content: its ground, text and accent. Light or dark comes from the
    /// app's appearance (`AppearanceMode`).
    func unifyTheme() -> some View {
        #if os(macOS)
        tint(Theme.ink)
            .foregroundStyle(Theme.text)
            .containerBackground(Theme.background, for: .window)
        #else
        tint(Theme.ink)
        #endif
    }

    /// Text in a list or table row: dark on a light selection such as the lime, light on a dark one,
    /// the theme's text when not selected.
    func rowForeground() -> some View { modifier(RowForeground()) }
}

private struct RowForeground: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence

    func body(content: Content) -> some View {
        content.foregroundStyle(prominence == .increased
            ? (Theme.selectionIsLight ? Theme.onAccent : Theme.onSelection)
            : Theme.text)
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

/// A symbol in a lime circle, dark on the lime, deeper lime and a little smaller while pressed.
struct AccentCircleButtonStyle: ButtonStyle {
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        AccentCircle(configuration: configuration, size: size)
    }

    private struct AccentCircle: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(Theme.onAccent)
                .frame(width: size, height: size)
                .background(configuration.isPressed ? Theme.accentDeep : Theme.accent, in: Circle())
                .contentShape(Circle())
                .opacity(isEnabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// A symbol in a circle that tints under the pointer and deepens while pressed. A filled one keeps a
/// faint circle at rest and its symbol at full strength; otherwise the symbol is grey until pointed at.
struct CircleIconButtonStyle: ButtonStyle {
    var size: CGFloat = 32
    var filled = false

    func makeBody(configuration: Configuration) -> some View {
        CircleIcon(configuration: configuration, size: size, filled: filled)
    }

    private struct CircleIcon: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let filled: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            let active = hovered && isEnabled
            configuration.label
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(filled || active || configuration.isPressed ? Theme.text : Theme.text.opacity(0.6))
                .frame(width: size, height: size)
                .background(Circle().fill(Theme.text.opacity(configuration.isPressed ? 0.16 : active ? 0.1 : filled ? 0.06 : 0)))
                .contentShape(Circle())
                .opacity(isEnabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// A search field as the app draws it, in the header and on a list's page: a magnifier, the text and a
/// clear button, in a capsule of the card colour, outlined in the theme's ink while it has the focus.
struct SearchField: View {
    let prompt: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var width: CGFloat
    var height: CGFloat
    /// The clear button's name, and whether it shows with nothing typed (where it closes the field).
    var clearLabel = "Clear"
    var clearsWhenEmpty = false
    var onClear: () -> Void
    var onSubmit: () -> Void = {}
    var onExit: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused(focus)
                .onSubmit(onSubmit)
                #if os(macOS)
                .onExitCommand(perform: onExit)
                #endif
            if clearsWhenEmpty || !text.isEmpty {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(clearLabel)
                .accessibilityLabel(clearLabel)
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(width: width, height: height)
        .background(Capsule().fill(Theme.card))
        .overlay(Capsule().strokeBorder(focus.wrappedValue ? Theme.ink.opacity(0.7) : .clear, lineWidth: 1))
    }
}
