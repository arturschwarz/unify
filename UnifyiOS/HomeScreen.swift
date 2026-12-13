import SwiftUI

/// The start page: lists to get back to, what was played most, new releases and suggestions.
struct HomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if !model.hasAccount { connectCard }
                shortcuts
                library
                releases
                suggestions
                status
            }
            .padding(.vertical, 12)
        }
        .navigationTitle(HomePicks.greeting(hour: Calendar.current.component(.hour, from: Date())))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: SidebarItem.settings) {
                    AccountAvatar(size: 30)
                }
                .accessibilityLabel("Settings")
            }
        }
        .refreshable { await model.home.refresh(force: true) }
        .task { await model.home.refresh() }
    }

    private var connectCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Bring your library along", systemImage: "person.crop.circle.badge.plus")
                .font(.headline)
            Text("Sign in to Spotify, YouTube Music or SoundCloud to see your playlists and likes here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Sign In") { model.open(.accounts) }
                .buttonStyle(AccentButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
    }

    // MARK: Jump back in

    @ViewBuilder
    private var shortcuts: some View {
        let pages = model.shortcutPages()
        if !pages.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(pages, id: \.self) { page in
                    NavigationLink(value: page) {
                        HStack(spacing: 10) {
                            PageArt(item: page, size: 52)
                            Text(model.title(of: page))
                                .font(.footnote.weight(.semibold))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            if model.startingPlayback == page { ProgressView().padding(.trailing, 8) }
                        }
                        .background(Theme.card)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Play", systemImage: "play.fill") { model.play(page) }
                        Button("Shuffle", systemImage: "shuffle") { model.play(page, shuffled: true) }
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    // MARK: Library and history

    @ViewBuilder
    private var library: some View {
        shelf("Recently Played", model.history.recentTracks(limit: 18))
        shelf("Made for You", model.spotifyPlaylists.filter(HomePicks.isSpotifyMix))
        shelf("Your Top Artists", model.history.topArtists(limit: 18).map { artist in
            Music(id: "history:artist:\(artist.id)", title: artist.name,
                  subtitle: artist.plays == 1 ? "1 play" : "\(artist.plays) plays", kind: .artist, imageURL: artist.imageURL)
        })
        shelf("Your Most Played Playlists", model.history.topPlaylists(limit: 18).filter(model.canOpen))
        let repeated = model.history.topTracks(limit: 18, since: Date(timeIntervalSinceNow: -30 * 86_400), atLeast: 2)
        if repeated.count >= 3 { shelf("On Repeat", repeated) }
    }

    // MARK: YouTube Music

    @ViewBuilder
    private var releases: some View {
        if !model.home.releases.isEmpty {
            sectionTitle(model.home.releasesArePersonal ? "New Music for You" : "New Music")
            ForEach(model.home.releases) { shelf($0.title, $0.items) }
        }
    }

    @ViewBuilder
    private var suggestions: some View {
        if !model.home.suggestions.isEmpty {
            sectionTitle(model.youtubeAccount == nil ? "Suggestions" : "Suggested for You")
            ForEach(model.home.suggestions) { shelf($0.title, $0.items) }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.title.bold()).padding(.horizontal).padding(.bottom, -14)
    }

    @ViewBuilder
    private var status: some View {
        if model.home.loading && model.home.suggestions.isEmpty && model.home.releases.isEmpty {
            ProgressView("Loading suggestions…").frame(maxWidth: .infinity).padding(.top, 24)
        } else if let error = model.home.error {
            VStack(alignment: .leading, spacing: 8) {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                Button("Try Again") { Task { await model.home.refresh(force: true) } }
            }
            .padding(.horizontal)
        }
    }

    @ViewBuilder
    private func shelf(_ title: String, _ items: [Music]) -> some View {
        if !items.isEmpty {
            Shelf(title: title, items: items)
        }
    }
}

/// A titled row of covers that scrolls sideways. A song plays, with the shelf's other songs after
/// it; anything else opens its page.
struct Shelf: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let title: String
    let items: [Music]
    var size: CGFloat = 140

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.bold()).lineLimit(1).padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        card(item)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private func card(_ item: Music) -> some View {
        let round = item.kind == .artist
        return Button { open(item) } label: {
            VStack(alignment: round ? .center : .leading, spacing: 5) {
                if round {
                    Artwork(url: item.imageURL, size: size, cornerRadius: size / 2)
                } else {
                    // Songs, albums and playlists show where they come from; artists do not.
                    CoverArt(urls: model.cover(for: item), size: size).sourceBadge(item.source, artwork: size)
                }
                Text(item.title).font(.footnote.weight(.medium)).lineLimit(1)
                Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: size, alignment: round ? .center : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if item.kind == .track {
                Button("Play", systemImage: "play.fill") { play(item) }
                TrackMenuItems(music: item)
            } else {
                Button("Play", systemImage: "play.fill") { play(item) }
                Button("Shuffle", systemImage: "shuffle") { model.play(model.page(for: item), shuffled: true) }
            }
        }
    }

    private func open(_ item: Music) {
        if item.kind == .track {
            play(item)
        } else {
            model.open(model.page(for: item))
        }
    }

    private func play(_ item: Music) {
        if item.kind == .track {
            let tracks = items.filter { $0.kind == .track }
            player.play(tracks, startAt: tracks.firstIndex(of: item) ?? 0)
        } else if item.kind == .artist && item.source == .youtubeMusic {
            // Their page has the songs to play: the history may have none of theirs.
            open(item)
        } else {
            model.play(model.page(for: item))
        }
    }
}

/// The signed-in Spotify profile's picture, or a person symbol.
struct AccountAvatar: View {
    @Environment(AppModel.self) private var model
    let size: CGFloat

    var body: some View {
        let profile = model.spotifyProfile?.username == model.spotifyUser ? model.spotifyProfile : nil
        let photo = profile?.imageURL ?? model.youtubeAccount?.photoURL ?? model.soundCloudAccount?.photoURL
        Group {
            if let photo {
                AsyncImage(url: photo) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                }
            } else {
                Image(systemName: "gearshape.fill").resizable().scaledToFit().padding(size * 0.18).foregroundStyle(Theme.ink)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}
