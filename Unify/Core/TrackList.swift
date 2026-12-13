import Foundation

/// A column of the songs table a list can be sorted by.
enum TrackColumn: String, CaseIterable, Identifiable {
    case title, artist, album, source, duration

    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: "Title"
        case .artist: "Artist"
        case .album: "Album"
        case .source: "Source"
        case .duration: "Time"
        }
    }
}

/// How a playlist's tracks are listed and played: in an order of the list itself, or by a column.
enum TrackOrder: Hashable {
    case original, recentlyAdded, reversed
    case column(TrackColumn, ascending: Bool)

    /// The orders of the list itself, before the column sorts.
    static let listOrders: [TrackOrder] = [.original, .recentlyAdded, .reversed]

    /// How it is saved: the list orders by name, a column as "title" or "title-descending".
    var rawValue: String {
        switch self {
        case .original: "original"
        case .recentlyAdded: "recentlyAdded"
        case .reversed: "reversed"
        case .column(let column, let ascending): ascending ? column.rawValue : column.rawValue + "-descending"
        }
    }

    init?(rawValue: String) {
        if let order = Self.listOrders.first(where: { $0.rawValue == rawValue }) {
            self = order
        } else if let column = TrackColumn(rawValue: rawValue) {
            self = .column(column, ascending: true)
        } else if rawValue.hasSuffix("-descending"), let column = TrackColumn(rawValue: String(rawValue.dropLast(11))) {
            self = .column(column, ascending: false)
        } else {
            return nil
        }
    }

    var label: String {
        switch self {
        case .original: "Playlist Order"
        case .recentlyAdded: "Recently Added"
        case .reversed: "Reverse Order"
        case .column(let column, let ascending): "\(column.label), \(ascending ? "Ascending" : "Descending")"
        }
    }

    /// The column sorted by, if any.
    var column: TrackColumn? {
        if case .column(let column, _) = self { return column }
        return nil
    }

    /// Whether a column sort goes up; true for the list orders.
    var ascending: Bool {
        if case .column(_, let ascending) = self { return ascending }
        return true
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
        places(order).map { tracks[$0] }
    }

    /// Where each track listed in [order] is in the service's order.
    func places(_ order: TrackOrder) -> [Int] {
        let indices = Array(tracks.indices)
        switch order {
        case .original:
            return indices
        case .reversed:
            return indices.reversed()
        case .recentlyAdded:
            guard addedAt.count == tracks.count, addedAt.contains(where: { $0 != nil }) else {
                return newestFirst ? indices : indices.reversed()
            }
            // Tracks added together keep their order; undated ones go last.
            return indices.sorted { first, second in
                let a = addedAt[first] ?? .distantPast, b = addedAt[second] ?? .distantPast
                return a == b ? first < second : a > b
            }
        case .column(let column, let ascending):
            // Words compare as Finder does (case, accents and numbers in them); songs without the value go
            // last either way, and equal ones keep the list's order.
            return indices.sorted { first, second in
                let a = tracks[first], b = tracks[second]
                let result: ComparisonResult
                switch column {
                case .duration:
                    if (a.durationMs == 0) != (b.durationMs == 0) { return b.durationMs == 0 }
                    result = a.durationMs == b.durationMs ? .orderedSame : a.durationMs < b.durationMs ? .orderedAscending : .orderedDescending
                default:
                    let x = Self.text(of: a, in: column), y = Self.text(of: b, in: column)
                    if x.isEmpty != y.isEmpty { return y.isEmpty }
                    result = x.localizedStandardCompare(y)
                }
                if result == .orderedSame { return first < second }
                return (result == .orderedAscending) == ascending
            }
        }
    }

    /// What the songs table shows of [track] in [column].
    static func text(of track: Music, in column: TrackColumn) -> String {
        switch column {
        case .title: track.title
        case .artist: track.subtitle
        case .album: track.album
        case .source: track.source.label
        case .duration: track.duration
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
