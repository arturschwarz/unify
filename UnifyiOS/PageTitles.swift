import Foundation

extension AppModel {
    /// A list's name, as the library lists it.
    func title(of page: SidebarItem) -> String {
        switch page {
        case .spotifyLiked: "Liked Songs"
        case .soundCloudLikes: "SoundCloud Likes"
        case .localFolder(let id): LocalFiles.shared.name(of: id)
        // A local playlist's name can change while its page is open.
        case .playlist(let playlist): local.playlist(playlist.id)?.name ?? playlist.title
        case .artist(let artist): artist.name
        case .home: "Home"
        case .search: "Search"
        case .settings: "Settings"
        case .accounts: "Accounts"
        }
    }

    /// Where a list comes from and whose it is.
    func subtitle(of page: SidebarItem) -> String {
        switch page {
        case .spotifyLiked: "Spotify"
        case .soundCloudLikes: "SoundCloud"
        case .localFolder(let id): id == LocalFileIDs.addedFiles ? "On This iPhone" : "Folder on This iPhone"
        case .playlist(let playlist): [playlist.source.label, owner(of: playlist)].filter { !$0.isEmpty }.joined(separator: " · ")
        case .artist: "Songs you’ve played by"
        case .home, .search, .settings, .accounts: ""
        }
    }

    /// Your own Spotify playlists show your display name rather than your generated username.
    private func owner(of playlist: Music) -> String {
        if playlist.source == .local { return "" }
        guard let owner = playlist.owner else { return playlist.subtitle }
        if let profile = spotifyProfile, playlist.source == .spotify, owner == profile.username {
            return profile.displayName ?? owner
        }
        return owner
    }
}
