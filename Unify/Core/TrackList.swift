import Foundation

/// How a playlist's tracks are listed and played.
enum TrackOrder: String, CaseIterable, Identifiable {
    case original, recentlyAdded, reversed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: "Playlist Order"
        case .recentlyAdded: "Recently Added"
        case .reversed: "Reverse Order"
        }
    }
}

/// A playlist's tracks in the service's own order, with when each was added where the service says.
struct TrackList: Equatable {
    var tracks: [Music] = []
    /// Parallel to [tracks], nil where the date is unknown; empty when the service gives no dates.
    var addedAt: [Date?] = []
    /// Whether the service's order already has the newest first (likes), rather than at the end.
    var newestFirst = false

    /// The tracks in [order]. Without any dates, "recently added" goes by the service's order.
    func ordered(_ order: TrackOrder) -> [Music] {
        switch order {
        case .original:
            return tracks
        case .reversed:
            return tracks.reversed()
        case .recentlyAdded:
            guard addedAt.count == tracks.count, addedAt.contains(where: { $0 != nil }) else {
                return newestFirst ? tracks : tracks.reversed()
            }
            // Tracks added together keep their order; undated ones go last.
            return tracks.indices.sorted { first, second in
                let a = addedAt[first] ?? .distantPast, b = addedAt[second] ?? .distantPast
                return a == b ? first < second : a > b
            }.map { tracks[$0] }
        }
    }
}

/// Searching within a list of tracks.
enum TrackSearch {
    /// The places in [tracks] of those whose title, artist or album hold every word of [query],
    /// ignoring case and accents; all of them for an empty query.
    static func places(in tracks: [Music], matching query: String) -> [Int] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return Array(tracks.indices) }
        return tracks.indices.filter { index in
            let track = tracks[index]
            let text = [track.title, track.subtitle, track.album].joined(separator: " ")
            return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}
