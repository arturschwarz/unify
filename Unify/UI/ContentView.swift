import SwiftUI

/// The sidebar and page above a full-width mini player; the large player covers both when open.
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            NavigationSplitView {
                SidebarView(selection: $model.selection)
                    .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
            } detail: {
                DetailView(item: model.selection ?? .search)
            }
            .searchable(text: $model.searchQuery, placement: .sidebar, prompt: "Songs and artists")
            .onSubmit(of: .search) {
                model.selection = .search
                model.searchSubmissions += 1
            }
            .onChange(of: model.searchQuery) { _, query in
                if !query.trimmed.isEmpty { model.selection = .search }
            }
            .toolbar {
                if #available(macOS 26, *) {
                    // From macOS 26 toolbar items sit on a shared glass background; the picture stands on its own.
                    ToolbarItem(placement: .primaryAction) { AccountButton() }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .primaryAction) { AccountButton() }
                }
            }
            PlayerBar { model.setNowPlaying(true) }
        }
        // Over the large player only the window buttons stay. SwiftUI's own way to hide the window
        // toolbar takes the whole title bar, window buttons included, so AppKit's toolbar is hidden instead.
        .background(WindowToolbarVisibility(visible: !model.nowPlayingShown))
        .overlay {
            if model.nowPlayingShown {
                NowPlayingView()
                    .transition(.move(edge: .bottom))
            }
        }
    }
}

/// Shows or hides the toolbar and title of the window it is in, leaving the window buttons.
private struct WindowToolbarVisibility: NSViewRepresentable {
    let visible: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        // The view joins its window after this first update.
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.toolbar?.isVisible = visible
            window.titleVisibility = visible ? .visible : .hidden
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?

    var body: some View {
        List(selection: $selection) {
            Label("Search", systemImage: "magnifyingglass").tag(SidebarItem.search)

            if model.spotifyUser != nil {
                Section("Spotify") {
                    SidebarRow(title: "Liked Songs") { SymbolTile(symbol: "heart.fill", colors: [.purple, .blue]) }
                        .tag(SidebarItem.spotifyLiked)
                    playlists(model.spotifyPlaylists, error: model.libraryErrors[.spotify])
                }
            }
            if model.youtubeAccount != nil {
                Section("YouTube Music") {
                    playlists(model.youtubePlaylists, error: model.libraryErrors[.youtubeMusic])
                }
            }
            if model.soundCloudAccount != nil {
                Section("SoundCloud") {
                    SidebarRow(title: "Likes") { SymbolTile(symbol: "heart.fill", colors: [.orange, .red]) }
                        .tag(SidebarItem.soundCloudLikes)
                    playlists(model.soundCloudPlaylists, error: model.libraryErrors[.soundCloud])
                }
            }
        }
        .listStyle(.sidebar)
        .environment(\.sidebarRowSize, .large)
        .overlay(alignment: .bottom) {
            if model.loadingLibraries { ProgressView().controlSize(.small).padding(8) }
        }
    }

    @ViewBuilder
    private func playlists(_ items: [Music], error: String?) -> some View {
        if let error {
            Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(3)
        }
        ForEach(items) { playlist in
            SidebarRow(title: playlist.title) { CoverArt(urls: model.cover(for: playlist), size: sidebarArtworkSize) }
                .tag(SidebarItem.playlist(playlist))
        }
    }
}

/// The toolbar's account button: the Spotify profile picture, or a person when there is none.
/// It opens the Accounts page.
struct AccountButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.selection = .accounts } label: {
            avatar.frame(width: 26, height: 26).clipShape(Circle())
        }
        .buttonStyle(.plain)
        .help(model.spotifyProfile?.displayName.map { "Accounts – \($0)" } ?? "Accounts")
    }

    @ViewBuilder
    private var avatar: some View {
        let picture = model.spotifyUser != nil && model.spotifyProfile?.username == model.spotifyUser
            ? model.spotifyProfile?.imageURL : nil
        let placeholder = Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
        if let picture {
            AsyncImage(url: picture) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                placeholder
            }
        } else {
            placeholder
        }
    }
}

/// The size of a cover in the sidebar.
let sidebarArtworkSize: CGFloat = 32

/// A library row: a cover (or a tile standing in for one) and the title.
struct SidebarRow<Icon: View>: View {
    let title: String
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 10) {
            icon().frame(width: sidebarArtworkSize, height: sidebarArtworkSize)
            Text(title).lineLimit(1)
        }
        .padding(.vertical, 3)
    }
}

/// A symbol on a gradient, sized like a cover, for lists without artwork of their own.
struct SymbolTile: View {
    let symbol: String
    let colors: [Color]

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay { Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white) }
            .frame(width: sidebarArtworkSize, height: sidebarArtworkSize)
    }
}

struct DetailView: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem

    var body: some View {
        switch item {
        case .search: SearchView()
        case .accounts: AccountsView()
        case .spotifyLiked: CollectionView(item: item, title: "Liked Songs", subtitle: "Spotify", cover: [])
        case .soundCloudLikes: CollectionView(item: item, title: "Likes", subtitle: "SoundCloud", cover: [])
        case .playlist(let playlist):
            CollectionView(item: item, title: playlist.title,
                           subtitle: [playlist.source.label, owner(of: playlist)].filter { !$0.isEmpty }.joined(separator: " · "),
                           cover: model.cover(for: playlist))
        }
    }

    /// Your own Spotify playlists show your display name rather than your generated username.
    private func owner(of playlist: Music) -> String {
        guard let owner = playlist.owner else { return playlist.subtitle }
        if let profile = model.spotifyProfile, playlist.source == .spotify, owner == profile.username {
            return profile.displayName ?? owner
        }
        return owner
    }
}

/// A playlist or a list of likes: its header, then its tracks.
struct CollectionView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let item: SidebarItem
    let title: String
    let subtitle: String
    /// The playlist's picture or its known cover; without either, one is built from the tracks shown.
    let cover: [URL]

    @State private var tracks: [Music] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {
                CoverArt(urls: cover.isEmpty ? playlistCover(from: tracks) : cover, size: 120)
                VStack(alignment: .leading, spacing: 6) {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    Text(title).font(.largeTitle.bold()).lineLimit(2)
                    Text(loading ? "Loading…" : formatSongCount(tracks.count)).font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        Button {
                            player.play(tracks, startAt: 0)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .disabled(tracks.isEmpty)
                        Button {
                            player.play(tracks.shuffled(), startAt: 0)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .disabled(tracks.isEmpty)
                        Button {
                            Task { await load(reload: true) }
                        } label: {
                            Label("Reload", systemImage: "arrow.clockwise")
                        }
                        .disabled(loading)
                    }
                    .padding(.top, 4)
                }
                Spacer()
            }
            .padding(20)
            if let error {
                Text(error).foregroundStyle(.red).padding(.horizontal, 20).padding(.bottom, 8)
            }
            TrackTable(tracks: tracks)
        }
        .task(id: item) { await load(reload: false) }
    }

    private func load(reload: Bool) async {
        if !reload, let known = model.cachedTracks(for: item) {
            tracks = known
            error = nil
            return
        }
        tracks = []
        loading = true
        error = nil
        defer { loading = false }
        do {
            tracks = try await model.tracks(for: item, reload: reload)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
