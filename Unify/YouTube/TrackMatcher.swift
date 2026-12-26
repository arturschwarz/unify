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
    /// Named anew when the matching changes, so that songs are looked up again: older matches could be another artist's song.
    private static let storeKey = "youtube.matches.2"
    private static let accepted = 0.6
    private static let confident = 0.93
    private static let minTitle = 0.6
    /// Two recordings this close in length are taken for the same version.
    private static let sameLengthMs = 5000
    private static let songBonus = 0.05
    private static let albumBonus = 0.05
    private static let versionPenalty = 0.25
    private static let versionWords = [
        "live", "remix", "acoustic", "instrumental", "karaoke", "cover", "sped", "slowed", "nightcore",
        "8d", "reverb", "demo", "lyrics", "reaction", "tutorial", "lesson", "edit", "extended",
    ]
    /// The words that name another recording: a track that carries one is not matched by the original.
    private static let recordingWords = [
        "live", "remix", "acoustic", "instrumental", "karaoke", "cover", "sped", "slowed", "nightcore", "8d", "demo", "extended",
    ]
    /// What stands between artists, also as YouTube Music writes "and" in other languages.
    private static let artistSeparators = ",|&|;|/|\\s(?:feat\\.?|ft\\.?|featuring|with|x|vs\\.?|and|und|et|y|e|og|och|en)\\s"
    /// What divides an upload's title: "Artist - Title", "Artist | Title", "Title (feat. Artist)".
    private static let titleSeparators = "[()\\[\\]|\"“”]|\\s[^\\p{L}\\p{N}\\s]+\\s"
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

    /// Searches the songs shelf for the title and all artists, then for the title and the first artist, then
    /// the videos shelf, until a match is certain. Nil when the searches worked and found nothing that
    /// matches; a search that failed throws instead, since it says nothing about whether a recording
    /// exists (the song is tried again rather than skipped).
    static func resolve(_ query: MatchQuery) async throws -> String? {
        if let videoID = known(query.key) { return videoID }
        let texts = searchTexts(query)
        var songs = [Music](), videos = [Music]()
        var failure: Error?
        var chosen: (music: Music, score: Double)?
        func look(_ search: () async throws -> Void) async throws {
            do { try await search() } catch {
                if error is CancellationError { throw error }
                failure = failure ?? error
            }
            chosen = bestMatch(query, songs: songs, videos: videos)
        }
        for text in texts where !isCertain(query, chosen) {
            try await look { songs += try await YouTubeMusic.shared.searchSongs(text) }
            // YouTube Music that does not answer is not asked again and again.
            if let failure, songs.isEmpty { throw searchFailure(failure) }
        }
        if !isCertain(query, chosen) { try await look { videos += try await YouTubeMusic.shared.searchVideos(texts[0]) } }
        if chosen == nil, failure == nil, texts.count > 1 {
            try await look { videos += try await YouTubeMusic.shared.searchVideos(texts[1]) }
        }
        // A song found already will do; without one, nothing is known.
        if chosen == nil, let failure { throw searchFailure(failure) }
        guard let music = chosen?.music, music.id.hasPrefix(YouTubeIDs.track) else { return nil }
        let videoID = String(music.id.dropFirst(YouTubeIDs.track.count))
        // Kept only when every search answered: the one that failed may have had the better recording.
        if failure == nil { remember(query.key, videoID) }
        return videoID
    }

    /// What to search for: the title with all artists, which finds songs whose first artist has a common
    /// name, then with the first one alone. A remix or live recording is searched for as such.
    static func searchTexts(_ query: MatchQuery) -> [String] {
        let artists = query.artists.split(separator: ",").map { $0.trimmed }.filter { !$0.isEmpty }
        let core = coreTitle(query.title), normalized = normalize(query.title)
        let full = recordingWords.contains { containsWord(normalized, $0) }
            ? query.title.replacing(pattern: "[()\\[\\]]", with: " ") : core
        let all = "\(full) \(artists.prefix(3).joined(separator: " "))".trimmed
        let first = "\(core) \(artists.first ?? "")".trimmed
        return all == first ? [all] : [all, first]
    }

    /// Whether title, artists and length agree so well that no further search is needed.
    static func isCertain(_ query: MatchQuery, _ match: (music: Music, score: Double)?) -> Bool {
        guard let match, match.score >= confident else { return false }
        return query.durationMs <= 0 || abs(query.durationMs - match.music.durationMs) <= sameLengthMs
    }

    /// Why no match could be looked for, keeping YouTube's status (a bot check pauses downloads).
    private static func searchFailure(_ error: Error) -> Error {
        if error is CancellationError { return error }
        return YouTubeFailure(message: "YouTube Music could not be searched for this song: \(error.localizedDescription)",
                              status: (error as? YouTubeFailure)?.status)
    }

    /// The candidate with the highest score, if it reaches the accepted score. Songs get a small advantage.
    static func bestMatch(_ query: MatchQuery, songs: [Music], videos: [Music]) -> (music: Music, score: Double)? {
        (songs.map { ($0, score(query, $0) + songBonus) } + videos.map { ($0, score(query, $0)) })
            .filter { $0.1 >= accepted }
            .max { $0.1 < $1.1 }
            .map { (music: $0.0, score: $0.1) }
    }

    /// Title (45 %), artist (35 %) and duration (20 %), about 0…1, minus versions the original is not and
    /// songs by someone else.
    static func score(_ query: MatchQuery, _ candidate: Music) -> Double {
        let title = titleSimilarity(query.title, candidate.title)
        if title < minTitle { return 0 }
        let artist = artistSimilarity(query.artists, candidate.subtitle, candidate.title, wantedTitle: query.title)
        var total = 0.45 * title + 0.35 * artist + 0.20 * durationSimilarity(query.durationMs, candidate.durationMs)
        let timed = query.durationMs > 0 && candidate.durationMs > 0
        let apart = timed ? abs(query.durationMs - candidate.durationMs) : 0
        let sameLength = timed && apart <= sameLengthMs
        let wantedTitle = normalize(query.title), wantedAlbum = normalize(query.album)
        let wanted = "\(wantedTitle) \(wantedAlbum)"
        let foundTitle = normalize(candidate.title), foundAlbum = normalize(candidate.album)
        for word in versionWords where containsWord(foundTitle, word) && !containsWord(wanted, word) {
            // "Edit" and "Extended" speak of the length, which says it better.
            if sameLength, word == "edit" || word == "extended" { continue }
            total -= versionPenalty
        }
        let versions = recordingWords.filter { containsWord(wantedTitle, $0) }
        for word in versions where !containsWord("\(foundTitle) \(foundAlbum)", word) && !(sameLength && word == "extended") {
            total -= versionPenalty
        }
        // Which remix it is stands in the rest of the title: "Song - Someone Remix".
        if !versions.isEmpty {
            let words = Set(wantedTitle.split(separator: " "))
            let missing = words.subtracting("\(foundTitle) \(normalize(candidate.subtitle))".split(separator: " "))
            total -= 0.3 * Double(missing.count) / Double(words.count)
        }
        if apart > 60_000 { total -= 0.2 }
        if title < 0.85, apart > 10_000 { total -= 0.2 }
        let sameAlbum = !wantedAlbum.isEmpty && wantedAlbum == foundAlbum
        if sameAlbum { total += albumBonus }
        // The same title by someone else is another song. Only the album can vouch for a name written
        // differently, and not that of a single, which is called like the song.
        let vouched = sameAlbum && wantedAlbum != normalize(coreTitle(query.title)) && apart <= 3000
        if artist < 0.7, !vouched { total -= 0.3 }
        return max(total, 0)
    }

    static func titleSimilarity(_ wanted: String, _ found: String) -> Double {
        let a = normalize(coreTitle(wanted))
        if a.isEmpty { return 0 }
        // A video title often wraps the song title: "Artist - Title (Official Video)".
        let forms = ([coreTitle(found), found.replacing(pattern: parentheticals, with: " ")] + parts(found, titleSeparators))
            .map(normalize).filter { !$0.isEmpty }
        var best = 0.0
        for b in forms {
            if compact(a) == compact(b) { return 1 }
            let edit = 1 - Double(levenshtein(a, b)) / Double(max(a.count, b.count))
            best = max(best, tokenSimilarity(a, b), edit, containsWord(b, a) ? 0.7 : 0)
        }
        return best
    }

    /// 1 when all artists are credited, a little less when only some are. A name that merely occurs in
    /// another one ("Alexander" in "Alex Alexander") counts for little.
    static func artistSimilarity(_ wanted: String, _ found: String, _ foundTitle: String, wantedTitle: String = "") -> Double {
        let names = artistNames(wanted)
        guard let primary = names.first else { return 0.5 }
        let channel = found.replacing(pattern: "vevo|- topic|official", with: " ", options: .caseInsensitive)
        // An upload names the artists in its title. The song's own title there is no artist.
        let title = compact(normalize(coreTitle(wantedTitle)))
        let credited = artistNames(channel) + parts(foundTitle, titleSeparators).flatMap {
            artistNames($0.replacing(pattern: "\\b(feat|ft|by)\\b\\.?", with: ",", options: .caseInsensitive))
        }.filter { $0 != title }
        let words = parts(wanted, artistSeparators).map(normalize).filter { !$0.isEmpty }
        let normalizedChannel = normalize(channel)
        if names.allSatisfy(credited.contains) { return 1 }
        if words.count > 1, words.allSatisfy({ containsWord(normalizedChannel, $0) }) { return 1 }
        if credited.contains(primary) { return 0.9 }
        if names.contains(where: credited.contains) { return 0.75 }
        let haystack = "\(normalizedChannel) \(normalize(foundTitle))"
        if words.contains(where: { containsWord(haystack, $0) }) { return 0.4 }
        return tokenSimilarity(normalize(wanted), normalizedChannel) * 0.4
    }

    /// The artists a line credits, each written so that spacing and a leading "The" do not count.
    private static func artistNames(_ text: String) -> [String] {
        parts(text, artistSeparators)
            .map { compact(normalize($0).replacing(pattern: "^the ", with: "")) }
            .filter { !$0.isEmpty }
    }

    private static func parts(_ text: String, _ separators: String) -> [String] {
        text.replacing(pattern: separators, with: "\n", options: .caseInsensitive).components(separatedBy: "\n")
    }

    private static func compact(_ text: String) -> String { text.replacingOccurrences(of: " ", with: "") }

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
