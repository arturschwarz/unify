import SwiftUI
import UniformTypeIdentifiers

/// The window: its header (window buttons, then search and account on the right), the sidebar and page, and a full-width
/// mini player. The large player covers everything under the header when open.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var newPlaylistName = ""
    @State private var renamedPlaylistName = ""
    @AppStorage(Preferences.sidebarWidth) private var sidebarWidth = ContentView.sidebarWidths.ideal
    /// Saves the width once a resize has settled, not at each step of the drag.
    @State private var savingWidth: Task<Void, Never>?
    /// Whether the saved width was given back to the split view, so the width it starts with is not saved.
    @State private var restoredWidth = false
    /// Where the page starts in the window: the header's back button lines up with it.
    @State private var pageLeft: CGFloat?

    static let sidebarWidths = (min: 220.0, ideal: 260.0, max: 340.0)

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HSplitView {
                SidebarView(selection: $model.selection)
                    .frame(minWidth: Self.sidebarWidths.min, idealWidth: Self.sidebarWidths.ideal,
                           maxWidth: Self.sidebarWidths.max, maxHeight: .infinity)
                    // HSplitView starts its first pane at the smallest width and keeps no position of its
                    // own, so the saved one is given to the split view under it.
                    .background(SplitViewFinder { split in
                        guard !restoredWidth else { return }
                        restoredWidth = true
                        let width = min(max(sidebarWidth, Self.sidebarWidths.min), Self.sidebarWidths.max)
                        split.setPosition(width, ofDividerAt: 0)
                    })
                    .onGeometryChange(for: Double.self) { $0.size.width.rounded() } action: { width in
                        guard restoredWidth else { return }
                        savingWidth?.cancel()
                        savingWidth = Task {
                            try? await Task.sleep(for: .milliseconds(500))
                            if !Task.isCancelled, width != sidebarWidth { sidebarWidth = width }
                        }
                    }
                DetailView(item: model.selection ?? .home)
                    .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                    // The main view fills the window from its top left, so this is the page's place in it.
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX.rounded() } action: { pageLeft = $0 }
            }
            PlayerBar { model.setNowPlaying(true) }
        }
        .background { VideoLoader() }
        .overlay {
            if model.nowPlayingShown {
                NowPlayingView()
                    .transition(.move(edge: .bottom))
            }
        }
        .overlay {
            if model.videoFullScreen {
                FullScreenVideoView()
                    .transition(.opacity)
            }
        }
        .overlay {
            if model.onboarding {
                OnboardingView()
                    .transition(.opacity)
            }
        }
        .overlay {
            if let changelog = Updater.shared.changelog, !model.onboarding {
                ChangelogView(version: changelog.version, notes: changelog.notes)
                    .transition(.opacity)
            }
        }
        .toolbar(model.videoFullScreen || model.onboarding ? .hidden : .automatic, for: .windowToolbar)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            model.windowLeftFullScreen()
        }
        // Going full screen, the window shows its header again once the move ends, after SwiftUI hid it
        // for the video: it is hidden once more then.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { notification in
            if model.videoFullScreen { (notification.object as? NSWindow)?.toolbar?.isVisible = false }
        }
        .toolbar {
            // An empty middle splits the toolbar in two, so the controls go to the right edge: without one,
            // every item lines up after the window buttons.
            if #available(macOS 26, *) {
                // From macOS 26 toolbar items sit on a shared glass background; these draw their own, and
                // the empty one would show as a line.
                ToolbarItem(placement: .navigation) { BackButton(pageLeft: pageLeft) }
                    .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }
                    .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .primaryAction) { HeaderControls() }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .navigation) { BackButton(pageLeft: pageLeft) }
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }
                ToolbarItem(placement: .primaryAction) { HeaderControls() }
            }
        }
        // The header has no ground of its own: the sidebar's and the page's reach up to the top of the window.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .fileImporter(isPresented: $model.importingPlaylist, allowedContentTypes: [.commaSeparatedText, .plainText],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files): model.importPlaylists(from: files)
            case .failure(let error): model.notice = Notice(title: "Import Failed", message: error.localizedDescription)
            }
        }
        .alert(model.notice?.title ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }),
               presenting: model.notice) { _ in
            Button("OK", role: .cancel) {}
        } message: { notice in
            Text(notice.message)
        }
        .confirmationDialog("Delete “\(model.playlistToRemove?.title ?? "")”?",
                            isPresented: Binding(get: { model.playlistToRemove != nil }, set: { if !$0 { model.playlistToRemove = nil } }),
                            presenting: model.playlistToRemove) { playlist in
            Button("Delete Playlist", role: .destructive) { model.removeLocalPlaylist(playlist.id) }
        } message: { _ in
            Text("It is removed from this Mac. If it came from a CSV file, that file is not touched.")
        }
        .confirmationDialog(model.localFilesToRemove?.count == 1 ? "Remove “\(model.localFilesToRemove?.first?.title ?? "")” from Unify?"
                                : "Remove \(model.localFilesToRemove?.count ?? 0) files from Unify?",
                            isPresented: Binding(get: { model.localFilesToRemove != nil }, set: { if !$0 { model.localFilesToRemove = nil } }),
                            presenting: model.localFilesToRemove) { files in
            Button("Remove", role: .destructive) { model.removeLocalFiles(files) }
        } message: { _ in
            Text("They are taken out of Local Audio Files and your local playlists. The files stay on this Mac.")
        }
        .confirmationDialog("Remove the folder “\(model.localFolderToRemove?.title ?? "")” from Unify?",
                            isPresented: Binding(get: { model.localFolderToRemove != nil }, set: { if !$0 { model.localFolderToRemove = nil } }),
                            presenting: model.localFolderToRemove) { folder in
            Button("Remove Folder", role: .destructive) { model.removeLocalFolder(folder.id) }
        } message: { _ in
            Text("Its songs are taken out of Local Audio Files and your local playlists. The folder and its files stay on this Mac.")
        }
        .sheet(item: $model.addingToPlaylist) { addition in
            AddToPlaylistView(addition: addition)
        }
        .alert("New Playlist", isPresented: $model.creatingPlaylist) {
            TextField("Name", text: $newPlaylistName)
            Button("Create") { model.createLocalPlaylist(named: newPlaylistName) }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A playlist kept on this Mac. Add songs to it from any list with the context menu.")
        }
        .onChange(of: model.creatingPlaylist) { _, asking in
            if asking { newPlaylistName = "" }
        }
        .alert("Rename Playlist", isPresented: Binding(get: { model.playlistToRename != nil }, set: { if !$0 { model.playlistToRename = nil } }),
               presenting: model.playlistToRename) { playlist in
            TextField("Name", text: $renamedPlaylistName)
            Button("Rename") { model.renameLocalPlaylist(playlist.id, to: renamedPlaylistName) }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: model.playlistToRename?.id) { _, id in
            if let id { renamedPlaylistName = model.local.playlist(id)?.name ?? "" }
        }
    }
}

