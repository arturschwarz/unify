import Foundation

/// An artist the listener likes, and how much: from the songs played and the songs kept.
struct TasteArtist: Equatable {
    let name: String
    let weight: Double
}

/// The releases of one artist's page, as Home weighs them.
struct ArtistReleases: Equatable {
    let artist: String
    /// For the listener's own artists, their weight; for related ones, how many of the listener's
    /// artists relate them.
    let weight: Double
    let releases: [Music]
}

/// How Home's new music is picked: new releases by the artists the listener plays and keeps, then by
/// the artists those relate (the nearest sign of genre YouTube Music gives), and the new releases
/// everyone sees only where they come from one of those artists. Only this year's and last year's.
enum NewMusicPicks {
    /// A play counts more than a song merely kept in a playlist or among likes.
    static let playWeight = 3.0
    static let keptWeight = 1.0
    /// No artist takes more than this many places on a shelf.
    static let perArtist = 3
    static let shelfLimit = 18

    /// The listener's artists, most liked first. A song counts for the first artist it credits.
    static func taste(plays: [Play], library: [Music], limit: Int = 12) -> [TasteArtist] {
        var weights = [String: (name: String, weight: Double)]()
        func add(_ track: Music, _ weight: Double) {
            guard track.kind == .track, let name = ListeningHistory.firstCredit(track.subtitle) else { return }
            let key = name.lowercased()
            weights[key] = (weights[key]?.name ?? name, (weights[key]?.weight ?? 0) + weight)
        }
        for play in plays { add(play.track, playWeight) }
        var seen = Set<String>()
        for track in library where seen.insert(track.id).inserted { add(track, keptWeight) }
        return weights.values
            .sorted { $0.weight == $1.weight ? $0.name < $1.name : $0.weight > $1.weight }
            .prefix(limit)
            .map { TasteArtist(name: $0.name, weight: $0.weight) }
    }

    /// Whether [release] came out in [year] or the year before.
    static func isNew(_ release: Music, year: Int) -> Bool {
        guard let released = YouTubeParsing.releaseYear(release.subtitle) else { return false }
        return released == year || released == year - 1
    }

    /// Home's new music: "New from Your Artists", then "New for Your Taste". Empty when there is nothing
    /// new from anyone the listener likes; Home then shows the new releases everyone sees.
    static func shelves(own: [ArtistReleases], related: [ArtistReleases], everyone: [Music], year: Int) -> [HomeShelf] {
        let mine = ranked(own, year: year)
        let near = ranked(related, year: year, excluding: Set(mine.map(\.id)))
        var seen = Set((mine + near).map(\.id))
        // New releases everyone sees, kept when they credit an artist the listener likes or relates.
        let known = Set((own + related).map { $0.artist.lowercased() })
        let matching = everyone.filter { item in
            item.kind != .artist && seen.insert(item.id).inserted &&
                credits(item.subtitle).contains { known.contains($0) }
        }
        let taste = near + matching
        return [
            HomeShelf(title: "New from Your Artists", items: Array(mine.prefix(shelfLimit))),
            HomeShelf(title: "New for Your Taste", items: Array(capped(taste).prefix(shelfLimit))),
        ].filter { !$0.items.isEmpty }
    }

    /// New releases newest first, then by the artist's weight, each at most once and no artist more
    /// than `perArtist` times.
    private static func ranked(_ pages: [ArtistReleases], year: Int, excluding excluded: Set<String> = []) -> [Music] {
        var seen = excluded
        let entries = pages.flatMap { page in
            page.releases.filter { isNew($0, year: year) && seen.insert($0.id).inserted }.map { (page, $0) }
        }
        let sorted = entries.sorted { a, b in
            let (yearA, yearB) = (YouTubeParsing.releaseYear(a.1.subtitle) ?? 0, YouTubeParsing.releaseYear(b.1.subtitle) ?? 0)
            return yearA == yearB ? a.0.weight > b.0.weight : yearA > yearB
        }
        return capped(sorted.map(\.1))
    }

