import SwiftUI

/// An artist's page: from Spotify where it knows them (picture, monthly listeners, popular songs and
/// releases), then the songs heard by them. Without Spotify, or for an artist it does not know, the
/// songs heard by them alone.
struct ArtistScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let artist: ArtistRef

    @State private var page: SpotifyArtistPage?
    @State private var loading = true
    @State private var showsAllPopular = false

    var body: some View {
        let played = model.history.tracks(by: artist.name)
        List {
            header(played: played)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
                .listRowSeparator(.hidden)
            if let page, !page.popular.isEmpty {
                Section("Popular") {
                    songs(page.popular, shown: showsAllPopular ? page.popular.count : 5)
                    if page.popular.count > 5 {
                        Button(showsAllPopular ? "Show Less" : "Show More") { showsAllPopular.toggle() }
                            .foregroundStyle(Theme.ink)
                    }
                }
            }
            if let page {
                shelf("Popular Releases", page.popularReleases)
                shelf("Albums", page.albums)
                shelf("Singles and EPs", page.singles)
            }
            if !played.isEmpty {
                Section("Songs You’ve Played") {
                    songs(played, shown: played.count)
                }
            }
            if page == nil, played.isEmpty, !loading {
                ContentUnavailableView("No Songs Yet", systemImage: "music.microphone",
                                       description: Text("Songs you play by \(artist.name) show up here."))
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .navigationTitle(page?.artist.title ?? artist.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Find More", systemImage: "magnifyingglass") {
                    model.searchQuery = artist.name
                    model.open(.search)
                }
            }
        }
        .overlay { if loading, page == nil, model.spotifyUser != nil { ProgressView() } }
        .task(id: artist) { await load() }
    }

    private func header(played: [Music]) -> some View {
        let songs = page.map { $0.popular.isEmpty ? played : $0.popular } ?? played
        return VStack(spacing: 12) {
            Artwork(url: page?.artist.imageURL ?? played.first?.imageURL, size: 180, cornerRadius: 90)
                .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
            Text(page?.artist.title ?? artist.name).font(.title.bold()).multilineTextAlignment(.center)
            if let listeners = page?.monthlyListeners {
                Text("\(listeners.formatted()) monthly listeners").font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: 18) {
                Spacer()
                Button {
                    player.play(songs, startAt: 0, shuffled: true)
                } label: {
                    Image(systemName: "shuffle")
                }
                .buttonStyle(CircleIconButtonStyle(size: 44, filled: true))
                .disabled(songs.isEmpty)
                .accessibilityLabel("Shuffle")
                Button {
                    player.play(songs, startAt: 0)
                } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(AccentCircleButtonStyle(size: 56))
                .disabled(songs.isEmpty)
                .accessibilityLabel("Play")
            }
            .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity)
    }

    private func songs(_ list: [Music], shown: Int) -> some View {
        ForEach(Array(list.prefix(shown).enumerated()), id: \.offset) { index, music in
            TrackRow(music: music)
                .onTapGesture { player.play(list, startAt: index) }
                .trackSwipeActions(music)
        }
    }

    /// A release opens its page.
    @ViewBuilder
    private func shelf(_ title: String, _ releases: [Music]) -> some View {
        if !releases.isEmpty {
            Shelf(title: title, items: releases)
                .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0))
                .listRowSeparator(.hidden)
        }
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
}
