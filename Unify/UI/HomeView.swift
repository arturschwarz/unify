import SwiftUI

/// The start page: what to pick up again, what was played most, new releases and suggestions.
/// Rankings come from the listening history on this Mac, suggestions from YouTube Music.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player

    private static let margin: CGFloat = 24

    var body: some View {
        // The width is read outside the scroll view: read inside it, the fixed-size cards would keep
        // the page wide after the window narrows.
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - 2 * Self.margin)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 32) {
                    header
                    if !model.hasAccount { connectCard }
                    shortcuts
                    library(width: width)
                    releases(width: width)
                    suggestions(width: width)
                    status
                }
                .frame(width: width, alignment: .leading)
                .padding(Self.margin)
            }
        }
        .task { await model.home.refresh() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(HomePicks.greeting(hour: Calendar.current.component(.hour, from: Date())))
                .font(.largeTitle.bold())
            Spacer()
            Button {
                Task { await model.home.refresh(force: true) }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(model.home.loading)
        }
    }

    private var connectCard: some View {
        HStack(spacing: 14) {
            Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 28)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Bring your library along").font(.headline)
                Text("Connect Spotify, YouTube Music or SoundCloud to see your playlists and likes here.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Account Settings") { model.open(.accounts) }
                .buttonStyle(AccentButtonStyle())
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Jump back in

    /// Likes, the playlists played lately, then the rest of the library, as far as eight tiles.
    private var shortcutPages: [SidebarItem] {
        var pages = [SidebarItem]()
        if model.spotifyUser != nil { pages.append(.spotifyLiked) }
        if model.soundCloudAccount != nil { pages.append(.soundCloudLikes) }
        let played = model.history.recentPlaylists(limit: 8).filter(model.canOpen)
        let owned = model.local.all.map(\.music) + model.spotifyPlaylists + model.youtubePlaylists + model.soundCloudPlaylists
        for playlist in played + owned {
            let page = model.page(for: playlist)
            if !pages.contains(page) { pages.append(page) }
            if pages.count >= 8 { break }
        }
        return pages
    }

    @ViewBuilder
    private var shortcuts: some View {
        let pages = shortcutPages
        if !pages.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
                ForEach(pages, id: \.self) { page in
                    ShortcutTile(page: page)
                }
            }
        }
    }

    // MARK: Library and history

    @ViewBuilder
    private func library(width: CGFloat) -> some View {
        shelf("Recently Played", model.history.recentTracks(limit: 18), width: width)
        shelf("Made for You", model.spotifyPlaylists.filter(HomePicks.isSpotifyMix), width: width)
        shelf("Your Top Artists", model.history.topArtists(limit: 18).map { artist in
            Music(id: "history:artist:\(artist.id)", title: artist.name,
                  subtitle: artist.plays == 1 ? "1 play" : "\(artist.plays) plays", kind: .artist, imageURL: artist.imageURL)
        }, width: width)
        shelf("Your Most Played Playlists", model.history.topPlaylists(limit: 18).filter(model.canOpen), width: width)
        let repeated = model.history.topTracks(limit: 18, since: Date(timeIntervalSinceNow: -30 * 86_400), atLeast: 2)
        if repeated.count >= 3 { shelf("On Repeat", repeated, width: width) }
    }

    // MARK: YouTube Music

    @ViewBuilder
    private func releases(width: CGFloat) -> some View {
        if !model.home.releases.isEmpty {
            Text(model.home.releasesArePersonal ? "New Music for You" : "New Music").font(.title.bold()).padding(.bottom, -16)
            ForEach(model.home.releases) { shelf($0.title, $0.items, width: width) }
        }
    }

    @ViewBuilder
    private func suggestions(width: CGFloat) -> some View {
        if !model.home.suggestions.isEmpty {
            Text(model.youtubeAccount == nil ? "Suggestions" : "Suggested for You")
                .font(.title.bold()).padding(.bottom, -16)
            ForEach(model.home.suggestions) { shelf($0.title, $0.items, width: width) }
        }
    }

    @ViewBuilder
    private var status: some View {
        if model.home.loading && model.home.suggestions.isEmpty && model.home.releases.isEmpty {
            ProgressView("Loading suggestions…").frame(maxWidth: .infinity).padding(.top, 24)
        } else if let error = model.home.error {
            HStack {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                Button("Try Again") { Task { await model.home.refresh(force: true) } }
            }
        }
    }

    @ViewBuilder
    private func shelf(_ title: String, _ items: [Music], width: CGFloat) -> some View {
        if !items.isEmpty {
            HomeShelfView(title: title, items: items, width: width, open: { open($0, in: items) }, play: { play($0, in: items) })
        }
    }

    /// A song plays, with the shelf's other songs after it; anything else opens its page.
    private func open(_ item: Music, in shelf: [Music]) {
        if item.kind == .track {
            play(item, in: shelf)
        } else if item.kind == .artist && item.source == .youtubeMusic {
            // Unify has no artist pages: the artist's songs are searched.
            model.searchQuery = item.title
            model.open(.search)
        } else {
            model.open(model.page(for: item))
        }
    }

    private func play(_ item: Music, in shelf: [Music]) {
        if item.kind == .track {
            let tracks = shelf.filter { $0.kind == .track }
            player.play(tracks, startAt: tracks.firstIndex(of: item) ?? 0)
        } else if item.kind == .artist && item.source == .youtubeMusic {
            open(item, in: shelf)
        } else {
            model.play(model.page(for: item))
        }
    }
}

