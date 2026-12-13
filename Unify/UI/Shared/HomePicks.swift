import Foundation

/// What Home picks out of what it is given.
enum HomePicks {
    static func greeting(hour: Int) -> String {
        switch hour {
        case 5..<12: "Good Morning"
        case 12..<18: "Good Afternoon"
        default: "Good Evening"
        }
    }

    /// A playlist Spotify made for this listener (the Android app's `MixesDial.isSpotifyMix`), rather than an
    /// editorial one or the listener's own.
    static func isSpotifyMix(_ playlist: Music) -> Bool {
        guard playlist.owner?.lowercased() == "spotify" else { return false }
        let name = playlist.title.trimmed.lowercased()
        let personal = ["discover weekly", "release radar", "on repeat", "repeat rewind", "daylist", "your top songs", "time capsule"]
        return name.contains("mix") || personal.contains { name.hasPrefix($0) }
    }
}
