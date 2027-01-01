import Foundation
import Observation

/// Where a search looks: every source, or one of them.
enum SearchScope: CaseIterable, Identifiable {
    case all, spotify, youtube, soundCloud, files

    var id: Self { self }

    var label: String {
        switch self {
        case .all: "All"
        case .spotify: "Spotify"
        case .soundCloud: "SoundCloud"
        #if os(macOS)
        case .youtube: "YouTube Music"
        case .files: "Local Files"
        #else
        case .youtube: "YouTube"
        case .files: "Files"
        #endif
        }
    }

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

/// What a search found.
struct SearchResults {
    var tracks: [Music] = []
    /// Those of Spotify's results, whose pages the app shows in full.
    var artists: [Music] = []
    /// Public playlists of Spotify and YouTube Music.
    var playlists: [Music] = []
    var errors: [String] = []

    var isEmpty: Bool { tracks.isEmpty && artists.isEmpty && playlists.isEmpty }

    /// Files on this device first; then the services' results alternate, so each one's best matches come first.
    static func interleave(_ items: [Music]) -> [Music] {
        let groups = [MusicSource.youtubeMusic, .spotify, .soundCloud].map { source in items.filter { $0.source == source } }
        var merged = items.filter(\.isLocalFile)
        for rank in 0..<(groups.map(\.count).max() ?? 0) {
            for group in groups where rank < group.count { merged.append(group[rank]) }
        }
        return merged
    }
}

/// The search page's state. The model keeps it, so that coming back from a page opened from the results shows
/// them as they were, without asking the services again.
@MainActor
@Observable
final class MusicSearch {
    /// Changing any part starts a new search and cancels the one under way.
    struct Request: Equatable {
        let text: String
        let scope: SearchScope
        /// Counts the times Return was pressed, each of which searches at once.
        let submissions: Int
        /// Whether Spotify is signed in, and so searched too.
        let spotify: Bool
    }

    var scope = SearchScope.all
    /// The results as found, or sorted by a column of the Mac's table.
    var order = TrackOrder.original
    /// What the last finished search found, and for which words.
    private(set) var outcome: (query: String, results: SearchResults)?
    private(set) var searching = false
    /// The request `outcome` answers.
    @ObservationIgnored private var answered: Request?
    /// The submissions and the scope last seen: a change in either searches at once.
    @ObservationIgnored private var seen = (submissions: 0, scope: SearchScope.all)

    /// Answers `request` with `find`, unless the results shown are its answer already.
    func run(_ request: Request, pause: Duration = .milliseconds(400),
             find: (String, Set<MusicSource>) async -> SearchResults) async {
        let typed = request.submissions == seen.submissions && request.scope == seen.scope
        seen = (request.submissions, request.scope)
        guard request != answered else {
            searching = false
            return
        }
        guard !request.text.isEmpty, request.scope != .spotify || request.spotify else {
            (outcome, answered, searching) = (nil, nil, false)
            return
        }
        // Typing waits for a pause; Return or a new scope searches at once.
        if typed {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
        }
        searching = true
        let found = await find(request.text, request.scope.sources)
        guard !Task.isCancelled else { return }
        outcome = (request.text, found)
        // One that failed is asked again when the page is next opened.
        answered = found.isEmpty && !found.errors.isEmpty ? nil : request
        searching = false
    }
}