/// What Home picks out of what it is given.
enum HomePicks {
    static func greeting(hour: Int) -> String {
        switch hour {
        case 5..<12: "Good Morning"
        case 12..<18: "Good Afternoon"
        default: "Good Evening"
        }
    }

    /// A playlist Spotify made for this listener (the Android app's `MixesDial.isSpotifyMix`), rather than an
    /// editorial one or the listener's own.
    static func isSpotifyMix(_ playlist: Music) -> Bool {
        guard playlist.owner?.lowercased() == "spotify" else { return false }
        let name = playlist.title.trimmed.lowercased()
        let personal = ["discover weekly", "release radar", "on repeat", "repeat rewind", "daylist", "your top songs", "time capsule"]
        return name.contains("mix") || personal.contains { name.hasPrefix($0) }
    }
}

/// A wide tile for a list to get back to: a click opens it, the round button plays it.
private struct ShortcutTile: View {
    @Environment(AppModel.self) private var model
    let page: SidebarItem
    @State private var hovering = false

    private static let size: CGFloat = 60

    var body: some View {
        Button { model.open(page) } label: {
            HStack(spacing: 12) {
                art
                Text(title).font(.headline).lineLimit(2)
                Spacer(minLength: 44)
            }
            .background(hovering ? Theme.cardHover : Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if model.startingPlayback == page {
                ProgressView().controlSize(.small).padding(.trailing, 18)
            } else if hovering {
                PlayCircle(size: 34, title: title) { model.play(page) }.padding(.trailing, 12)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Play") { model.play(page) }
            Button("Shuffle") { model.play(page, shuffled: true) }
        }
    }

    private var title: String {
        switch page {
        case .spotifyLiked: "Liked Songs"
        case .soundCloudLikes: "SoundCloud Likes"
        case .localFolder(let id): LocalFiles.shared.name(of: id)
        case .playlist(let playlist): playlist.title
        case .artist(let name): name
        case .home, .search, .settings, .accounts: ""
        }
    }

    private var art: some View {
        artwork.sourceBadge(model.context(for: page)?.source, artwork: Self.size)
    }

    @ViewBuilder
    private var artwork: some View {
        switch page {
        case .spotifyLiked: SymbolTile(symbol: "heart.fill", colors: [.purple, .blue], size: Self.size)
        case .soundCloudLikes: SymbolTile(symbol: "heart.fill", colors: [.orange, .red], size: Self.size)
        case .localFolder(let id): SymbolTile.localFolder(id, size: Self.size)
        case .playlist(let playlist): CoverArt(urls: model.cover(for: playlist), size: Self.size)
        default: Artwork(url: nil, size: Self.size)
        }
    }
}

private struct PlayCircle: View {
    let size: CGFloat
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "play.fill")
        }
        .buttonStyle(AccentCircleButtonStyle(size: size))
        .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
        .help("Play \(title)")
        .accessibilityLabel("Play \(title)")
    }
}

/// A titled row of covers, as many as fit the width; "Show All" unfolds the rest.
private struct HomeShelfView: View {
    let title: String
    let items: [Music]
    let width: CGFloat
    let open: (Music) -> Void
    let play: (Music) -> Void
    @State private var expanded = false

    private static let minimumCard: CGFloat = 140
    private static let spacing: CGFloat = 18

    var body: some View {
        let columns = max(2, Int((width + Self.spacing) / (Self.minimumCard + Self.spacing)))
        let size = max(100, (width - CGFloat(columns - 1) * Self.spacing) / CGFloat(columns))
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title2.bold()).lineLimit(1)
                Spacer()
                if items.count > columns {
                    Button(expanded ? "Show Less" : "Show All") { expanded.toggle() }
                        .buttonStyle(.borderless)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(size), spacing: Self.spacing, alignment: .top), count: columns),
                      alignment: .leading, spacing: 20) {
                ForEach(expanded ? items : Array(items.prefix(columns))) { item in
                    HomeCard(item: item, size: size, open: { open(item) }, play: { play(item) })
                }
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

private struct HomeCard: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let item: Music
    let size: CGFloat
    let open: () -> Void
    let play: () -> Void
    @State private var hovering = false

    private var round: Bool { item.kind == .artist }

    var body: some View {
        Button(action: open) {
            VStack(alignment: round ? .center : .leading, spacing: 6) {
                Group {
                    if round {
                        Artwork(url: item.imageURL, size: size, cornerRadius: size / 2)
                    } else {
                        // Songs, albums and playlists show where they come from; artists do not.
                        CoverArt(urls: model.cover(for: item), size: size).sourceBadge(item.source, artwork: size)
                    }
                }
                Text(item.title).lineLimit(1)
                Text(item.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: size, alignment: round ? .center : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            if hovering {
                PlayCircle(size: 38, title: item.title, action: play)
                    .offset(x: size - 46, y: size - 46)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            if item.kind == .track {
                Button("Play", action: play)
                Button("Add to Queue") { player.addToQueue([item]) }
                Divider()
                Button("Add to Playlist…") { model.addingToPlaylist = PlaylistAddition(tracks: [item]) }
            }
        }
        .help(item.title)
    }
}
