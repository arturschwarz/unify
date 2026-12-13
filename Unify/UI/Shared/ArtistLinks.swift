import SwiftUI

/// A track's artists, each name a link to that artist's page, then [suffix] as plain text. A name is
/// underlined and brightens under the pointer, and dims while pressed. Links take the colour of the text
/// around them, also on a selected row. The model is handed in, as to `LikeButton`: a table builds its
/// cells where the window's environment objects are not always there.
struct ArtistLinks: View {
    @Environment(\.backgroundProminence) private var prominence
    let model: AppModel
    let music: Music
    var suffix = ""

    var body: some View {
        let names = music.artistNames
        if names.isEmpty {
            Text(music.subtitle + suffix).foregroundStyle(color)
        } else {
            // A narrow space shortens the names; the commas and the suffix stay whole.
            HStack(spacing: 0) {
                ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                    if index > 0 { Text(", ").foregroundStyle(color).layoutPriority(1) }
                    Button(name) { model.openArtist(name, of: music) }
                        .buttonStyle(ArtistLinkStyle(color: color, highlight: highlight))
                        .accessibilityHint("Opens the artist’s page")
                }
                if !suffix.isEmpty { Text(suffix).foregroundStyle(color).layoutPriority(1) }
            }
        }
    }

    private var selected: Bool { prominence == .increased }
    private var color: Color { selected ? (Theme.selectionIsLight ? Theme.onAccent : Theme.onSelection) : .secondary }
    private var highlight: Color { selected ? color : Theme.text }
}

private struct ArtistLinkStyle: ButtonStyle {
    let color: Color
    let highlight: Color

    func makeBody(configuration: Configuration) -> some View {
        LinkLabel(configuration: configuration, color: color, highlight: highlight)
    }

    private struct LinkLabel: View {
        let configuration: ButtonStyleConfiguration
        let color: Color
        let highlight: Color
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(hovering ? highlight : color)
                .underline(hovering)
                .opacity(configuration.isPressed ? 0.5 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                #if os(macOS)
                .pointerStyle(.link)
                #endif
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}
