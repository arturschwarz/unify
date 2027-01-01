import SwiftUI

/// Searches the files on this iPhone and the chosen services as the query is typed. Choosing the
/// Search tab puts the cursor in the search field with the keyboard up.
struct SearchScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    /// Changes each time the Search tab is chosen.
    var activation = 0
    /// The last activation that focused the field: returning from a page opened here does not.
    @State private var handledActivation = 0
    @FocusState private var fieldFocused: Bool

    private var search: MusicSearch { model.musicSearch }
    private var outcome: (query: String, results: SearchResults)? { search.outcome }

    private var request: MusicSearch.Request {
        MusicSearch.Request(text: model.searchQuery.trimmed, scope: search.scope, submissions: model.searchSubmissions,
                            spotify: model.spotifyUser != nil)
    }

    private var spotifyUnavailable: Bool { search.scope == .spotify && model.spotifyUser == nil }

    var body: some View {
        @Bindable var model = model
        content
            .navigationTitle("Search")
            .searchable(text: $model.searchQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists or playlists")
            .searchScopes(Bindable(search).scope, activation: .onSearchPresentation) {
                ForEach(SearchScope.allCases) { Text($0.label).tag($0) }
            }
            .searchFocused($fieldFocused)
            .onSubmit(of: .search) { model.searchSubmissions += 1 }
            .task(id: activation) {
                guard activation != handledActivation else { return }
                handledActivation = activation
                fieldFocused = true
            }
            .task(id: request) { await search.run(request) { await model.search($0, in: $1) } }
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
        } else if let outcome = outcome?.results, !outcome.isEmpty {
            List {
                ForEach(outcome.errors, id: \.self) { error in
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.secondary)
                }
                if !outcome.artists.isEmpty {
                    Shelf(title: "Artists", items: outcome.artists, size: 96)
                        .padding(.vertical, 8)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                }
                if !outcome.playlists.isEmpty {
                    Shelf(title: "Playlists", items: outcome.playlists, size: 120)
                        .padding(.vertical, 8)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                }
                if !outcome.tracks.isEmpty, !outcome.artists.isEmpty || !outcome.playlists.isEmpty {
                    Text("Songs").font(.title3.bold()).listRowSeparator(.hidden, edges: .top)
                }
                ForEach(Array(outcome.tracks.enumerated()), id: \.offset) { index, music in
                    TrackRow(music: music)
                        .onTapGesture { player.play(outcome.tracks, startAt: index) }
                        .trackSwipeActions(music)
                }
            }
            .listStyle(.plain)
            .overlay(alignment: .top) {
                if search.searching { ProgressView().padding(8).background(.regularMaterial, in: Capsule()).padding(.top, 8) }
            }
        } else if search.searching {
            ProgressView("Searching…").frame(maxHeight: .infinity)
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
                     ? "Find songs in your files, on YouTube Music and on SoundCloud. Sign in to Spotify to search it too."
                     : "Find songs in your files, on Spotify, YouTube Music and SoundCloud. Spotify tracks play through their YouTube Music match.")
            }
        }
    }
}
