import SwiftUI

/// Searches the local files and the chosen services as the query is typed in the header's search field;
/// Return searches at once.
struct SearchView: View {
    @Environment(AppModel.self) private var model

    private var search: MusicSearch { model.musicSearch }
    private var outcome: (query: String, results: SearchResults)? { search.outcome }

    private var request: MusicSearch.Request {
        MusicSearch.Request(text: model.searchQuery.trimmed, scope: search.scope, submissions: model.searchSubmissions,
                            spotify: model.spotifyUser != nil)
    }

    private var spotifyUnavailable: Bool { search.scope == .spotify && model.spotifyUser == nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Search")
        .task(id: request) { await search.run(request) { await model.search($0, in: $1) } }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Picker("Source", selection: Bindable(search).scope) {
                    ForEach(SearchScope.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
                status
            }
            if let outcome = outcome?.results, !outcome.isEmpty, !outcome.errors.isEmpty {
                ForEach(outcome.errors, id: \.self) { error in
                    Label {
                        Text(error).foregroundStyle(.secondary).lineLimit(2)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    }
                    .font(.callout)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var status: some View {
        if let outcome = outcome?.results, !outcome.isEmpty {
            // A first search shows its progress in the middle; a new one keeps the old results meanwhile.
            if search.searching {
                ProgressView().controlSize(.small)
            } else {
                Text(formatSongCount(outcome.tracks.count)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if spotifyUnavailable {
            ContentUnavailableView {
                Label("Spotify Is Not Connected", systemImage: "person.crop.circle.badge.exclamationmark")
            } description: {
                Text("Sign in to Spotify to search its catalogue. Its tracks play through their YouTube Music match.")
            } actions: {
                Button("Account Settings") { model.open(.accounts) }
            }
        } else if let outcome = outcome?.results, !outcome.isEmpty {
            VStack(spacing: 0) {
                // Smaller when there are both, to leave room for the songs.
                let size: CGFloat = outcome.artists.isEmpty || outcome.playlists.isEmpty ? 88 : 64
                if !outcome.artists.isEmpty {
                    SearchRow(title: "Artists", items: outcome.artists, size: size)
                    Divider()
                }
                if !outcome.playlists.isEmpty {
                    SearchRow(title: "Playlists", items: outcome.playlists, size: size)
                    Divider()
                }
                if !outcome.tracks.isEmpty {
                    TrackTable(tracks: TrackList(tracks: outcome.tracks).ordered(search.order), order: Bindable(search).order)
                } else {
                    Spacer()
                }
            }
        } else if search.searching {
            ProgressView("Searching…")
        } else if let outcome = outcome?.results, !outcome.errors.isEmpty {
            ContentUnavailableView {
                Label("Search Failed", systemImage: "exclamationmark.triangle")
            } description: {
                Text(outcome.errors.joined(separator: "\n"))
            } actions: {
                Button("Try Again") { model.searchSubmissions += 1 }
            }
        } else if let outcome {
            ContentUnavailableView.search(text: outcome.query)
        } else {
            ContentUnavailableView {
                Label("Search Your Music", systemImage: "magnifyingglass")
            } description: {
                Text(model.spotifyUser == nil
                     ? "Find songs in your local files, on YouTube Music and on SoundCloud. Sign in to Spotify in Account Settings to search it too."
                     : "Find songs in your local files, on Spotify, YouTube Music and SoundCloud. Spotify tracks play through their YouTube Music match.")
            }
        }
    }
}

/// The artists or playlists a search found, in a row above the songs: a click opens the page.
private struct SearchRow: View {
    @Environment(AppModel.self) private var model
    let title: String
    let items: [Music]
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(items) { item in
                        SearchCard(item: item, size: size, open: { model.open(model.page(for: item)) },
                                   play: { model.play(model.page(for: item)) })
                    }
                }
                .padding(.horizontal, 16)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 12)
    }
}

private struct SearchCard: View {
    let item: Music
    let size: CGFloat
    let open: () -> Void
    let play: () -> Void
    @State private var hovering = false

    private var round: Bool { item.kind == .artist }

    var body: some View {
        Button(action: open) {
            VStack(spacing: 6) {
                Group {
                    if round {
                        Artwork(url: item.imageURL, size: size, cornerRadius: size / 2)
                    } else {
                        Artwork(url: item.imageURL, size: size).sourceBadge(item.source, artwork: size)
                    }
                }
                .scaleEffect(hovering ? 1.04 : 1)
                Text(item.title).font(.callout).lineLimit(1)
            }
            // A playlist's name is longer than an artist's.
            .frame(width: round ? size + 16 : size + 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .contextMenu {
            if !round { Button("Play", action: play) }
            Button(round ? "Open Artist Page" : "Open Playlist", action: open)
        }
        .help([item.title, round ? "" : item.subtitle].filter { !$0.isEmpty }.joined(separator: " · "))
    }
}