/// Hands over the AppKit split view this view sits in, once it is in a window.
private struct SplitViewFinder: NSViewRepresentable {
    let found: (NSSplitView) -> Void

    func makeNSView(context: Context) -> FinderView { FinderView(found: found) }
    func updateNSView(_ view: FinderView, context: Context) {}

    final class FinderView: NSView {
        let found: (NSSplitView) -> Void

        init(found: @escaping (NSSplitView) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // After this layout pass, so the split view has its panes.
            DispatchQueue.main.async { [weak self] in
                var view = self?.superview
                while let current = view, !(current is NSSplitView) { view = current.superview }
                if let split = view as? NSSplitView { self?.found(split) }
            }
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?
    /// The sections showing all their playlists; the others show the first few.
    @State private var expanded: Set<SidebarSection> = []
    /// A section being dragged by its title. The list itself does not animate sections changing
    /// places, so while it lasts a layer of cards covers the sections: the dragged one follows the
    /// pointer and the others slide to where the drop would leave them.
    @State private var reorder: SectionReorder?
    /// Where the list and the first section's title are in the window, to place that layer.
    @State private var listFrame: CGRect = .zero
    @State private var firstTitleY: CGFloat = 0
    /// What the pointer is over, and what it went down on until the button is let go. Clicks are left to
    /// the list (a gesture on a row would take selection from it), so presses are seen as they pass.
    @State private var hovered: SidebarTarget?
    @State private var pressed: SidebarTarget?
    @State private var mouseMonitor: Any?

    var body: some View {
        List(selection: $selection) {
            interactiveRow(.home) { Label("Home", systemImage: "house") }

            ForEach(shownSections) { section in
                Section {
                    content(of: section)
                } header: {
                    header(of: section)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.raised)
        .environment(\.sidebarRowSize, .large)
        // A double-click (the primary action) plays the whole list.
        .contextMenu(forSelectionType: SidebarItem.self) { items in
            if let item = items.first, item.isCollection {
                Button("Play") { model.play(item) }
                Button("Shuffle") { model.play(item, shuffled: true) }
                if case .playlist(let playlist) = item, playlist.source == .local {
                    Divider()
                    Button("Rename…") { model.playlistToRename = playlist }
                    Button("Export as CSV…") { model.exportPlaylist(playlist.id) }
                    Divider()
                    Button("Delete Playlist…", role: .destructive) { model.playlistToRemove = playlist }
                }
                if case .localFolder(let id) = item, id != LocalFileIDs.addedFiles {
                    Divider()
                    Button("Show in Finder") {
                        if let url = LocalFiles.shared.url(ofFolder: id) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Button("Search the Folder Again") { Task { await model.rescanLocalFolder(id) } }
                    Button("Remove Folder…", role: .destructive) { model.localFolderToRemove = LocalFiles.shared.music(of: id) }
                }
            }
        } primaryAction: { items in
            if let item = items.first { model.play(item) }
        }
        .overlay(alignment: .bottom) {
            if model.loadingLibraries { ProgressView().controlSize(.small).padding(8) }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { listFrame = $0 }
        .overlay {
            if let reorder {
                SectionReorderLayer(reorder: reorder, detail: detail(of:))
                    .transition(.opacity)
            }
        }
        .onAppear(perform: watchPresses)
        .onDisappear {
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
            mouseMonitor = nil
        }
    }

    // MARK: Hover and press

    /// Notes a press on what the pointer is over, and lets it go with the button.
    private func watchPresses() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard let target = hovered else { return event }
            withAnimation(.easeOut(duration: 0.08)) { pressed = target }
            // The list follows the mouse itself while it is down, so the release is watched for.
            Task { @MainActor in
                while NSEvent.pressedMouseButtons & 1 != 0 { try? await Task.sleep(for: .milliseconds(30)) }
                withAnimation(.easeOut(duration: 0.15)) { if pressed == target { pressed = nil } }
            }
            return event
        }
    }

    private func hover(_ target: SidebarTarget, _ inside: Bool) {
        withAnimation(.easeOut(duration: 0.12)) {
            if inside { hovered = target } else if hovered == target { hovered = nil }
        }
    }

    /// The tint behind something the pointer is over, deeper while it is pressed.
    private func highlight(_ target: SidebarTarget) -> Color {
        Color.primary.opacity(pressed == target ? 0.16 : hovered == target ? 0.07 : 0)
    }

    /// A row of the list with the hover tint behind it and a slight give when pressed. The selection
    /// is drawn over the tint.
    private func interactiveRow<Content: View>(_ item: SidebarItem, @ViewBuilder content: () -> Content) -> some View {
        rowFeedback(.item(item), content: content).tag(item)
    }

    private func rowFeedback<Content: View>(_ target: SidebarTarget, @ViewBuilder content: () -> Content) -> some View {
        content()
            .rowForeground()
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .scaleEffect(pressed == target ? 0.97 : 1, anchor: .leading)
            .onHover { hover(target, $0) }
            .listRowBackground(
                RoundedRectangle(cornerRadius: 6)
                    .fill(highlight(target))
                    .padding(.horizontal, 10)
            )
    }

    /// The sections shown, in the saved order.
    private var shownSections: [SidebarSection] {
        model.sidebarSections.filter(model.shownSidebarSections.contains)
    }

    @ViewBuilder
    private func content(of section: SidebarSection) -> some View {
        switch section {
        case .spotify:
            row("Liked Songs", item: .spotifyLiked) { SymbolTile(symbol: "heart.fill", colors: [.purple, .blue]) }
            playlists(model.spotifyPlaylists, in: .spotify, error: model.libraryErrors[.spotify])
        case .youtubeMusic:
            playlists(model.youtubePlaylists, in: .youtubeMusic, error: model.libraryErrors[.youtubeMusic])
        case .soundCloud:
            row("Likes", item: .soundCloudLikes) { SymbolTile(symbol: "heart.fill", colors: [.orange, .red]) }
            playlists(model.soundCloudPlaylists, in: .soundCloud, error: model.libraryErrors[.soundCloud])
        case .local:
            playlists(model.local.all.map(\.music), in: .local, error: nil)
        case .files:
            // Added Files once it has songs, or while there is nothing else to show.
            let files = LocalFiles.shared
            if !files.files(in: LocalFileIDs.addedFiles).isEmpty || files.folders.isEmpty {
                row(LocalFiles.addedFilesName, item: .localFolder(LocalFileIDs.addedFiles)) { SymbolTile.localFolder(LocalFileIDs.addedFiles) }
            }
            ForEach(files.folders) { folder in
                row(folder.name, item: .localFolder(folder.id)) { SymbolTile.localFolder(folder.id) }
            }
        }
    }

    /// A section's title, which can be dragged onto another section; its menu moves it too.
    private func header(of section: SidebarSection) -> some View {
        let shown = shownSections
        let target = SidebarTarget.header(section)
        return HStack(spacing: 6) {
            Text(section.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(hovered == target || pressed == target ? .primary : .secondary)
            Spacer(minLength: 4)
            // Shows that the title can be dragged.
            Image(systemName: "line.3.horizontal")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                // As wide as the "+" button, so both symbols keep the same room on their right.
                .frame(width: SidebarIconButtonStyle.size, height: SidebarIconButtonStyle.size)
                .opacity(hovered == target ? 1 : 0)
            if section == .local {
                Button { model.creatingPlaylist = true } label: {
                    Image(systemName: "plus").font(.body.weight(.medium))
                }
                .buttonStyle(SidebarIconButtonStyle())
                .help("New Playlist")
            } else if section == .files {
                Button {
                    LocalFilePanel.choose(message: "Choose folders to add to Local Audio Files, or songs for Added Files.") { urls in
                        model.addLocalFiles(urls)
                    }
                } label: {
                    Image(systemName: "plus").font(.body.weight(.medium))
                }
                .buttonStyle(SidebarIconButtonStyle())
                .help("Add Folders or Files…")
            }
        }
            .padding(.vertical, 3)
            .padding(.leading, 4)
            // Ends with the rows' highlight, leaving the "+" a little room on its right.
            .padding(.trailing, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(highlight(target)))
            .padding(.leading, -4)
            .padding(.trailing, 8)
            .scaleEffect(pressed == target ? 0.98 : 1, anchor: .leading)
            .contentShape(Rectangle())
            .onHover { hover(target, $0) }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { y in
                if section == shownSections.first { firstTitleY = y }
            }
            .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .onChanged { drag(section, y: $0.location.y) })
            .contextMenu {
                Button("Move Up") { model.moveSidebarSection(section, by: .up) }
                    .disabled(section == shown.first)
                Button("Move Down") { model.moveSidebarSection(section, by: .down) }
                    .disabled(section == shown.last)
                Divider()
                Button("Move to Top") { model.moveSidebarSection(section, to: .up) }
                    .disabled(section == shown.first)
                Button("Move to Bottom") { model.moveSidebarSection(section, to: .down) }
                    .disabled(section == shown.last)
                // Local playlists and files belong to no account.
                if section != .local, section != .files {
                    Divider()
                    Button("Account Settings…") { model.open(.accounts) }
                }
            }
    }

    /// The gesture only tells that a drag began: the list takes the mouse over after its first change,
    /// so from there the pointer is followed until the button is let go.
    private func drag(_ section: SidebarSection, y: CGFloat) {
        guard reorder == nil else { return }
        let shown = shownSections
        // The cards start where the titles do, so the sections above stay in view; never above the list.
        let top = max(firstTitleY - listFrame.minY, SectionReorderLayer.padding)
        withAnimation(.easeOut(duration: 0.15)) {
            reorder = SectionReorder(sections: shown, dragged: section, top: top, pointer: y - listFrame.minY)
        }
        // `y` is in the window, top down; the pointer's screen position goes bottom up on the same scale.
        let startScreenY = NSEvent.mouseLocation.y
        Task { @MainActor in
            while NSEvent.pressedMouseButtons & 1 != 0 {
                follow(y + startScreenY - NSEvent.mouseLocation.y - listFrame.minY)
                try? await Task.sleep(for: .milliseconds(16))
            }
            finishDragging()
        }
    }

    /// The dragged card follows the pointer at once; the others slide when its place changes.
    private func follow(_ pointer: CGFloat) {
        guard let current = reorder else { return }
        let order = current.ordered(at: current.slot(at: pointer))
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { reorder?.pointer = pointer }
        if order != current.sections {
            withAnimation(.snappy(duration: 0.25)) { reorder?.sections = order }
        }
    }

    private func finishDragging() {
        guard let reorder else { return }
        var order = model.sidebarSections
        for (index, section) in reorder.sections.enumerated() {
            order = SidebarSection.placing(section, at: index, in: order, shown: model.shownSidebarSections)
        }
        model.setSidebarSections(order)
        withAnimation(.easeOut(duration: 0.15)) { self.reorder = nil }
    }

    /// What a card says under its title.
    private func detail(of section: SidebarSection) -> String {
        let count = switch section {
        case .spotify: model.spotifyPlaylists.count
        case .youtubeMusic: model.youtubePlaylists.count
        case .soundCloud: model.soundCloudPlaylists.count
        case .local: model.local.all.count
        case .files: LocalFiles.shared.folders.count
        }
        if section == .files { return count == 1 ? "1 folder" : "\(count) folders" }
        return count == 1 ? "1 playlist" : "\(count) playlists"
    }

    private func row<Icon: View>(_ title: String, item: SidebarItem, @ViewBuilder icon: @escaping () -> Icon) -> some View {
        interactiveRow(item) {
            HStack {
                SidebarRow(title: title, icon: icon)
                Spacer(minLength: 4)
                if model.startingPlayback == item {
                    ProgressView().controlSize(.small)
                } else if let key = model.cacheKey(item) {
                    DownloadMark(key: key)
                }
            }
        }
    }

    /// A section's playlists: the first few, then a button to show the rest (and to fold them again).
    @ViewBuilder
    private func playlists(_ items: [Music], in section: SidebarSection, error: String?) -> some View {
        let isExpanded = expanded.contains(section)
        if let error {
            Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(3)
        }
        ForEach(isExpanded ? items : Array(items.prefix(Self.collapsedPlaylistCount))) { playlist in
            row(playlist.title, item: .playlist(playlist)) { CoverArt(urls: model.cover(for: playlist), size: sidebarArtworkSize) }
        }
        if items.count > Self.collapsedPlaylistCount {
            // The tint goes on the row itself: the list does not read it from a button's label.
            rowFeedback(.showMore(section)) {
                Button {
                    if isExpanded { expanded.remove(section) } else { expanded.insert(section) }
                } label: {
                    SidebarRow(title: isExpanded ? "Show Less" : "Show More") {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private static let collapsedPlaylistCount = 3
}

/// Something in the sidebar that answers the pointer.
enum SidebarTarget: Hashable {
    case item(SidebarItem)
    case header(SidebarSection)
    case showMore(SidebarSection)
}

/// A small symbol button: a round tint while the pointer is over it, deeper and a little smaller
/// while it is pressed.
struct SidebarIconButtonStyle: ButtonStyle {
    static let size: CGFloat = 22

    func makeBody(configuration: Configuration) -> some View {
        IconButton(configuration: configuration)
    }

    private struct IconButton: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(hovered || configuration.isPressed ? .primary : .secondary)
                .frame(width: SidebarIconButtonStyle.size, height: SidebarIconButtonStyle.size)
                .background(Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovered ? 0.08 : 0)))
                .scaleEffect(configuration.isPressed ? 0.88 : 1)
                .contentShape(Circle())
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// A drag of a sidebar section in progress, in the layer's coordinates.
struct SectionReorder {
    /// The sections shown, in the order the drop would leave them.
    var sections: [SidebarSection]
    let dragged: SidebarSection
    /// Where the first card starts.
    let top: CGFloat
    /// Where the pointer is, top down.
    var pointer: CGFloat

    /// The place among the cards the pointer is over, from the first to the last.
    func slot(at y: CGFloat) -> Int {
        let slot = Int(((y - top) / SectionReorderLayer.pitch).rounded(.down))
        return min(max(slot, 0), sections.count - 1)
    }

    /// The cards with the dragged one at `slot`.
    func ordered(at slot: Int) -> [SidebarSection] {
        var order = sections.filter { $0 != dragged }
        order.insert(dragged, at: min(slot, order.count))
        return order
    }
}

/// The sections as cards while one is dragged: a gap where it would land, the others sliding to their
/// places, and its own card under the pointer.
struct SectionReorderLayer: View {
    let reorder: SectionReorder
    let detail: (SidebarSection) -> String

    static let cardHeight: CGFloat = 40
    static let spacing: CGFloat = 6
    static var pitch: CGFloat { cardHeight + spacing }
    static let padding: CGFloat = 8

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Theme.raised)
                .padding(.top, reorder.top - Self.padding)
            VStack(spacing: Self.spacing) {
                ForEach(reorder.sections) { section in
                    if section == reorder.dragged {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                            .frame(height: Self.cardHeight)
                    } else {
                        card(section)
                    }
                }
            }
            .padding(.top, reorder.top)
            .padding(.horizontal, Self.padding)
            card(reorder.dragged)
                .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                .scaleEffect(1.03)
                .padding(.horizontal, Self.padding)
                .offset(y: reorder.pointer - Self.cardHeight / 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func card(_ section: SidebarSection) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
            Text(section.title).font(.headline)
            Spacer(minLength: 4)
            Text(detail(section)).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .frame(height: Self.cardHeight)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// The size of a cover in the sidebar.
let sidebarArtworkSize: CGFloat = 32

/// A library row: a cover (or a tile standing in for one) and the title.
struct SidebarRow<Icon: View>: View {
    let title: String
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 10) {
            icon().frame(width: sidebarArtworkSize, height: sidebarArtworkSize)
            Text(title).lineLimit(1)
        }
        .padding(.vertical, 3)
    }
}

/// A symbol on a gradient, sized like a cover, for lists without artwork of their own.
extension SymbolTile {
    /// A Local Audio Files folder: a folder for one added from this Mac, a note for Added Files, on the
    /// theme's lime.
    static func localFolder(_ id: String, size: CGFloat = sidebarArtworkSize) -> SymbolTile {
        SymbolTile(symbol: id == LocalFileIDs.addedFiles ? "music.note" : "folder.fill", colors: [Theme.accent, Theme.accentDeep],
                   size: size, glyph: Theme.onAccent)
    }
}

/// The open panel for Local Audio Files: songs and folders, several at once.
enum LocalFilePanel {
    @MainActor
    static func choose(message: String, then add: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        // Folders must be allowed as a type of their own: otherwise "Add" on a folder opens it instead
        // of choosing it.
        panel.allowedContentTypes = [.audio, .folder]
        panel.prompt = "Add"
        panel.message = message
        panel.begin { response in
            if response == .OK { add(panel.urls) }
        }
    }
}

struct SymbolTile: View {
    let symbol: String
    let colors: [Color]
    var size = sidebarArtworkSize
    /// The symbol's colour: white on the services' colours, dark on the theme's lime.
    var glyph = Color.white

    var body: some View {
        RoundedRectangle(cornerRadius: Artwork.cornerRadius(for: size))
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay { Image(systemName: symbol).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(glyph) }
            .frame(width: size, height: size)
    }
}

struct DetailView: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem

    var body: some View {
        switch item {
        case .home: HomeView()
        case .search: SearchView()
        case .settings: SettingsView()
        case .accounts: AccountsView()
        case .spotifyLiked: collection(title: "Liked Songs", subtitle: "Spotify", cover: [])
        case .soundCloudLikes: collection(title: "Likes", subtitle: "SoundCloud", cover: [])
        case .localFolder(let id):
            collection(title: LocalFiles.shared.name(of: id),
                       subtitle: LocalFiles.shared.folder(id).map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Local Audio Files",
                       cover: [])
        case .playlist(let playlist):
            // A local playlist's name can change while its page is open.
            collection(title: model.local.playlist(playlist.id)?.name ?? playlist.title,
                       subtitle: [playlist.source.label, owner(of: playlist)].filter { !$0.isEmpty }.joined(separator: " · "),
                       cover: model.cover(for: playlist))
        case .artist(let artist): ArtistView(artist: artist).id(item)
        }
    }

    /// Each list starts afresh: the one before does not show while this one loads.
    private func collection(title: String, subtitle: String, cover: [URL]) -> some View {
        CollectionView(item: item, title: title, subtitle: subtitle, cover: cover).id(item)
    }

    /// Your own Spotify playlists show your display name rather than your generated username.
    private func owner(of playlist: Music) -> String {
        if playlist.source == .local { return "" }
        guard let owner = playlist.owner else { return playlist.subtitle }
        if let profile = model.spotifyProfile, playlist.source == .spotify, owner == profile.username {
            return profile.displayName ?? owner
        }
        return owner
    }
}

/// A playlist or a list of likes: its header, then its tracks in the chosen order.
struct CollectionView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let item: SidebarItem
    let title: String
    let subtitle: String
    /// The playlist's picture or its known cover; without either, one is built from the tracks shown.
    let cover: [URL]

    @State private var loaded = TrackList()
    @State private var loading = false
    @State private var error: String?
    /// The title of a local playlist while it is being renamed in place.
    @State private var renaming = false
    @State private var draftTitle = ""
    @FocusState private var titleFocused: Bool
    /// Searching within the list: the field is open, and what it holds.
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    /// The order of a page that keeps none (an artist's songs), for as long as it is open.
    @State private var pageOrder = TrackOrder.original

    /// The order the songs are listed and played in, kept for the list where it can be.
    private var order: Binding<TrackOrder> {
        guard model.cacheKey(item) != nil else { return $pageOrder }
        return Binding(get: { model.order(for: item) }, set: { model.setOrder($0, for: item) })
    }

    private var local: Music? {
        if case .playlist(let playlist) = item, playlist.source == .local { return playlist }
        return nil
    }

    private var artist: String? {
        if case .artist(let artist) = item { return artist.name }
        return nil
    }

    /// The Local Audio Files folder shown: an added folder or Added Files.
    private var folder: String? {
        if case .localFolder(let id) = item { return id }
        return nil
    }

    /// A folder added from this Mac (not Added Files): its songs are what is in it on disk.
    private var diskFolder: String? { folder.flatMap { $0 == LocalFileIDs.addedFiles ? nil : $0 } }

    /// Lists that take audio files dropped on them: Added Files and the local playlists. Folders among
    /// them are added as folders of their own.
    private var takesFiles: Bool { folder == LocalFileIDs.addedFiles || local != nil }

    /// Chooses audio files or folders for Local Audio Files, on the Added Files page. A local playlist
    /// takes files only dropped on it.
    private func chooseFiles() {
        LocalFilePanel.choose(message: "Choose folders to add to Local Audio Files, or songs for Added Files.") { urls in
            model.addLocalFiles(urls)
        }
    }

    var body: some View {
        let list = model.cachedList(for: item) ?? loaded
        let ordered = list.ordered(order.wrappedValue)
        // The songs shown: all of them, or those the search finds, with their places in the whole list.
        let places = TrackSearch.places(in: ordered, matching: query)
        let tracks = places.map { ordered[$0] }
        let filtering = places.count != ordered.count || !query.trimmed.isEmpty
        let context = model.context(for: item)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {
                CoverArt(urls: cover.isEmpty ? playlistCover(from: list.tracks) : cover, size: 120)
                    .sourceBadge(model.context(for: item)?.source, artwork: 120)
                VStack(alignment: .leading, spacing: 6) {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    titleView
                    Text(loading ? "Loading…" : filtering ? "\(tracks.count) of \(formatSongCount(ordered.count))" : formatSongCount(ordered.count))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 14)

            // Play and shuffle on the left, the list's own actions at the far right.
            HStack(spacing: 14) {
                Button {
                    player.play(tracks, startAt: 0, context: context)
                } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(AccentCircleButtonStyle(size: 52))
                .disabled(tracks.isEmpty)
                .help("Play")
                .accessibilityLabel("Play")
                Button {
                    player.play(tracks, startAt: 0, context: context, shuffled: true)
                } label: {
                    Image(systemName: "shuffle")
                }
                .buttonStyle(CircleIconButtonStyle(size: 44, filled: true))
                .disabled(tracks.isEmpty)
                .help("Shuffle")
                .accessibilityLabel("Shuffle")
                Spacer(minLength: 12)
                HStack(spacing: 4) {
                    if artist == nil { searchControl }
                    actions
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            if let error {
                Text(error).foregroundStyle(.red).padding(.horizontal, 20).padding(.bottom, 8)
            }
            if folder != nil, ordered.isEmpty, !loading {
                Group {
                    if diskFolder != nil {
                        ContentUnavailableView("No Audio Files", systemImage: "folder",
                                               description: Text("This folder holds no songs that can play on this Mac."))
                    } else {
                        ContentUnavailableView {
                            Label("No Added Files", systemImage: "music.note")
                        } description: {
                            Text("Add a folder to list the songs in it, or add songs on their own: they play from where they are, without a connection.")
                        } actions: {
                            Button("Add Folders or Files…", action: chooseFiles)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtering, tracks.isEmpty {
                ContentUnavailableView.search(text: query.trimmed)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TrackTable(tracks: tracks, context: context, places: filtering ? places : nil, order: order)
            }
        }
        // ⌘F searches the list.
        .background {
            Button("Search in List") { openSearch() }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .disabled(artist != nil)
        }
        // Files dropped on Local Audio Files or a local playlist are added to it.
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard takesFiles, !files.isEmpty else { return false }
            model.addLocalFiles(files, to: local?.id)
            return true
        }
        .task {
            // An added folder is searched again each time its page opens.
            if let diskFolder {
                loading = true
                await model.rescanLocalFolder(diskFolder)
                loading = false
            }
            await load(reload: false)
        }
    }

    /// The magnifier among the list's icons; clicked, it opens into a field that narrows the list to
    /// the songs whose title, artist or album hold what is typed. Its close button or Escape closes it
    /// and shows the whole list again; so does clicking away while it is empty.
    @ViewBuilder
    private var searchControl: some View {
        if searching {
            // Its clear button closes the search, and shows the whole list again.
            SearchField(prompt: "Search in \(title)", text: $query, focus: $searchFocused, width: 240, height: 30,
                        clearLabel: "Close Search", clearsWhenEmpty: true, onClear: closeSearch, onExit: closeSearch)
                .onChange(of: searchFocused) { _, focused in
                    if !focused, query.trimmed.isEmpty { closeSearch() }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
        } else {
            Button(action: openSearch) {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(CircleIconButtonStyle())
            .help("Search in List (⌘F)")
            .accessibilityLabel("Search in List")
            .transition(.opacity)
        }
    }

    private func openSearch() {
        withAnimation(.easeOut(duration: 0.18)) { searching = true }
        searchFocused = true
    }

    private func closeSearch() {
        query = ""
        searchFocused = false
        withAnimation(.easeOut(duration: 0.18)) { searching = false }
    }

    /// The list's name. A local playlist's is renamed in place: double-click it or use the pencil,
    /// then Return or a click elsewhere keeps the new name and Escape the old one.
    @ViewBuilder
    private var titleView: some View {
        if renaming, local != nil {
            TextField("Playlist Name", text: $draftTitle)
                .textFieldStyle(.plain)
                .font(.largeTitle.bold())
                .focused($titleFocused)
                .onSubmit { titleFocused = false }
                .onExitCommand {
                    draftTitle = title
                    titleFocused = false
                }
                .onChange(of: titleFocused) { _, focused in
                    if !focused { finishRenaming() }
                }
                .onAppear { titleFocused = true }
        } else {
            // A local playlist's pencil sits right after its name.
            HStack(alignment: .center, spacing: 6) {
                Text(title).font(.largeTitle.bold()).lineLimit(2)
                    .onTapGesture(count: 2) { if local != nil { startRenaming() } }
                    .help(local != nil ? "Double-click to rename" : "")
                if local != nil {
                    Button(action: startRenaming) {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(CircleIconButtonStyle(size: 28))
                    .help("Rename")
                    .accessibilityLabel("Rename")
                }
            }
        }
    }

    private func startRenaming() {
        draftTitle = title
        renaming = true
    }

    private func finishRenaming() {
        guard renaming, let local else { return }
        model.renameLocalPlaylist(local.id, to: draftTitle)
        renaming = false
    }

    /// Icon buttons, each named by its tooltip.
    @ViewBuilder
    private var actions: some View {
        if let artist {
            // An artist's list is already ranked by plays.
            Button {
                model.searchQuery = artist
                model.open(.search)
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(CircleIconButtonStyle())
            .help("Find More by \(artist)")
            .accessibilityLabel("Find More")
        } else {
            if folder == LocalFileIDs.addedFiles {
                Button(action: chooseFiles) {
                    Image(systemName: "plus")
                }
                .buttonStyle(CircleIconButtonStyle())
                .help("Add Folders or Files…")
                .accessibilityLabel("Add Files")
            }
            if let diskFolder {
                Button {
                    if let url = LocalFiles.shared.url(ofFolder: diskFolder) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(CircleIconButtonStyle())
                .help("Show in Finder")
                .accessibilityLabel("Show in Finder")
            }
            let order = self.order
            let current = order.wrappedValue
            // The list's own orders, then a column and its direction, as the table's headers set them.
            Menu {
                Picker("Order", selection: Binding<TrackOrder?>(get: { current.column == nil ? current : nil },
                                                               set: { if let new = $0 { order.wrappedValue = new } })) {
                    ForEach(TrackOrder.listOrders, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Section("Sort by Column") {
                    Picker("Column", selection: Binding<TrackColumn?>(get: { current.column }, set: {
                        if let column = $0 { order.wrappedValue = .column(column, ascending: current.ascending) }
                    })) {
                        ForEach(TrackColumn.allCases) { Text($0.label).tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    Picker("Direction", selection: Binding<Bool?>(get: { current.column == nil ? nil : current.ascending }, set: {
                        if let ascending = $0, let column = current.column { order.wrappedValue = .column(column, ascending: ascending) }
                    })) {
                        Text("Ascending").tag(Optional(true))
                        Text("Descending").tag(Optional(false))
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .disabled(current.column == nil)
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(CircleIconButtonStyle())
            .fixedSize()
            .help("Sort: \(current.label)")
            .accessibilityLabel("Sort")
            .accessibilityValue(current.label)
            if model.canDownload(item) {
                DownloadButton(item: item, title: title)
            }
            if let local {
                // The playlist's own actions, at the far right.
                Menu {
                    Button("Export as CSV…") { model.exportPlaylist(local.id) }
                    Divider()
                    Button("Delete Playlist…", role: .destructive) { model.playlistToRemove = local }
                } label: {
                    Image(systemName: "ellipsis").rotationEffect(.degrees(90))
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(CircleIconButtonStyle())
                .fixedSize()
                .help("More")
                .accessibilityLabel("More")
            } else if let diskFolder {
                Button {
                    Task {
                        loading = true
                        await model.rescanLocalFolder(diskFolder)
                        loading = false
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(CircleIconButtonStyle())
                .disabled(loading)
                .help("Search the Folder Again")
                .accessibilityLabel("Search the Folder Again")
                Button(role: .destructive) { model.localFolderToRemove = model.context(for: item) } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(CircleIconButtonStyle())
                .help("Remove Folder")
                .accessibilityLabel("Remove Folder")
            } else if folder == nil {
                Button {
                    Task { await load(reload: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(CircleIconButtonStyle())
                .disabled(loading)
                .help("Reload")
                .accessibilityLabel("Reload")
            }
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
