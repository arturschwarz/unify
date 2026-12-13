import SwiftUI

/// An artist's page: from Spotify where it knows them (picture, monthly listeners, popular songs and
/// releases), then the songs heard by them. Without Spotify, or for an artist it does not know, the
/// songs heard by them alone.
struct ArtistView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let artist: ArtistRef

    @State private var page: SpotifyArtistPage?
    @State private var loading = true

    private static let margin: CGFloat = 28

    var body: some View {
        Group {
            if let page {
                content(page)
            } else if loading, model.spotifyUser != nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CollectionView(item: .artist(artist), title: artist.name, subtitle: "Songs you’ve played by", cover: [])
            }
        }
        .task(id: artist) { await load() }
    }

    private func load() async {
        defer { loading = false }
        guard model.spotifyUser != nil else { return }
        do {
            var uri = artist.spotifyID
            if uri == nil { uri = try await SpotifyCatalog.shared.artistURI(named: artist.name, onTrack: artist.track) }
            guard let uri else { return }
            page = try await SpotifyCatalog.shared.artistPage(uri)
        } catch {
            // The songs heard by them still show.
        }
    }

    // MARK: Page

    private func content(_ page: SpotifyArtistPage) -> some View {
        let played = model.history.tracks(by: artist.name)
        // The width is read outside the scroll view, as on Home.
        return GeometryReader { geometry in
            let width = max(0, geometry.size.width - 2 * Self.margin)
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    header(page)
                    if !page.popular.isEmpty {
                        SongSection(title: "Popular", songs: page.popular, shown: 5)
                    }
                    shelf("Popular Releases", page.popularReleases, width: width)
                    shelf("Albums", page.albums, width: width)
                    shelf("Singles and EPs", page.singles, width: width)
                    if !played.isEmpty {
                        SongSection(title: "Songs You’ve Played", songs: played, shown: 5)
                    }
                }
                .frame(width: width, alignment: .leading)
                .padding(Self.margin)
            }
        }
    }

    private func header(_ page: SpotifyArtistPage) -> some View {
        let songs = page.popular.isEmpty ? model.history.tracks(by: artist.name) : page.popular
        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom, spacing: 20) {
                Artwork(url: page.artist.imageURL, size: 160, cornerRadius: 80)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Spotify · Artist").font(.subheadline).foregroundStyle(.secondary)
                    Text(page.artist.title).font(.largeTitle.bold()).lineLimit(2)
                    if let listeners = page.monthlyListeners {
                        Text("\(listeners.formatted()) monthly listeners").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 14) {
                Button {
                    player.play(songs, startAt: 0)
                } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(AccentCircleButtonStyle(size: 52))
                .disabled(songs.isEmpty)
                .help("Play")
                .accessibilityLabel("Play")
                Button {
                    player.play(songs, startAt: 0, shuffled: true)
                } label: {
                    Image(systemName: "shuffle")
                }
                .buttonStyle(CircleIconButtonStyle(size: 44, filled: true))
                .disabled(songs.isEmpty)
                .help("Shuffle")
                .accessibilityLabel("Shuffle")
            }
        }
    }

    /// A release opens its page; its play button plays it.
    @ViewBuilder
    private func shelf(_ title: String, _ releases: [Music], width: CGFloat) -> some View {
        if !releases.isEmpty {
            HomeShelfView(title: title, items: releases, width: width,
                          open: { model.open(model.page(for: $0)) },
                          play: { model.play(model.page(for: $0)) })
        }
    }
}

/// A list of songs on the artist's page: the first [shown], and all of them on request. A double-click
/// plays from that song, with the rest of the list after it.
private struct SongSection: View {
    let title: String
    let songs: [Music]
    let shown: Int
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.bold())
            LazyVStack(spacing: 2) {
                ForEach(Array((expanded ? songs : Array(songs.prefix(shown))).enumerated()), id: \.offset) { index, song in
                    ArtistSongRow(number: index + 1, music: song, list: songs, index: index)
                }
            }
            if songs.count > shown {
                Button(expanded ? "Show Less" : "Show More") { expanded.toggle() }
                    .buttonStyle(.borderless)
                    .padding(.leading, 8)
            }
        }
    }
}

private struct ArtistSongRow: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let number: Int
    let music: Music
    let list: [Music]
    let index: Int
    @State private var hovering = false

    var body: some View {
        let current = player.current == music
        HStack(spacing: 12) {
            Group {
                if current {
                    Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(Theme.ink)
                } else {
                    Text("\(number)").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .frame(width: 24, alignment: .trailing)
            Artwork(url: music.imageURL, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(music.title).lineLimit(1).fontWeight(current ? .semibold : .regular)
                ArtistLinks(model: model, music: music).font(.callout).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(music.album).foregroundStyle(.secondary).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            LikeButton(model: model, music: music)
            Text(music.duration).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(hovering ? AnyShapeStyle(Theme.card) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: play)
        .contextMenu {
            Button("Play", action: play)
            Button("Add to Queue") { player.addToQueue([music]) }
            Divider()
            Button("Add to Playlist…") { model.addingToPlaylist = PlaylistAddition(tracks: [music]) }
        }
        .help("Double-click to play \(music.title)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Play", play)
    }

    private func play() { player.play(list, startAt: index) }
}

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
                .pointerStyle(.link)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}
