import SwiftUI

/// A page pushed on a tab's stack.
struct PageScreen: View {
    let item: SidebarItem

    var body: some View {
        switch item {
        case .settings: SettingsScreen()
        case .accounts: AccountsScreen()
        case .artist(let artist): ArtistScreen(artist: artist).id(item)
        case .home, .search: EmptyView()
        case .spotifyLiked, .soundCloudLikes, .localFolder, .playlist: CollectionScreen(item: item).id(item)
        }
    }
}

/// A list's picture: its cover, or a tile standing in for one.
struct PageArt: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem
    let size: CGFloat
    /// Covers from the list's tracks, for a playlist without a picture of its own.
    var fallback: [URL] = []

    var body: some View {
        switch item {
        case .spotifyLiked: SymbolTile(symbol: "heart.fill", colors: [.purple, .blue], size: size)
        case .soundCloudLikes: SymbolTile(symbol: "heart.fill", colors: [.orange, .red], size: size)
        case .localFolder(let id): SymbolTile.localFolder(id, size: size)
        case .playlist(let playlist):
            let cover = model.cover(for: playlist)
            CoverArt(urls: cover.isEmpty ? fallback : cover, size: size)
        default: Artwork(url: nil, size: size)
        }
    }
}

/// A list in the library and on Home: its picture, name and a line under it.
struct PageRow: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem
    var detail: String?

    var body: some View {
        HStack(spacing: 12) {
            PageArt(item: item, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title(of: item)).lineLimit(1)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let key = model.cacheKey(item) { DownloadMark(key: key) }
        }
        .padding(.vertical, 2)
    }
}
