import Foundation

/// A row of a list in the car: a list to open, or a song that plays with the other songs of its
/// section after it.
enum CarPlayRow: Equatable {
    case page(SidebarItem, detail: String)
    case track(Music)
}

/// A titled part of a list in the car.
struct CarPlaySection: Equatable {
    let title: String
    let rows: [CarPlayRow]

    /// The songs of the section, in their order: what plays when one of them is chosen.
    var tracks: [Music] {
        rows.compactMap { if case .track(let music) = $0 { music } else { nil } }
    }

    /// The first [limit] rows of [sections], across sections, leaving out the sections left empty.
    static func limited(_ sections: [CarPlaySection], to limit: Int, sections sectionLimit: Int) -> [CarPlaySection] {
        var left = limit
        var kept = [CarPlaySection]()
        for section in sections where !section.rows.isEmpty {
            guard left > 0, kept.count < sectionLimit else { break }
            let rows = Array(section.rows.prefix(left))
            left -= rows.count
            kept.append(CarPlaySection(title: section.title, rows: rows))
        }
        return kept
    }
}

extension AppModel {
    /// Lists to get back to: the likes, the playlists played lately, then the rest of the library,
    /// as far as [limit].
    func shortcutPages(limit: Int = 8) -> [SidebarItem] {
        var pages = [SidebarItem]()
        if spotifyUser != nil { pages.append(.spotifyLiked) }
        if soundCloudAccount != nil { pages.append(.soundCloudLikes) }
        let played = history.recentPlaylists(limit: limit).filter(canOpen)
        let owned = local.all.map(\.music) + spotifyPlaylists + youtubePlaylists + soundCloudPlaylists
        for playlist in played + owned {
            guard pages.count < limit else { break }
            let page = page(for: playlist)
            if !pages.contains(page) { pages.append(page) }
        }
        return Array(pages.prefix(limit))
    }

    /// The line under a playlist in the library: its song count when it is kept here, else whose it is.
    func listDetail(of playlist: Music) -> String {
        if let local = local.playlist(playlist.id) { return formatSongCount(local.tracks.count) }
        return playlist.subtitle
    }

    /// Home in the car: the lists to get back to and what was played, then YouTube Music's new
    /// releases and suggestions. Artists are left out: the car has no artist pages.
    func carPlayHome() -> [CarPlaySection] {
        var sections = [CarPlaySection]()
        sections.append(CarPlaySection(title: "Jump Back In", rows: shortcutPages().map { .page($0, detail: subtitle(of: $0)) }))
        sections.append(CarPlaySection(title: "Recently Played", rows: history.recentTracks(limit: 12).map { .track($0) }))
        let repeated = history.topTracks(limit: 12, since: Date(timeIntervalSinceNow: -30 * 86_400), atLeast: 2)
        if repeated.count >= 3 { sections.append(CarPlaySection(title: "On Repeat", rows: repeated.map { .track($0) })) }
        sections.append(shelf("Made for You", spotifyPlaylists.filter(HomePicks.isSpotifyMix)))
        sections.append(shelf("Your Most Played Playlists", history.topPlaylists(limit: 12).filter(canOpen)))
        for feed in home.releases + home.suggestions {
            sections.append(shelf(feed.title, feed.items))
        }
        return sections.filter { !$0.rows.isEmpty }
    }

    /// The library in the car, in the order of the app's: each account's likes and playlists, the
    /// local playlists and the folders of audio files.
    func carPlayLibrary() -> [CarPlaySection] {
        sidebarSections.filter(shownSidebarSections.contains).compactMap { section in
            var rows = [CarPlayRow]()
            switch section {
            case .spotify:
                rows.append(.page(.spotifyLiked, detail: "Spotify"))
                rows += spotifyPlaylists.map { .page(.playlist($0), detail: listDetail(of: $0)) }
            case .youtubeMusic:
                rows += youtubePlaylists.map { .page(.playlist($0), detail: listDetail(of: $0)) }
            case .soundCloud:
                rows.append(.page(.soundCloudLikes, detail: "SoundCloud"))
                rows += soundCloudPlaylists.map { .page(.playlist($0), detail: listDetail(of: $0)) }
            case .local:
                rows += local.all.map { .page(.playlist($0.music), detail: formatSongCount($0.tracks.count)) }
            case .files:
                let files = LocalFiles.shared
                let added = files.files(in: LocalFileIDs.addedFiles).count
                if added > 0 { rows.append(.page(.localFolder(LocalFileIDs.addedFiles), detail: formatSongCount(added))) }
                rows += files.folders.map { .page(.localFolder($0.id), detail: formatSongCount(files.files(in: $0.id).count)) }
            }
            return rows.isEmpty ? nil : CarPlaySection(title: section.title, rows: rows)
        }
    }

    /// Songs play from the shelf; playlists and albums open. Artists have no page in the car.
    private func shelf(_ title: String, _ items: [Music]) -> CarPlaySection {
        CarPlaySection(title: title, rows: items.compactMap { item in
            switch item.kind {
            case .track: .track(item)
            case .artist: nil
            default: .page(page(for: item), detail: item.subtitle)
            }
        })
    }
}
