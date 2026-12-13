import Foundation

enum MusicKind: String, Codable, Hashable {
    case track, album, playlist, artist
}

/// Where an item comes from. Spotify items are metadata only: their audio is the YouTube Music match.
enum MusicSource: String {
    case spotify, youtubeMusic, soundCloud
    /// A playlist kept on this Mac (made here or imported); its tracks keep their own services.
    case local
    /// An audio file on this Mac, added to Local Audio Files.
    case file

    var label: String {
        switch self {
        case .spotify: "Spotify"
        case .youtubeMusic: "YouTube Music"
        case .soundCloud: "SoundCloud"
        case .local: "Local Playlist"
        case .file: "Local File"
        }
    }
}

/// One track, playlist, album or artist, whatever its service. The id carries the service:
/// `spotify:track:…`, `ytm:track:…`, `ytm:playlist:…`, `sc:track:…`, `sc:playlist:…`, `local:playlist:…`,
/// `file:track:…` (an audio file on this Mac).
struct Music: Identifiable, Hashable, Codable {
    var id: String
    var title: String
    var subtitle: String
    var kind: MusicKind
    var imageURL: URL?
    var durationMs: Int = 0
    var album: String = ""
    var note: String = ""
    var owner: String?

    var source: MusicSource {
        if id.hasPrefix(LocalFileIDs.prefix) { return .file }
        if id.hasPrefix(LocalIDs.prefix) { return .local }
        if id.hasPrefix(SoundCloudIDs.prefix) { return .soundCloud }
        if id.hasPrefix(YouTubeIDs.prefix) { return .youtubeMusic }
        return .spotify
    }

    var duration: String { formatDuration(ms: durationMs) }

    /// An audio file on this Mac: it plays from there and always counts as downloaded.
    var isLocalFile: Bool { id.hasPrefix(LocalFileIDs.track) }

    /// The artists a track credits, each with a page of their own. Spotify lists its credits joined by
    /// commas; the other services and audio files give one credit, kept whole.
    var artistNames: [String] {
        guard kind == .track, !subtitle.trimmed.isEmpty else { return [] }
        guard source == .spotify else { return [subtitle.trimmed] }
        return subtitle.components(separatedBy: ", ").map(\.trimmed).filter { !$0.isEmpty }
    }
}

enum YouTubeIDs {
    static let prefix = "ytm:"
    static let track = "ytm:track:"
    static let playlist = "ytm:playlist:"
    static let artist = "ytm:artist:"
}

enum LocalFileIDs {
    static let prefix = "file:"
    static let track = "file:track:"
    /// An added folder, as a list the sidebar, the player and the history name.
    static let folder = "file:folder:"
    /// The files added on their own rather than with a folder.
    static let addedFiles = "file:folder:added"
}

enum LocalIDs {
    static let prefix = "local:"
    static let playlist = "local:playlist:"
}

enum SpotifyCollectionIDs {
    static let liked = "spotify:liked"
}

enum SoundCloudIDs {
    static let prefix = "sc:"
    static let track = "sc:track:"
    static let playlist = "sc:playlist:"
    static let likes = "sc:likes"
}

func formatDuration(ms: Int) -> String {
    guard ms > 0 else { return "" }
    let seconds = ms / 1000
    if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

/// The cover of a playlist without a picture of its own, as Spotify draws it: the first four
/// different album covers of its tracks in a grid, or the first cover when there are fewer.
func playlistCover(from tracks: [Music]) -> [URL] {
    var seen = Set<URL>()
    let covers = tracks.compactMap(\.imageURL).filter { seen.insert($0).inserted }
    return covers.count >= 4 ? Array(covers.prefix(4)) : Array(covers.prefix(1))
}

func formatSongCount(_ count: Int) -> String { count == 1 ? "1 song" : "\(count) songs" }

extension String {
    /// The first match of [pattern] and its capture groups (index 0 is the whole match).
    func firstMatch(_ pattern: String, options: NSRegularExpression.Options = []) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(startIndex..., in: self)
        guard let match = regex.firstMatch(in: self, range: range) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: self).map { String(self[$0]) } ?? ""
        }
    }

    func replacing(pattern: String, with template: String, options: NSRegularExpression.Options = []) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return self }
        return regex.stringByReplacingMatches(in: self, range: NSRange(startIndex..., in: self), withTemplate: template)
    }

    func matches(_ pattern: String) -> Bool { firstMatch("^(?:\(pattern))$") != nil }
}

extension StringProtocol {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
