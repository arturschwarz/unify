import SwiftUI

/// Tracks of a page; double-click (or Return) plays from that row, with the rest of the list queued.
struct TrackTable: View {
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var model
    let tracks: [Music]
    /// The playlist the tracks belong to, when they are one.
    var context: Music?
    /// While a search narrows the list: where each track shown is in the whole list, so rows keep their
    /// numbers and removing a row takes out the right song.
    var places: [Int]?
    /// The whole list as ordered, when [tracks] is part of it.
    var listed: [Music]?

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
                    Text("\((places?[row.id] ?? row.id) + 1)").foregroundStyle(.secondary).monospacedDigit().rowForeground()
                }
            }
            .width(36)
            TableColumn("Title") { row in
                HStack(spacing: 12) {
                    Artwork(url: row.music.imageURL, size: 44).sourceBadge(row.music.source, artwork: 44)
                    HStack(spacing: 6) {
                        Text(row.music.title).lineLimit(1)
                            .fontWeight(player.current == row.music ? .semibold : .regular)
                        DownloadedTrackMark(trackID: row.music.id, downloaded: downloaded[row.music.id] != nil,
                                            localFile: row.music.isLocalFile)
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
            TableColumn("") { row in LikeButton(model: model, music: row.music) }
                .width(30)
            TableColumn("Time") { row in Text(row.music.duration).monospacedDigit().foregroundStyle(.secondary).rowForeground() }
                .width(min: 50, ideal: 64, max: 80)
        }
        // The page's ground shows through, not the table's own. Rows have no striped, rounded bands and
        // no lines between them.
        .alternatingRowBackgrounds(.disabled)
        .scrollContentBackground(.hidden)
        .overlay(alignment: .topLeading) { RowSeparatorRemover().frame(width: 1, height: 1).allowsHitTesting(false) }
        .contextMenu(forSelectionType: Int.self) { ids in
            if let first = ids.min() {
                Button("Play") { player.play(tracks, startAt: first, context: context) }
                Button("Add to Queue") {
                    player.addToQueue(ids.sorted().filter(tracks.indices.contains).map { tracks[$0] })
                }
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
    /// An audio file on this Mac: always shown as downloaded.
    var localFile = false
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let downloads = Downloads.shared
        if downloaded || localFile {
            Image(systemName: "arrow.down.circle.fill")
                .font(.caption)
                .foregroundStyle(prominence == .increased
                    ? (Theme.selectionIsLight ? Theme.onAccent : Theme.onSelection)
                    : Theme.ink)
                .help(localFile ? "A file on this Mac: plays from there" : "Downloaded: plays from this Mac")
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
        let files = chosen.filter(\.isLocalFile)
        Divider()
        Button("Add to Playlist…") { model.addingToPlaylist = PlaylistAddition(tracks: chosen) }
        if !files.isEmpty {
            Button("Show in Finder") {
                let urls = files.compactMap { LocalFiles.shared.url(for: $0.id) }
                if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            }
        }
        // A folder's songs are what is in it on disk; only songs added on their own are taken out one by one.
        if context?.id == LocalFileIDs.addedFiles, !files.isEmpty {
            Button("Remove from Local Audio Files…", role: .destructive) { model.localFilesToRemove = files }
        }
        if let context, model.local.playlist(context.id) != nil {
            Button("Remove from \(context.title)", role: .destructive) {
                model.removeRows(Set(ids.map { places?[$0] ?? $0 }), of: listed ?? tracks, from: context.id)
            }
        }
    }
}

/// Hides the lines AppKit draws between the rows of the table beside it, which SwiftUI's `Table` has no
/// setting for. Each row view holds a separator view; it is made transparent (AppKit shows and hides it
/// itself) in every row there is, again whenever rows may have been made: on scrolling, resizing, a
/// new selection and each update. Should the view be named otherwise one day, the lines come back.
private struct RowSeparatorRemover: NSViewRepresentable {
    func makeNSView(context: Context) -> Remover { Remover() }
    func updateNSView(_ view: Remover, context: Context) { view.hideSoon() }
    static func dismantleNSView(_ view: Remover, coordinator: ()) { view.stop() }

    final class Remover: NSView {
        private weak var table: NSTableView?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stop() } else { hideSoon() }
        }

        func stop() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        /// After the current layout pass, when the rows exist.
        func hideSoon() {
            DispatchQueue.main.async { [weak self] in self?.hide() }
        }

        private func hide() {
            guard window != nil else { return }
            if table == nil, let found = nearestTable() { watch(found) }
            table?.enumerateAvailableRowViews { row, _ in
                for view in row.subviews where String(describing: type(of: view)).contains("RowSeparator") {
                    view.alphaValue = 0
                }
            }
        }

        private func watch(_ table: NSTableView) {
            self.table = table
            let center = NotificationCenter.default
            var sources: [(Notification.Name, Any?)] = [
                (NSTableView.selectionDidChangeNotification, table),
                (NSView.frameDidChangeNotification, table),
            ]
            if let clip = table.enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                sources.append((NSView.boundsDidChangeNotification, clip))
            }
            for (name, object) in sources {
                observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.hide()
                        self?.hideSoon()
                    }
                })
            }
        }

        private func nearestTable() -> NSTableView? {
            var level: NSView? = superview
            for _ in 0..<8 {
                guard let current = level else { return nil }
                if let table = Self.find(in: current) { return table }
                level = current.superview
            }
            return nil
        }

        private static func find(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews {
                if let table = find(in: child) { return table }
            }
            return nil
        }
    }
}
