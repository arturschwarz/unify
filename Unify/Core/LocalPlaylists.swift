import Foundation
import Observation

/// A playlist kept on this Mac.
struct LocalPlaylist: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var tracks: [Music]

    func contains(_ track: Music) -> Bool { tracks.contains { $0.id == track.id } }

    /// The playlist as the sidebar and pages show it.
    var music: Music { Music(id: id, title: name, subtitle: formatSongCount(tracks.count), kind: .playlist) }
}

/// The playlists made in Unify or imported from CSV files, newest last. They exist only on this Mac.
@MainActor
@Observable
final class LocalPlaylists {
    private(set) var all: [LocalPlaylist]
    @ObservationIgnored private let file: URL
    /// Told the playlists after every change, once saved.
    @ObservationIgnored var onSave: (([LocalPlaylist]) -> Void)?

    init(file: URL) {
        self.file = file
        all = AppFiles.read([LocalPlaylist].self, from: file) ?? []
    }

    func playlist(_ id: String) -> LocalPlaylist? { all.first { $0.id == id } }

    @discardableResult
    func add(name: String, tracks: [Music]) -> LocalPlaylist {
        let playlist = LocalPlaylist(id: LocalIDs.playlist + UUID().uuidString.lowercased(), name: name, tracks: tracks)
        all.append(playlist)
        save()
        return playlist
    }

    func remove(_ id: String) {
        all.removeAll { $0.id == id }
        save()
    }

    /// Gives the playlist a new name. A blank name changes nothing.
    func rename(_ id: String, to name: String) {
        let name = name.trimmed
        guard !name.isEmpty, let index = all.firstIndex(where: { $0.id == id }), all[index].name != name else { return }
        all[index].name = name
        save()
    }

    /// Puts [tracks] at the end of the playlist, in order, leaving out those it already has.
    func add(_ tracks: [Music], to id: String) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        var present = Set(all[index].tracks.map(\.id))
        let new = tracks.filter { $0.kind == .track && present.insert($0.id).inserted }
        guard !new.isEmpty else { return }
        all[index].tracks += new
        save()
    }

    /// Takes every copy of [tracks] out of the playlist.
    func remove(_ tracks: [Music], from id: String) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        let gone = Set(tracks.map(\.id))
        let kept = all[index].tracks.filter { !gone.contains($0.id) }
        guard kept.count != all[index].tracks.count else { return }
        all[index].tracks = kept
        save()
    }

    /// Takes out the rows chosen in the playlist's own page, one copy each: a song listed twice keeps
    /// the copy that was not chosen. [positions] count in the playlist's order.
    func remove(at positions: Set<Int>, from id: String) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        let kept = all[index].tracks.enumerated().filter { !positions.contains($0.offset) }.map(\.element)
        guard kept.count != all[index].tracks.count else { return }
        all[index].tracks = kept
        save()
    }

    private func save() {
        AppFiles.write(all, to: file)
        onSave?(all)
    }
}
