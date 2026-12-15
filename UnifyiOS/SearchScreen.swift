import SwiftUI

/// Searches the files on this iPhone and the chosen services as the query is typed. Choosing the
/// Search tab puts the cursor in the search field with the keyboard up.
struct SearchScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var scope: Scope = .all
    @State private var outcome: Outcome?
    @State private var searching = false
    @State private var handledSubmissions = 0
    @State private var searchedScope: Scope = .all
    /// Changes each time the Search tab is chosen.
    var activation = 0
    /// The last activation that focused the field: returning from a page opened here does not.
    @State private var handledActivation = 0
    @FocusState private var fieldFocused: Bool

    enum Scope: String, CaseIterable, Identifiable {
        case all = "All", spotify = "Spotify", youtube = "YouTube", soundCloud = "SoundCloud", files = "Files"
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
        @Bindable var model = model
        content
            .navigationTitle("Search")
            .searchable(text: $model.searchQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists or albums")
            .searchScopes($scope, activation: .onSearchPresentation) {
                ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
            }
            .searchFocused($fieldFocused)
            .onSubmit(of: .search) { model.searchSubmissions += 1 }
            .task(id: activation) {
                guard activation != handledActivation else { return }
                handledActivation = activation
                fieldFocused = true
            }
            .task(id: request) { await search(request) }
    }

    @ViewBuilder
    private var content: some View {
        if spotifyUnavailable {
            ContentUnavailableView {
                Label("Spotify Is Not Connected", systemImage: "person.crop.circle.badge.exclamationmark")
            } description: {
                Text("Sign in to Spotify to search its catalogue. Its tracks play through their YouTube Music match.")
            } actions: {
                Button("Sign In") { model.open(.accounts) }
            }
        } else if let outcome, !outcome.isEmpty {
            List {
                ForEach(outcome.errors, id: \.self) { error in
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.secondary)
                }
                if !outcome.artists.isEmpty {
                    Shelf(title: "Artists", items: outcome.artists, size: 96)
                        .padding(.vertical, 8)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                    if !outcome.tracks.isEmpty {
                        Text("Songs").font(.title3.bold()).listRowSeparator(.hidden, edges: .top)
                    }
                }
                ForEach(Array(outcome.tracks.enumerated()), id: \.offset) { index, music in
                    TrackRow(music: music)
                        .onTapGesture { player.play(outcome.tracks, startAt: index) }
                        .trackSwipeActions(music)
                }
            }
            .listStyle(.plain)
            .overlay(alignment: .top) {
                if searching { ProgressView().padding(8).background(.regularMaterial, in: Capsule()).padding(.top, 8) }
            }
        } else if searching {
            ProgressView("Searching…").frame(maxHeight: .infinity)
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
                     ? "Find songs in your files, on YouTube Music and on SoundCloud. Sign in to Spotify to search it too."
                     : "Find songs in your files, on Spotify, YouTube Music and SoundCloud. Spotify tracks play through their YouTube Music match.")
            }
        }
    }

    private func search(_ request: Request) async {
        guard !request.text.isEmpty, !spotifyUnavailable else {
            outcome = nil
            searching = false
            return
        }
        // Typing waits for a pause; Search on the keyboard or a new scope searches at once.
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

    /// Songs on this iPhone first; then the services' results alternate, so each one's best matches come first.
    private func interleave(_ tracks: [Music]) -> [Music] {
        let groups = [MusicSource.youtubeMusic, .spotify, .soundCloud].map { source in tracks.filter { $0.source == source } }
        var merged = tracks.filter(\.isLocalFile)
        for rank in 0..<(groups.map(\.count).max() ?? 0) {
            for group in groups where rank < group.count { merged.append(group[rank]) }
        }
        return merged
    }
}
