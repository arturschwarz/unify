import Foundation

/// The sidebar's movable sections. Home and Search stay on top; these follow in the order chosen.
enum SidebarSection: String, CaseIterable, Identifiable {
    case spotify, youtubeMusic, soundCloud, local, files

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spotify: "Spotify"
        case .youtubeMusic: "YouTube Music"
        case .soundCloud: "SoundCloud"
        case .local: "Local Playlists"
        case .files: "Local Audio Files"
        }
    }

    /// The saved order with every section present once: unknown names are dropped, and sections the
    /// saved order does not know (added by an update) go last in their default place.
    static func arranged(from saved: [String]) -> [SidebarSection] {
        var seen = Set<SidebarSection>()
        let known = saved.compactMap(SidebarSection.init(rawValue:)).filter { seen.insert($0).inserted }
        return known + allCases.filter { !seen.contains($0) }
    }

    /// `order` with `section` swapped past its neighbour in `direction` among the sections shown, so a
    /// move is always visible even when sections between are hidden (an account not signed in).
    static func moving(_ section: SidebarSection, by direction: Direction, in order: [SidebarSection],
                       shown: Set<SidebarSection>) -> [SidebarSection] {
        guard let index = order.firstIndex(of: section) else { return order }
        var result = order
        let step = direction == .up ? -1 : 1
        var target = index + step
        while result.indices.contains(target), !shown.contains(result[target]) { target += step }
        guard result.indices.contains(target) else { return order }
        result.swapAt(index, target)
        return result
    }

    /// `order` with `section` first or last.
    static func moving(_ section: SidebarSection, to edge: Direction, in order: [SidebarSection]) -> [SidebarSection] {
        var result = order.filter { $0 != section }
        if edge == .up { result.insert(section, at: 0) } else { result.append(section) }
        return result
    }

    /// `order` with `section` at place `index` among the sections shown; the hidden ones keep their
    /// places among the others.
    static func placing(_ section: SidebarSection, at index: Int, in order: [SidebarSection],
                        shown: Set<SidebarSection>) -> [SidebarSection] {
        var result = order.filter { $0 != section }
        let others = result.filter(shown.contains)
        if index < others.count, let before = result.firstIndex(of: others[index]) {
            result.insert(section, at: before)
        } else if let last = others.last, let after = result.firstIndex(of: last) {
            result.insert(section, at: after + 1)
        } else {
            result.append(section)
        }
        return result
    }

    enum Direction { case up, down }
}
