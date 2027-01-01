import Foundation

enum SpotifyIDs {
    static let base62 = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")

    /// A 16-byte GID as a `spotify:{kind}:{22 base-62 characters}` URI.
    static func uri(kind: String, gid: Data?) -> String? {
        guard let gid, gid.count == 16 else { return nil }
        var digits = [UInt8](gid)
        var text = [Character]()
        while digits.contains(where: { $0 != 0 }) {
            var remainder = 0
            var quotient = [UInt8]()
            for digit in digits {
                let value = remainder * 256 + Int(digit)
                let q = value / 62
                remainder = value % 62
                if !(quotient.isEmpty && q == 0) { quotient.append(UInt8(q)) }
            }
            text.append(base62[remainder])
            digits = quotient
        }
        let id = String(text.reversed())
        return "spotify:\(kind):" + String(repeating: "0", count: max(0, 22 - id.count)) + id
    }

    /// `spotify:{track|album|artist|playlist}:{id}`, also from the old `spotify:user:…:playlist:…` form.
    static func canonical(_ value: String) -> String? {
        let pieces = value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let kind: String
        let id: String
        if pieces.count == 3, pieces[0] == "spotify" {
            (kind, id) = (pieces[1], pieces[2])
        } else if pieces.count == 5, pieces[0] == "spotify", pieces[1] == "user", pieces[3] == "playlist" {
            (kind, id) = ("playlist", pieces[4])
        } else {
            return nil
        }
        guard ["track", "album", "artist", "playlist"].contains(kind), (21...22).contains(id.count),
              id.allSatisfy({ base62.contains($0) }) else { return nil }
        return "spotify:\(kind):\(id)"
    }

    static func metadataKind(_ uri: String) -> Int? {
        if uri.hasPrefix("spotify:artist:") { return 8 }
        if uri.hasPrefix("spotify:album:") { return 9 }
        if uri.hasPrefix("spotify:track:") { return 10 }
        return nil
    }

    /// Image ids name their size after an 8-character family: the same hash exists at the largest size.
    static func largestImage(_ url: String?) -> URL? {
        guard let url else { return nil }
        let largest = ["ab67616d": ("0000b273", ["00004851", "00001e02"]), "ab676161": ("0000e5eb", ["0000f178", "00005174"])]
        if let match = url.firstMatch("^https://i\\.scdn\\.co/image/([0-9a-f]{8})([0-9a-f]{8})([0-9a-f]{24})$"),
           let (big, smaller) = largest[match[1]], smaller.contains(match[2]) {
            return URL(string: "https://i.scdn.co/image/\(match[1])\(big)\(match[3])")
        }
        return URL(string: url)
    }

    /// `spotify:image:{hex}`, `spotify:mosaic:` with the pictures of four albums (drawn as one), or an address on Spotify's image hosts.
    static func artwork(_ value: String?) -> URL? {
        guard let value else { return nil }
        if let match = value.firstMatch("^spotify:image:([a-fA-F0-9]{40})$") {
            return largestImage("https://i.scdn.co/image/\(match[1].lowercased())")
        }
        if value.firstMatch("^spotify:mosaic:[0-9a-f]{40}(:[0-9a-f]{40}){3}$") != nil {
            return URL(string: "https://mosaic.scdn.co/640/" + value.dropFirst("spotify:mosaic:".count).replacingOccurrences(of: ":", with: ""))
        }
        guard let url = URL(string: value), url.scheme == "https", let host = url.host,
              host == "i.scdn.co" || host == "mosaic.scdn.co" || host.hasSuffix(".spotifycdn.com") else { return nil }
        return largestImage(value)
    }

    static func image(fileID: Data?) -> URL? {
        guard let fileID, fileID.count == 20 else { return nil }
        return URL(string: "https://i.scdn.co/image/\(fileID.hex)")
    }
}
