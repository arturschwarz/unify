import SwiftUI
import UniformTypeIdentifiers

/// The window: its header (window buttons, search, account), the sidebar and page, and a full-width
/// mini player. The large player covers everything under the header when open.
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HSplitView {
                SidebarView(selection: $model.selection)
                    .frame(minWidth: 220, idealWidth: 260, maxWidth: 340, maxHeight: .infinity)
                DetailView(item: model.selection ?? .home)
                    .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
            }
            PlayerBar { model.setNowPlaying(true) }
        }
        .background { VideoLoader() }
        .overlay {
            if model.nowPlayingShown {
                NowPlayingView()
                    .transition(.move(edge: .bottom))
            }
        }
        .toolbar {
            if #available(macOS 26, *) {
                // From macOS 26 toolbar items sit on a shared glass background; these draw their own.
                ToolbarItem(placement: .principal) { HeaderSearchField() }
                    .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .primaryAction) { AccountButton() }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .principal) { HeaderSearchField() }
                ToolbarItem(placement: .primaryAction) { AccountButton() }
            }
        }
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .fileImporter(isPresented: $model.importingPlaylist, allowedContentTypes: [.commaSeparatedText, .plainText],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files): model.importPlaylists(from: files)
            case .failure(let error): model.notice = Notice(title: "Import Failed", message: error.localizedDescription)
            }
        }
        .alert(model.notice?.title ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }),
               presenting: model.notice) { _ in
            Button("OK", role: .cancel) {}
        } message: { notice in
            Text(notice.message)
        }
        .confirmationDialog("Remove “\(model.playlistToRemove?.title ?? "")”?",
                            isPresented: Binding(get: { model.playlistToRemove != nil }, set: { if !$0 { model.playlistToRemove = nil } }),
                            presenting: model.playlistToRemove) { playlist in
            Button("Remove Playlist", role: .destructive) { model.removeLocalPlaylist(playlist.id) }
        } message: { _ in
            Text("It is removed from this Mac. The CSV file it came from is not touched.")
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?

    var body: some View {
        List(selection: $selection) {
            Label("Home", systemImage: "house").tag(SidebarItem.home)
            Label("Search", systemImage: "magnifyingglass").tag(SidebarItem.search)

            if model.spotifyUser != nil {
                Section("Spotify") {
                    row("Liked Songs", item: .spotifyLiked) { SymbolTile(symbol: "heart.fill", colors: [.purple, .blue]) }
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
                    row("Likes", item: .soundCloudLikes) { SymbolTile(symbol: "heart.fill", colors: [.orange, .red]) }
                    playlists(model.soundCloudPlaylists, error: model.libraryErrors[.soundCloud])
                }
            }
            Section("On This Mac") {
                playlists(model.local.all.map(\.music), error: nil)
                Button { model.importingPlaylist = true } label: {
                    SidebarRow(title: "Import Playlist…") {
                        Image(systemName: "square.and.arrow.down").foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Import a CSV file exported from the Android app")
            }
        }
        .listStyle(.sidebar)
        .environment(\.sidebarRowSize, .large)
        // A double-click (the primary action) plays the whole list.
        .contextMenu(forSelectionType: SidebarItem.self) { items in
            if let item = items.first, item.isCollection {
                Button("Play") { model.play(item) }
                Button("Shuffle") { model.play(item, shuffled: true) }
                if case .playlist(let playlist) = item, playlist.source == .local {
                    Divider()
                    Button("Remove Playlist…", role: .destructive) { model.playlistToRemove = playlist }
                }
            }
        } primaryAction: { items in
            if let item = items.first { model.play(item) }
        }
        .overlay(alignment: .bottom) {
            if model.loadingLibraries { ProgressView().controlSize(.small).padding(8) }
        }
    }

    private func row<Icon: View>(_ title: String, item: SidebarItem, @ViewBuilder icon: @escaping () -> Icon) -> some View {
        HStack {
            SidebarRow(title: title, icon: icon)
            if model.startingPlayback == item {
                Spacer(minLength: 4)
                ProgressView().controlSize(.small)
            }
        }
        .tag(item)
    }

    @ViewBuilder
    private func playlists(_ items: [Music], error: String?) -> some View {
        if let error {
            Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(3)
        }
        ForEach(items) { playlist in
            row(playlist.title, item: .playlist(playlist)) { CoverArt(urls: model.cover(for: playlist), size: sidebarArtworkSize) }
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
    var size = sidebarArtworkSize

    var body: some View {
        RoundedRectangle(cornerRadius: Artwork.cornerRadius(for: size))
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay { Image(systemName: symbol).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(.white) }
            .frame(width: size, height: size)
    }
}

struct DetailView: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem

    var body: some View {
        switch item {
        case .home: HomeView()
        case .search: SearchView()
        case .settings: SettingsView()
        case .accounts: AccountsView()
        case .spotifyLiked: collection(title: "Liked Songs", subtitle: "Spotify", cover: [])
        case .soundCloudLikes: collection(title: "Likes", subtitle: "SoundCloud", cover: [])
        case .playlist(let playlist):
            collection(title: playlist.title,
                       subtitle: [playlist.source.label, owner(of: playlist)].filter { !$0.isEmpty }.joined(separator: " · "),
                       cover: model.cover(for: playlist))
        case .artist(let name): collection(title: name, subtitle: "Songs you’ve played by", cover: [])
        }
    }

    /// Each list starts afresh: the one before does not show while this one loads.
    private func collection(title: String, subtitle: String, cover: [URL]) -> some View {
        CollectionView(item: item, title: title, subtitle: subtitle, cover: cover).id(item)
    }

    /// Your own Spotify playlists show your display name rather than your generated username.
    private func owner(of playlist: Music) -> String {
        if playlist.source == .local { return "" }
        guard let owner = playlist.owner else { return playlist.subtitle }
        if let profile = model.spotifyProfile, playlist.source == .spotify, owner == profile.username {
            return profile.displayName ?? owner
        }
        return owner
    }
}

/// A playlist or a list of likes: its header, then its tracks in the chosen order.
struct CollectionView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let item: SidebarItem
    let title: String
    let subtitle: String
    /// The playlist's picture or its known cover; without either, one is built from the tracks shown.
    let cover: [URL]

    @State private var loaded = TrackList()
    @State private var loading = false
    @State private var error: String?

    private var local: Music? {
        if case .playlist(let playlist) = item, playlist.source == .local { return playlist }
        return nil
    }

    private var artist: String? {
        if case .artist(let name) = item { return name }
        return nil
    }

    var body: some View {
        let list = model.cachedList(for: item) ?? loaded
        let tracks = list.ordered(model.order(for: item))
        let context = model.context(for: item)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {
                CoverArt(urls: cover.isEmpty ? playlistCover(from: list.tracks) : cover, size: 120)
                VStack(alignment: .leading, spacing: 6) {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    Text(title).font(.largeTitle.bold()).lineLimit(2)
                    Text(loading ? "Loading…" : formatSongCount(tracks.count)).font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        Button {
                            player.play(tracks, startAt: 0, context: context)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .disabled(tracks.isEmpty)
                        Button {
                            player.play(tracks.shuffled(), startAt: 0, context: context)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .disabled(tracks.isEmpty)
                        actions
                    }
                    .padding(.top, 4)
                }
                Spacer()
            }
            .padding(20)
            if let error {
                Text(error).foregroundStyle(.red).padding(.horizontal, 20).padding(.bottom, 8)
            }
            TrackTable(tracks: tracks, context: context)
        }
        .task { await load(reload: false) }
    }

    @ViewBuilder
    private var actions: some View {
        if let artist {
            // An artist's list is already ranked by plays.
            Button {
                model.searchQuery = artist
                model.open(.search)
            } label: {
                Label("Find More", systemImage: "magnifyingglass")
            }
        } else {
            Menu {
                Picker("Sort", selection: Binding(get: { model.order(for: item) }, set: { model.setOrder($0, for: item) })) {
                    ForEach(TrackOrder.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label(model.order(for: item).label, systemImage: "arrow.up.arrow.down")
            }
            .fixedSize()
            .help("Sort the songs")
            if let local {
                Button(role: .destructive) { model.playlistToRemove = local } label: {
                    Label("Remove", systemImage: "trash")
                }
            } else {
                Button {
                    Task { await load(reload: true) }
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .disabled(loading)
            }
        }
    }

    private func load(reload: Bool) async {
        if !reload, let known = model.cachedList(for: item) {
            loaded = known
            error = nil
            return
        }
        loading = true
        error = nil
        defer { loading = false }
        do {
            loaded = try await model.trackList(for: item, reload: reload)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
