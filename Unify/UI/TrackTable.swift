import SwiftUI

/// Tracks of a page; double-click (or Return) plays from that row, with the rest of the list queued.
struct TrackTable: View {
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var model
    let tracks: [Music]
    /// The playlist the tracks belong to, when they are one.
    var context: Music?

    private struct Row: Identifiable {
        let id: Int
        let music: Music
    }

    @State private var selection = Set<Int>()

    var body: some View {
        let rows = tracks.enumerated().map { Row(id: $0.offset, music: $0.element) }
        Table(rows, selection: $selection) {
            TableColumn("") { row in
                if player.current == row.music {
                    Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(.tint)
                } else {
                    Text("\(row.id + 1)").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .width(36)
            TableColumn("Title") { row in
                HStack(spacing: 12) {
                    Artwork(url: row.music.imageURL, size: 44)
                    Text(row.music.title).lineLimit(1)
                        .fontWeight(player.current == row.music ? .semibold : .regular)
                }
                .padding(.vertical, 4)
            }
            .width(min: 160, ideal: 240)
            TableColumn("Artist") { row in Text(row.music.subtitle).lineLimit(1).foregroundStyle(.secondary) }
            TableColumn("Album") { row in Text(row.music.album).lineLimit(1).foregroundStyle(.secondary) }
            TableColumn("Source") { row in Text(row.music.source.label).foregroundStyle(.secondary) }
                .width(min: 100, ideal: 116, max: 140)
            TableColumn("Time") { row in Text(row.music.duration).monospacedDigit().foregroundStyle(.secondary) }
                .width(min: 50, ideal: 64, max: 80)
        }
        .contextMenu(forSelectionType: Int.self) { ids in
            if let first = ids.min() {
                Button("Play") { player.play(tracks, startAt: first, context: context) }
                playlistActions(ids)
            }
        } primaryAction: { ids in
            if let first = ids.min() { player.play(tracks, startAt: first, context: context) }
        }
        // Rows are numbered by position: a new order must not keep the old selection.
        .onChange(of: tracks) { selection.removeAll() }
    }

    /// Adding the chosen songs to a playlist on this Mac, or taking them out of one.
    @ViewBuilder
    private func playlistActions(_ ids: Set<Int>) -> some View {
        let chosen = ids.sorted().filter(tracks.indices.contains).map { tracks[$0] }
        if !model.local.all.isEmpty { Divider() }
        ForEach(model.local.all) { playlist in
            if context?.id == playlist.id {
                Button("Remove from \(playlist.name)", role: .destructive) { model.removeRows(ids, of: tracks, from: playlist.id) }
            } else {
                if !chosen.allSatisfy(playlist.contains) {
                    Button("Add to \(playlist.name)") { model.local.add(chosen, to: playlist.id) }
                }
                if chosen.contains(where: playlist.contains) {
                    Button("Remove from \(playlist.name)", role: .destructive) { model.local.remove(chosen, from: playlist.id) }
                }
            }
        }
    }
}
