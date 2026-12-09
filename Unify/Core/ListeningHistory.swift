import Foundation
import Observation

/// One play: a track, when it was heard and the playlist it was played from.
struct Play: Codable, Equatable {
    let track: Music
    let playedAt: Date
    var context: Music?
}

/// An artist as the listening history counts them.
struct ArtistTally: Equatable, Identifiable {
    let name: String
    let plays: Int
    /// The cover of the artist's latest song heard that has one.
    let imageURL: URL?
    var id: String { name.lowercased() }
}

/// What was played in Unify on this Mac, newest first (the Android app's `ListeningHistoryStore`). The Home page
/// is ranked from it; it is not sent anywhere.
@MainActor
@Observable
final class ListeningHistory {
    static let limit = 2000

    private(set) var plays: [Play]
    @ObservationIgnored private let file: URL

    init(file: URL) {
        self.file = file
        plays = AppFiles.read([Play].self, from: file) ?? []
    }

    func record(_ track: Music, context: Music?, at date: Date = Date()) {
        // The same listening seen again (the song restarted before it could have ended) is not a new play.
        if let newest = plays.first, newest.track.id == track.id {
            let length = newest.track.durationMs > 0 ? Double(newest.track.durationMs) / 1000 : 180
            if (0..<max(length * 0.9, 30)).contains(date.timeIntervalSince(newest.playedAt)) { return }
        }
        plays.insert(Play(track: track, playedAt: date, context: context), at: 0)
        if plays.count > Self.limit { plays.removeLast(plays.count - Self.limit) }
        AppFiles.write(plays, to: file)
    }

    func clear() {
        plays = []
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: Rankings

    /// The songs heard lately, each once, newest first.
    func recentTracks(limit: Int) -> [Music] {
        firstOfEach(plays.map(\.track), limit: limit)
    }

    /// The songs heard at least [atLeast] times since [since], most played first.
    func topTracks(limit: Int, since: Date = .distantPast, atLeast: Int = 1) -> [Music] {
        Array(ranked(plays.filter { $0.playedAt >= since }) { $0.track.id }
            .filter { $0.count >= atLeast }.map(\.latest.track).prefix(limit))
    }

    /// The artists heard most. A song counts for the first artist it credits.
    func topArtists(limit: Int) -> [ArtistTally] {
        let artist = leadArtist()
        var covers = [String: URL]()
        for play in plays {
            if let url = play.track.imageURL, let key = artist(play)?.lowercased(), covers[key] == nil { covers[key] = url }
        }
        return Array(ranked(plays) { artist($0)?.lowercased() }.compactMap { entry in
            artist(entry.latest).map { ArtistTally(name: $0, plays: entry.count, imageURL: covers[$0.lowercased()]) }
        }.prefix(limit))
    }

    /// The songs heard by [name], most played first.
    func tracks(by name: String) -> [Music] {
        let artist = leadArtist()
        let key = name.lowercased()
        return ranked(plays.filter { artist($0)?.lowercased() == key }) { $0.track.id }.map(\.latest.track)
    }

    /// The playlists songs were most often played from.
    func topPlaylists(limit: Int) -> [Music] {
        Array(ranked(plays) { $0.context?.id }.compactMap(\.latest.context).prefix(limit))
    }

    /// The playlists played from lately, newest first.
    func recentPlaylists(limit: Int) -> [Music] {
        firstOfEach(plays.compactMap(\.context), limit: limit)
    }

    private func firstOfEach(_ items: [Music], limit: Int) -> [Music] {
        var seen = Set<String>()
        return Array(items.filter { seen.insert($0.id).inserted }.prefix(limit))
    }

    /// Reads the first artist of a play's credit. "A & B" counts for A only when A is also credited
    /// alone somewhere, so that a band with an "&" in its name stays whole.
    private func leadArtist() -> (Play) -> String? {
        let alone = Set(plays.compactMap { Self.firstCredit($0.track.subtitle)?.lowercased() })
        return { play in
            guard let credit = Self.firstCredit(play.track.subtitle) else { return nil }
            for joint in [" & ", " x "] {
                guard let range = credit.range(of: joint) else { continue }
                let head = String(credit[..<range.lowerBound])
                if alone.contains(head.lowercased()) { return head }
            }
            return credit
        }
    }

    /// The credit up to its first comma or featuring.
    nonisolated static func firstCredit(_ credit: String) -> String? {
        var first = credit.prefix { $0 != "," }
        for featuring in [" feat. ", " ft. "] {
            if let range = first.range(of: featuring, options: .caseInsensitive) { first = first[..<range.lowerBound] }
        }
        let name = first.trimmed
        return name.isEmpty ? nil : name
    }

    /// Plays grouped by [key], the largest group first and, between equals, the one heard last.
    private func ranked(_ plays: [Play], by key: (Play) -> String?) -> [(count: Int, latest: Play)] {
        var groups = [String: (count: Int, latest: Play, position: Int)]()
        // Newest first, so a group's first member is its latest play.
        for (position, play) in plays.enumerated() {
            guard let key = key(play) else { continue }
            if let group = groups[key] {
                groups[key] = (group.count + 1, group.latest, group.position)
            } else {
                groups[key] = (1, play, position)
            }
        }
        return groups.values.sorted { $0.count == $1.count ? $0.position < $1.position : $0.count > $1.count }
            .map { (count: $0.count, latest: $0.latest) }
    }
}
