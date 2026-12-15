import SwiftUI

/// Searches the local files and the chosen services as the query is typed in the header's search field;
/// Return searches at once.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var scope: Scope = .all
    @State private var outcome: Outcome?
    @State private var searching = false
    @State private var handledSubmissions = 0
    @State private var searchedScope: Scope = .all
    /// The results as found, or sorted by a column of the table.
    @State private var order = TrackOrder.original

    enum Scope: String, CaseIterable, Identifiable {
        case all = "All", spotify = "Spotify", youtube = "YouTube Music", soundCloud = "SoundCloud", files = "Local Files"
        var id: String { rawValue }
        var sources: Set<MusicSource> {
            switch self {
            case .all: [.file, .spotify, .youtubeMusic, .soundCloud]
            case .spotify: [.spotify]
            case .youtube: [.youtubeMusic]
            case .soundCloud: [.soundCloud]
            case .files: [.file]
            }
        }
    }

    /// What the last finished search found.
    private struct Outcome {
        let query: String
        let tracks: [Music]
        /// The artists found, whose pages open from the row above the songs.
        let artists: [Music]
        let errors: [String]

        var isEmpty: Bool { tracks.isEmpty && artists.isEmpty }
    }

    /// Changing any part starts a new search and cancels the one under way.
    private struct Request: Equatable {
        let text: String
        let scope: Scope
        let submissions: Int
    }

    private var request: Request {
        Request(text: model.searchQuery.trimmed, scope: scope, submissions: model.searchSubmissions)
    }

    private var spotifyUnavailable: Bool { scope == .spotify && model.spotifyUser == nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Search")
        .task(id: request) { await search(request) }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Picker("Source", selection: $scope) {
                    ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
                status
            }
            if let outcome, !outcome.isEmpty, !outcome.errors.isEmpty {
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
        if let outcome, !outcome.isEmpty {
            // A first search shows its progress in the middle; a new one keeps the old results meanwhile.
            if searching {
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
        } else if let outcome, !outcome.isEmpty {
            VStack(spacing: 0) {
                if !outcome.artists.isEmpty {
                    SearchArtistsRow(artists: outcome.artists)
                    Divider()
                }
                if !outcome.tracks.isEmpty {
                    TrackTable(tracks: TrackList(tracks: outcome.tracks).ordered(order), order: $order)
                } else {
                    Spacer()
                }
            }
        } else if searching {
            ProgressView("Searching…")
        } else if let outcome, !outcome.errors.isEmpty {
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

    // MARK: Searching

    private func search(_ request: Request) async {
        guard !request.text.isEmpty, !spotifyUnavailable else {
            outcome = nil
            searching = false
            return
        }
        // Typing waits for a pause; Return or a new scope searches at once.
        let typed = request.submissions == handledSubmissions && request.scope == searchedScope
        if typed {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
        }
        handledSubmissions = request.submissions
        searchedScope = request.scope
        searching = true
        let found = await model.search(request.text, in: request.scope.sources)
        guard !Task.isCancelled else { return }
        outcome = Outcome(query: request.text, tracks: interleave(found.tracks), artists: found.artists, errors: found.errors)
        searching = false
    }

    /// Songs on this Mac first; then the services' results alternate, so each one's best matches come first.
    private func interleave(_ tracks: [Music]) -> [Music] {
        let groups = [MusicSource.youtubeMusic, .spotify, .soundCloud].map { source in tracks.filter { $0.source == source } }
        var merged = tracks.filter(\.isLocalFile)
        for rank in 0..<(groups.map(\.count).max() ?? 0) {
            for group in groups where rank < group.count { merged.append(group[rank]) }
        }
        return merged
    }
}

/// The artists a search found, in a row above the songs: a click opens the artist's page.
private struct SearchArtistsRow: View {
    @Environment(AppModel.self) private var model
    let artists: [Music]

    private static let size: CGFloat = 88

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Artists").font(.headline).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(artists) { artist in
                        ArtistCard(artist: artist, size: Self.size) { model.open(model.page(for: artist)) }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 12)
    }
}

private struct ArtistCard: View {
    let artist: Music
    let size: CGFloat
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(spacing: 6) {
                Artwork(url: artist.imageURL, size: size, cornerRadius: size / 2)
                    .scaleEffect(hovering ? 1.04 : 1)
                Text(artist.title).font(.callout).lineLimit(1)
            }
            .frame(width: size + 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .contextMenu { Button("Open Artist Page", action: open) }
        .help(artist.title)
    }
}
