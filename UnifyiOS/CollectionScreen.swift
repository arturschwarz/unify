import SwiftUI

/// A playlist, a list of likes or a folder of audio files: its cover and buttons, then its songs in
/// the chosen order. A tap on a song plays the list from there.
struct CollectionScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    let item: SidebarItem

    @State private var loaded = TrackList()
    @State private var loading = false
    @State private var error: String?
    @State private var query = ""

    private var order: Binding<TrackOrder> {
        Binding(get: { model.order(for: item) }, set: { model.setOrder($0, for: item) })
    }

    private var local: Music? {
        if case .playlist(let playlist) = item, playlist.source == .local { return playlist }
        return nil
    }

    private var folder: String? {
        if case .localFolder(let id) = item { return id }
        return nil
    }

    /// A folder added to Unify (not Added Files): its songs are what is in it on disk.
    private var diskFolder: String? { folder.flatMap { $0 == LocalFileIDs.addedFiles ? nil : $0 } }

    var body: some View {
        let list = model.cachedList(for: item) ?? loaded
        let ordered = list.ordered(order.wrappedValue)
        // The songs shown: all of them, or those the search finds, with their places in the whole list.
        let places = TrackSearch.places(in: ordered, matching: query)
        let tracks = places.map { ordered[$0] }
        let filtering = places.count != ordered.count || !query.trimmed.isEmpty
        let context = model.context(for: item)
        List {
            header(list: list, count: filtering ? "\(tracks.count) of \(formatSongCount(ordered.count))" : formatSongCount(ordered.count),
                   tracks: tracks, context: context)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
                .listRowSeparator(.hidden)
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red).listRowSeparator(.hidden)
            }
            if folder != nil, ordered.isEmpty, !loading {
                ContentUnavailableView {
                    Label(diskFolder != nil ? "No Audio Files" : "No Added Files", systemImage: diskFolder != nil ? "folder" : "music.note")
                } description: {
                    Text(diskFolder != nil
                         ? "This folder holds no songs that can play on this iPhone."
                         : "Add songs or folders from the Files app in the Library: they play without a connection.")
                }
                .listRowSeparator(.hidden)
            } else if filtering, tracks.isEmpty {
                ContentUnavailableView.search(text: query.trimmed).listRowSeparator(.hidden)
            }
            ForEach(Array(tracks.enumerated()), id: \.offset) { index, music in
                TrackRow(music: music) {
                    removeAction(music, place: places[index])
                }
                .onTapGesture { player.play(tracks, startAt: index, context: context) }
                .trackSwipeActions(music)
            }
        }
        .listStyle(.plain)
        .navigationTitle(model.title(of: item))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search in List")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
        }
        .refreshable { await refresh() }
        .task {
            // An added folder is searched again each time its page opens.
            if let diskFolder {
                loading = true
                await model.rescanLocalFolder(diskFolder)
                loading = false
            }
            await load(reload: false)
        }
        // A playlist deleted (here or in the Library) leaves its page.
        .onChange(of: local.map { model.local.playlist($0.id) == nil } ?? false) { _, gone in
            if gone { dismiss() }
        }
    }

    private func header(list: TrackList, count: String, tracks: [Music], context: Music?) -> some View {
        VStack(spacing: 12) {
            PageArt(item: item, size: 220, fallback: playlistCover(from: list.tracks))
                .sourceBadge(context?.source, artwork: 220)
                .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
            VStack(spacing: 4) {
                Text(model.title(of: item)).font(.title2.bold()).multilineTextAlignment(.center)
                let subtitle = model.subtitle(of: item)
                if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                Text(loading && list.tracks.isEmpty ? "Loading…" : count).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 18) {
                if model.canDownload(item) {
                    DownloadButton(item: item, title: model.title(of: item))
                } else {
                    Color.clear.frame(width: 32, height: 32)
                }
                Spacer()
                Button {
                    player.play(tracks, startAt: 0, context: context, shuffled: true)
                } label: {
                    Image(systemName: "shuffle")
                }
                .buttonStyle(CircleIconButtonStyle(size: 44, filled: true))
                .disabled(tracks.isEmpty)
                .accessibilityLabel("Shuffle")
                Button {
                    player.play(tracks, startAt: 0, context: context)
                } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(AccentCircleButtonStyle(size: 56))
                .disabled(tracks.isEmpty)
                .accessibilityLabel("Play")
            }
            .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity)
    }

    /// The order, and the list's own actions.
    private var moreMenu: some View {
        Menu {
            Picker("Order", selection: order) {
                ForEach(TrackOrder.listOrders, id: \.self) { Text($0.label).tag($0) }
                ForEach(TrackColumn.allCases) { column in
                    Text("\(column.label) (A to Z)").tag(TrackOrder.column(column, ascending: true))
                }
            }
            .pickerStyle(.menu)
            if let local {
                Divider()
                Button("Rename…", systemImage: "pencil") { model.playlistToRename = model.local.playlist(local.id)?.music ?? local }
                if let csv = model.playlistCSV(local.id) {
                    ShareLink(item: CSVFile(name: csv.fileName, text: csv.text), preview: SharePreview(csv.name)) {
                        Label("Export as CSV…", systemImage: "square.and.arrow.up")
                    }
                }
                Button("Delete Playlist…", systemImage: "trash", role: .destructive) { model.playlistToRemove = local }
            } else if diskFolder != nil {
                Divider()
                Button("Remove Folder…", systemImage: "trash", role: .destructive) { model.localFolderToRemove = model.context(for: item) }
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
    }

    /// How a song leaves this list: out of a local playlist, or out of Unify for an audio file.
    @ViewBuilder
    private func removeAction(_ music: Music, place: Int) -> some View {
        if let local {
            Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                model.removeRows([place], from: local.id)
            }
        } else if folder != nil, music.isLocalFile {
            Button("Remove from Unify…", systemImage: "trash", role: .destructive) { model.localFilesToRemove = [music] }
        }
    }

    private func refresh() async {
        if let diskFolder {
            await model.rescanLocalFolder(diskFolder)
        } else if folder == nil, local == nil {
            await load(reload: true)
        }
    }

    private func load(reload: Bool) async {
        if !reload, let known = model.cachedList(for: item) {
            loaded = known
            error = nil
            return
        }
        loading = true
        error = nil
        defer { loading = false }
        do {
            loaded = try await model.trackList(for: item, reload: reload)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// A song in a list: its cover and where it comes from, its title and artists, and a menu of what
/// can be done with it. Highlighted while it plays.
struct TrackRow<Extra: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let music: Music
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        let current = player.current == music
        HStack(spacing: 12) {
            Artwork(url: music.imageURL, size: 48)
                .sourceBadge(music.source, artwork: 48)
                .overlay {
                    if current {
                        Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                            .font(.callout)
                            .foregroundStyle(Theme.accent)
                            .frame(width: 48, height: 48)
                            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: Artwork.cornerRadius(for: 48)))
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(music.title)
                    .lineLimit(1)
                    .fontWeight(current ? .semibold : .regular)
                    .foregroundStyle(current ? Theme.ink : Theme.text)
                HStack(spacing: 4) {
                    if Downloads.shared.manifest.tracks[music.id] != nil {
                        Image(systemName: "arrow.down.circle.fill").font(.caption2).foregroundStyle(Theme.ink)
                    }
                    Text(music.subtitle.isEmpty ? music.source.label : music.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Menu {
                TrackMenuItems(music: music)
                extra()
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("More")
        }
        .contentShape(Rectangle())
        .contextMenu {
            TrackMenuItems(music: music)
            extra()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

extension TrackRow where Extra == EmptyView {
    init(music: Music) {
        self.init(music: music) { EmptyView() }
    }
}

/// What can be done with a song wherever it is listed.
struct TrackMenuItems: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let music: Music

    var body: some View {
        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue([music]) }
        Button("Add to Playlist…", systemImage: "text.badge.plus") { model.addingToPlaylist = PlaylistAddition(tracks: [music]) }
        if model.canLike(music) {
            let liked = model.isLiked(music)
            let list = model.likesListName(music.source)
            Button(liked ? "Remove from \(list)" : "Add to \(list)", systemImage: liked ? "heart.slash" : "heart") {
                model.toggleLike(music)
            }
        }
        ForEach(music.artistNames, id: \.self) { name in
            Button("Go to \(name)", systemImage: "music.microphone") { model.openArtist(name, of: music) }
        }
    }
}

extension View {
    /// A swipe to the right adds the song to the queue, one to the left likes it.
    func trackSwipeActions(_ music: Music) -> some View { modifier(TrackSwipeActions(music: music)) }
}

private struct TrackSwipeActions: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let music: Music

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading) {
                Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue([music]) }
                    .tint(Theme.accentDeep)
            }
            .swipeActions(edge: .trailing) {
                if model.canLike(music) {
                    let liked = model.isLiked(music)
                    Button(liked ? "Unlike" : "Like", systemImage: liked ? "heart.slash" : "heart") { model.toggleLike(music) }
                        .tint(.pink)
                }
                Button("Add to Playlist", systemImage: "text.badge.plus") { model.addingToPlaylist = PlaylistAddition(tracks: [music]) }
                    .tint(.indigo)
            }
    }
}
