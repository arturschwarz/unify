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
        // Read here, so each song that finishes downloading redraws the rows with its mark at once.
        let downloaded = Downloads.shared.manifest.tracks
        Table(rows, selection: $selection) {
            TableColumn("") { row in
                if player.current == row.music {
                    NowPlayingMark(playing: player.isPlaying)
                } else {
                    Text("\(row.id + 1)").foregroundStyle(.secondary).monospacedDigit().rowForeground()
                }
            }
            .width(36)
            TableColumn("Title") { row in
                HStack(spacing: 12) {
                    Artwork(url: row.music.imageURL, size: 44)
                    HStack(spacing: 6) {
                        Text(row.music.title).lineLimit(1)
                            .fontWeight(player.current == row.music ? .semibold : .regular)
                        DownloadedTrackMark(trackID: row.music.id, downloaded: downloaded[row.music.id] != nil)
                    }
                }
                .padding(.vertical, 4)
                .rowForeground()
            }
            .width(min: 160, ideal: 240)
            TableColumn("Artist") { row in Text(row.music.subtitle).lineLimit(1).foregroundStyle(.secondary).rowForeground() }
            TableColumn("Album") { row in Text(row.music.album).lineLimit(1).foregroundStyle(.secondary).rowForeground() }
            TableColumn("Source") { row in Text(row.music.source.label).foregroundStyle(.secondary).rowForeground() }
                .width(min: 100, ideal: 116, max: 140)
            TableColumn("Time") { row in Text(row.music.duration).monospacedDigit().foregroundStyle(.secondary).rowForeground() }
                .width(min: 50, ideal: 64, max: 80)
        }
        // The page's ground shows through, not the table's own.
        .scrollContentBackground(.hidden)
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

    /// A small mark after a song's title when it is on this Mac (it plays from there, wherever it is
/// listed), or a ring while it is being downloaded. In the theme's lime, or the selected row's text
/// colour.
private struct DownloadedTrackMark: View {
    let trackID: String
    let downloaded: Bool
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let downloads = Downloads.shared
        if downloaded {
            Image(systemName: "arrow.down.circle.fill")
                .font(.caption)
                .foregroundStyle(prominence == .increased
                    ? (Theme.selectionIsLight ? Theme.onAccent : Theme.onSelection)
                    : Theme.ink)
                .help("Downloaded: plays from this Mac")
                .accessibilityLabel("Downloaded")
        } else if let share = downloads.share(of: trackID) {
            ProgressRing(fraction: share)
                .scaleEffect(0.8)
                .help("Downloading")
                .accessibilityLabel("Downloading")
        }
    }
}

/// The speaker by the track that plays: in the theme's lime, or the selected row's text colour.
private struct NowPlayingMark: View {
    let playing: Bool
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Image(systemName: playing ? "speaker.wave.2.fill" : "speaker.fill")
            .foregroundStyle(prominence == .increased
                ? (Theme.selectionIsLight ? Theme.onAccent : Theme.onSelection)
                : Theme.ink)
    }
}

/// Adding the chosen songs to a playlist on this Mac (chosen in a sheet), or taking them out of the
    /// local playlist this page shows.
    @ViewBuilder
    private func playlistActions(_ ids: Set<Int>) -> some View {
        let chosen = ids.sorted().filter(tracks.indices.contains).map { tracks[$0] }
        Divider()
        Button("Add to Playlist…") { model.addingToPlaylist = PlaylistAddition(tracks: chosen) }
        if let context, model.local.playlist(context.id) != nil {
            Button("Remove from \(context.title)", role: .destructive) { model.removeRows(ids, of: tracks, from: context.id) }
        }
    }
}
