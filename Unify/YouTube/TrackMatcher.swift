import Foundation

/// What is known of a track that has to be found on YouTube Music.
struct MatchQuery {
    let key: String
    let title: String
    let artists: String
    let durationMs: Int
    var album: String = ""
}

/// Finds the YouTube Music recording of a track known by title, artists and duration: every Spotify
/// track plays through its match. Matches are kept on the Mac, so a track is looked up once.
enum TrackMatcher {
    private static let storeKey = "youtube.matches"
    private static let accepted = 0.55
    private static let confident = 0.8
    private static let minTitle = 0.45
    private static let songBonus = 0.05
    private static let albumBonus = 0.05
    private static let versionPenalty = 0.25
    private static let versionWords = [
        "live", "remix", "acoustic", "instrumental", "karaoke", "cover", "sped", "slowed", "nightcore",
        "8d", "reverb", "demo", "lyrics", "reaction", "tutorial", "lesson", "edit", "extended",
    ]
    private static let parentheticals = "[(\\[][^)\\]]*[)\\]]"

    static func known(_ key: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String])?[key]
    }

    private static func remember(_ key: String, _ videoID: String) {
        var store = (UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String]) ?? [:]
        store[key] = videoID
        UserDefaults.standard.set(store, forKey: storeKey)
    }

    static func forget(_ key: String) {
        var store = (UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String]) ?? [:]
        store[key] = nil
        UserDefaults.standard.set(store, forKey: storeKey)
    }

    /// Searches the songs shelf, then the videos shelf when no song is a confident match. Nil when the
    /// searches worked and found nothing that matches; a search that failed throws instead, since it
    /// says nothing about whether a recording exists (the song is tried again rather than skipped).
    static func resolve(_ query: MatchQuery) async throws -> String? {
        if let videoID = known(query.key) { return videoID }
        let primaryArtist = query.artists.split(separator: ",").first.map { $0.trimmed } ?? ""
        let text = "\(coreTitle(query.title)) \(primaryArtist)".trimmed
        let songs: [Music]
        do {
            songs = try await YouTubeMusic.shared.searchSongs(text)
        } catch {
            throw searchFailure(error)
        }
        var chosen = bestMatch(query, songs: songs, videos: [])
        if chosen == nil || chosen!.score < confident {
            do {
                chosen = bestMatch(query, songs: songs, videos: try await YouTubeMusic.shared.searchVideos(text))
            } catch {
                // A song found already will do; without one, nothing is known.
                if chosen == nil { throw searchFailure(error) }
            }
        }
        guard let music = chosen?.music, music.id.hasPrefix(YouTubeIDs.track) else { return nil }
        let videoID = String(music.id.dropFirst(YouTubeIDs.track.count))
        remember(query.key, videoID)
        return videoID
    }

    /// The candidate with the highest score, if it reaches the accepted score. Songs get a small advantage.
    /// Why no match could be looked for, keeping YouTube's status (a bot check pauses downloads).
    private static func searchFailure(_ error: Error) -> Error {
        if error is CancellationError { return error }
        return YouTubeFailure(message: "YouTube Music could not be searched for this song: \(error.localizedDescription)",
                              status: (error as? YouTubeFailure)?.status)
    }

    static func bestMatch(_ query: MatchQuery, songs: [Music], videos: [Music]) -> (music: Music, score: Double)? {
        (songs.map { ($0, score(query, $0) + songBonus) } + videos.map { ($0, score(query, $0)) })
            .filter { $0.1 >= accepted }
            .max { $0.1 < $1.1 }
            .map { (music: $0.0, score: $0.1) }
    }

    /// 0…1: title (45 %), artist (35 %) and duration (20 %), minus versions the original is not.
    static func score(_ query: MatchQuery, _ candidate: Music) -> Double {
        let title = titleSimilarity(query.title, candidate.title)
        if title < minTitle { return 0 }
        let artist = artistSimilarity(query.artists, candidate.subtitle, candidate.title)
        let duration = durationSimilarity(query.durationMs, candidate.durationMs)
        var total = 0.45 * title + 0.35 * artist + 0.20 * duration
        let wanted = normalize(query.title + " " + query.album)
        let found = normalize(candidate.title)
        for word in versionWords where containsWord(found, word) && !containsWord(wanted, word) { total -= versionPenalty }
        if query.durationMs > 0, candidate.durationMs > 0, abs(query.durationMs - candidate.durationMs) > 60_000 { total -= 0.2 }
        if !query.album.isEmpty, normalize(query.album) == normalize(candidate.album) { total += albumBonus }
        return min(max(total, 0), 1)
    }

    static func titleSimilarity(_ wanted: String, _ found: String) -> Double {
        let a = normalize(coreTitle(wanted))
        if a.isEmpty { return 0 }
        // A video title often wraps the song title: "Artist - Title (Official Video)".
        let bare = found.replacing(pattern: parentheticals, with: " ")
        let afterDash = bare.range(of: " - ").map { String(bare[$0.upperBound...]) } ?? ""
        var forms = [String]()
        for form in [coreTitle(found), bare, afterDash].map(normalize) where !form.isEmpty && !forms.contains(form) { forms.append(form) }
        var best = 0.0
        for b in forms {
            if a == b { return 1 }
            let tokens = tokenSimilarity(a, b)
            let edit = 1 - Double(levenshtein(a, b)) / Double(max(a.count, b.count))
            let contained = containsWord(b, a) ? 0.9 : 0
            best = max(best, tokens, edit, contained)
        }
        return best
    }

    static func artistSimilarity(_ wanted: String, _ found: String, _ foundTitle: String) -> Double {
        var names = [wanted]
        for separator in [",", "&", " feat.", " ft.", " x "] { names = names.flatMap { $0.components(separatedBy: separator) } }
        names = names.map(normalize).filter { !$0.isEmpty }
        guard let primary = names.first else { return 0.5 }
        let channel = normalize(found.replacing(pattern: "vevo|- topic|official", with: " ", options: .caseInsensitive))
        let haystack = "\(channel) \(normalize(foundTitle))"
        if !channel.isEmpty, channel == primary || containsWord(haystack, primary) ||
            channel.replacingOccurrences(of: " ", with: "") == primary.replacingOccurrences(of: " ", with: "") { return 1 }
        if names.contains(where: { containsWord(haystack, $0) }) { return 0.8 }
        return tokenSimilarity(primary, channel) * 0.8
    }

    static func durationSimilarity(_ wanted: Int, _ found: Int) -> Double {
        guard wanted > 0, found > 0 else { return 0.5 }
        let seconds = Double(abs(wanted - found)) / 1000
        if seconds <= 2 { return 1 }
        if seconds >= 30 { return 0 }
        return 1 - (seconds - 2) / 28
    }

    static func normalize(_ text: String) -> String {
        text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
            .replacing(pattern: "[^\\p{L}\\p{N}]+", with: " ")
            .trimmed
    }

    /// "Song - Remastered 2011", "Song (feat. X)" and "Song [Live]" all compare as "Song".
    static func coreTitle(_ text: String) -> String {
        let core = text.replacing(pattern: parentheticals, with: " ")
            .replacing(pattern: "\\s+-\\s+.*$", with: " ")
            .replacing(pattern: "\\s(feat|ft)\\.?\\s.*$", with: " ", options: .caseInsensitive)
            .trimmed
        return core.isEmpty ? text : core
    }

    private static func containsWord(_ text: String, _ word: String) -> Bool {
        !word.isEmpty && " \(text) ".contains(" \(word) ")
    }

    private static func tokenSimilarity(_ a: String, _ b: String) -> Double {
        let first = Set(a.split(separator: " ")), second = Set(b.split(separator: " "))
        guard !first.isEmpty, !second.isEmpty else { return 0 }
        return Double(first.intersection(second).count) / Double(first.union(second).count)
    }

    private static func levenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var previous = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in stride(from: 1, through: b.count, by: 1) {
                current[j] = min(current[j - 1] + 1, previous[j] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}