    private static func capped(_ items: [Music]) -> [Music] {
        var counts = [String: Int]()
        return items.filter { item in
            let artist = credits(item.subtitle).first ?? ""
            counts[artist, default: 0] += 1
            return counts[artist]! <= perArtist
        }
    }

    /// The names a release line credits, lowercased: "Single • A, B & C" gives a, b and c.
    static func credits(_ subtitle: String) -> [String] {
        let labels: Set<String> = ["single", "album", "ep", "song", "video"]
        return subtitle.components(separatedBy: " • ")
            .filter { !labels.contains($0.trimmed.lowercased()) && YouTubeParsing.releaseYear($0) == nil }
            .flatMap { $0.components(separatedBy: ", ") }
            .flatMap { $0.components(separatedBy: " & ") }
            .map { $0.trimmed.lowercased() }
            .filter { !$0.isEmpty }
    }
}

/// Reads the artist pages Home's new music is picked from: the listener's artists first, then the
/// artists their pages relate most often. Pages are kept for an hour.
actor NewMusicFeed {
    static let shared = NewMusicFeed()
    static let ownArtists = 8
    static let relatedArtists = 8

    private var ids: [String: String] = [:]
    private var pages: [String: (page: ArtistPage, at: Date)] = [:]

    /// The listener's artists' releases, and those of the artists they relate.
    func releases(for taste: [TasteArtist]) async -> (own: [ArtistReleases], related: [ArtistReleases]) {
        let artists = Array(taste.prefix(Self.ownArtists))
        let found = await withTaskGroup(of: (Int, ArtistPage?).self) { group in
            for (index, artist) in artists.enumerated() {
                group.addTask { (index, await self.page(named: artist.name)) }
            }
            var pages = [Int: ArtistPage]()
            for await (index, page) in group { pages[index] = page }
            return pages
        }
        var own = [ArtistReleases]()
        var closeness = [String: (artist: Music, count: Int)]()
        let mine = Set(artists.map { $0.name.lowercased() })
        for (index, artist) in artists.enumerated() {
            guard let page = found[index] else { continue }
            own.append(ArtistReleases(artist: artist.name, weight: artist.weight, releases: page.releases))
            for related in page.related where !mine.contains(related.title.lowercased()) {
                closeness[related.id] = (related, (closeness[related.id]?.count ?? 0) + 1)
            }
        }
        let nearest = closeness.values.sorted { $0.count == $1.count ? $0.artist.title < $1.artist.title : $0.count > $1.count }
            .prefix(Self.relatedArtists)
        let related = await withTaskGroup(of: ArtistReleases?.self) { group in
            for entry in nearest {
                group.addTask {
                    let id = String(entry.artist.id.dropFirst(YouTubeIDs.artist.count))
                    guard let page = await self.page(id: id, artist: entry.artist.title) else { return nil }
                    return ArtistReleases(artist: entry.artist.title, weight: Double(entry.count), releases: page.releases)
                }
            }
            var all = [ArtistReleases]()
            for await entry in group { if let entry { all.append(entry) } }
            return all.sorted { $0.weight == $1.weight ? $0.artist < $1.artist : $0.weight > $1.weight }
        }
        return (own, related)
    }

    /// The page of the artist named [name]: found through a search for their songs, which credits
    /// them with a link to it.
    private func page(named name: String) async -> ArtistPage? {
        let key = name.lowercased()
        if ids[key] == nil {
            let links = (try? await YouTubeMusic.shared.searchArtistLinks(name)) ?? []
            let wanted = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            guard let link = links.first(where: {
                $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) == wanted
            }) else { return nil }
            ids[key] = link.browseID
        }
        guard let id = ids[key] else { return nil }
        return await page(id: id, artist: name)
    }

    private func page(id: String, artist: String) async -> ArtistPage? {
        if let known = pages[id], Date().timeIntervalSince(known.at) < 3600 { return known.page }
        guard let page = try? await YouTubeMusic.shared.artistPage(id, artist: artist) else { return nil }
        pages[id] = (page, Date())
        return page
    }
}
