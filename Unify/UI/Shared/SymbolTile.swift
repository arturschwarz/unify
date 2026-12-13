import SwiftUI

/// The size of a cover in the sidebar.
let sidebarArtworkSize: CGFloat = 32

/// A symbol on a gradient, sized like a cover, for lists without artwork of their own.
extension SymbolTile {
    /// A Local Audio Files folder: a folder for one added from this Mac, a note for Added Files, on the
    /// theme's lime.
    static func localFolder(_ id: String, size: CGFloat = sidebarArtworkSize) -> SymbolTile {
        SymbolTile(symbol: id == LocalFileIDs.addedFiles ? "music.note" : "folder.fill", colors: [Theme.accent, Theme.accentDeep],
                   size: size, glyph: Theme.onAccent)
    }
}

struct SymbolTile: View {
    let symbol: String
    let colors: [Color]
    var size = sidebarArtworkSize
    /// The symbol's colour: white on the services' colours, dark on the theme's lime.
    var glyph = Color.white

    var body: some View {
        RoundedRectangle(cornerRadius: Artwork.cornerRadius(for: size))
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay { Image(systemName: symbol).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(glyph) }
            .frame(width: size, height: size)
    }
}
