import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// The library: the playlists of each account signed in, the local playlists and the audio files
/// on this iPhone, in sections that can be put in any order, as in the Mac's sidebar. A section's
/// handle drags it; touching and holding its title opens a menu that moves it. Each section lists its
/// first playlists, and a row under them shows the rest.
struct LibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var addingFiles = false
    @State private var importing = false
    /// The sections showing all their playlists; the others show the first few.
    @State private var expanded: Set<SidebarSection> = []
    /// A section being dragged by its handle. While it lasts a layer of cards covers the list: the
    /// dragged one follows the finger and the others slide to where the drop would leave them.
    @State private var reorder: SectionDrag?
    /// Where the list and the first section's title are on the screen, to place the cards. Everything
    /// is measured on the screen: the list's own coordinates are those of its scrolling content.
    @State private var listFrame: CGRect = .zero
    @State private var firstTitleY: CGFloat = 0

    private static let collapsedPlaylistCount = 4

    /// The sections shown, in the saved order.
    private var shownSections: [SidebarSection] {
        model.sidebarSections.filter(model.shownSidebarSections.contains)
    }

    var body: some View {
        ScrollViewReader { scroller in
            List {
                ForEach(shownSections) { section in
                    Section {
                        rows(of: section)
                    } header: {
                        header(of: section, scroller: scroller)
                    } footer: {
                        if let error = error(of: section) { Text(error).foregroundStyle(.red) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDisabled(reorder != nil)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { listFrame = $0 }
            .overlay {
                if let reorder {
                    SectionCardsLayer(drag: reorder, detail: detail(of:))
                        .transition(.opacity)
                }
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("New Playlist", systemImage: "music.note.list") { model.creatingPlaylist = true }
                    Button("Import Playlist from CSV…", systemImage: "doc.text") { model.importingPlaylist = true }
                    Button("Add Songs from Files…", systemImage: "folder.badge.plus") { addingFiles = true }
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: SidebarItem.settings) {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .overlay {
            if model.loadingLibraries && model.spotifyPlaylists.isEmpty && model.youtubePlaylists.isEmpty && model.soundCloudPlaylists.isEmpty
                && model.hasAccount {
                ProgressView()
            }
        }
        .overlay(alignment: .bottom) {
            if importing {
                Label("Copying songs…", systemImage: "arrow.down.doc")
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 12)
            }
        }
        .refreshable { await model.refreshLibraries() }
        .fileImporter(isPresented: $addingFiles, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            importing = true
            Task {
                await PhoneMusicFolder.importFiles(urls, into: model)
                importing = false
            }
        }
    }

    // MARK: Sections

    private func headerID(_ section: SidebarSection) -> String { "header.\(section.rawValue)" }

    /// A section's title with the handle that drags it; its menu moves it too.
    private func header(of section: SidebarSection, scroller: ScrollViewProxy) -> some View {
        let shown = shownSections
        return HStack(spacing: 8) {
            Text(section.title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .contextMenu {
                    Button("Move Up", systemImage: "arrow.up") { move(section, by: .up, scroller: scroller) }
                        .disabled(section == shown.first)
                    Button("Move Down", systemImage: "arrow.down") { move(section, by: .down, scroller: scroller) }
                        .disabled(section == shown.last)
                    Divider()
                    Button("Move to Top", systemImage: "arrow.up.to.line") { move(section, to: .up, scroller: scroller) }
                        .disabled(section == shown.first)
                    Button("Move to Bottom", systemImage: "arrow.down.to.line") { move(section, to: .down, scroller: scroller) }
                        .disabled(section == shown.last)
                    // Local playlists and files belong to no account.
                    if section != .local, section != .files {
                        Divider()
                        Button("Account Settings…", systemImage: "person.crop.circle") { model.open(.accounts) }
                    }
                }
            Image(systemName: "line.3.horizontal")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 32)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { drag(section, value: $0) }
                    .onEnded { _ in finishDragging(scroller: scroller) })
                .accessibilityLabel("Move \(section.title)")
                .accessibilityHint("Drag to put the section elsewhere in the Library.")
        }
        .id(headerID(section))
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { y in
            if section == shownSections.first { firstTitleY = y }
        }
    }

    private func move(_ section: SidebarSection, by direction: SidebarSection.Direction, scroller: ScrollViewProxy) {
        withAnimation { model.moveSidebarSection(section, by: direction) }
        scroll(to: section, scroller: scroller)
    }

    private func move(_ section: SidebarSection, to edge: SidebarSection.Direction, scroller: ScrollViewProxy) {
        withAnimation { model.moveSidebarSection(section, to: edge) }
        scroll(to: section, scroller: scroller)
    }

    /// Keeps a section just moved in view.
    private func scroll(to section: SidebarSection, scroller: ScrollViewProxy) {
        Task { @MainActor in
            withAnimation(.easeInOut(duration: 0.3)) { scroller.scrollTo(headerID(section), anchor: .top) }
        }
    }

    /// The drag begins once the finger moves; from there the dragged card follows it, and the others
    /// slide when its place changes.
    private func drag(_ section: SidebarSection, value: DragGesture.Value) {
        guard let current = reorder else {
            guard abs(value.translation.height) > 3 else { return }
            let shown = shownSections
            // The cards start where the first title is, so the sections above stay in view; never above
            // the list, and all of them on it. The list's frame lies between the navigation bar and the
            // tab bar (and mini player) already.
            let padding = SectionCardsLayer.padding
            let lowest = max(listFrame.height - CGFloat(shown.count) * SectionCardsLayer.pitch - padding, padding)
            let top = min(max(firstTitleY - listFrame.minY, padding), lowest)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            withAnimation(.easeOut(duration: 0.15)) {
                reorder = SectionDrag(sections: shown, dragged: section, top: top, pointer: value.location.y - listFrame.minY)
            }
            return
        }
        let pointer = value.location.y - listFrame.minY
        let order = current.ordered(at: current.slot(at: pointer))
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { reorder?.pointer = pointer }
        if order != current.sections {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy(duration: 0.25)) { reorder?.sections = order }
        }
    }

    private func finishDragging(scroller: ScrollViewProxy) {
        guard let reorder else { return }
        var order = model.sidebarSections
        for (index, section) in reorder.sections.enumerated() {
            order = SidebarSection.placing(section, at: index, in: order, shown: model.shownSidebarSections)
        }
        let changed = order != model.sidebarSections
        model.setSidebarSections(order)
        withAnimation(.easeOut(duration: 0.15)) { self.reorder = nil }
        if changed {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            scroll(to: reorder.dragged, scroller: scroller)
        }
    }

    /// What a card says beside its title.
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

    // MARK: Rows

    @ViewBuilder
    private func rows(of section: SidebarSection) -> some View {
        switch section {
        case .spotify:
            row(.spotifyLiked)
            playlists(model.spotifyPlaylists, in: section)
        case .youtubeMusic:
            playlists(model.youtubePlaylists, in: section)
        case .soundCloud:
            row(.soundCloudLikes)
            playlists(model.soundCloudPlaylists, in: section)
        case .local:
            playlists(model.local.all.map(\.music), in: section)
            Button {
                model.creatingPlaylist = true
            } label: {
                Label("New Playlist", systemImage: "plus")
            }
        case .files:
            let files = LocalFiles.shared
            // Added Files once it has songs, or while there is nothing else to show.
            if !files.files(in: LocalFileIDs.addedFiles).isEmpty || files.folders.isEmpty {
                row(.localFolder(LocalFileIDs.addedFiles), detail: formatSongCount(files.files(in: LocalFileIDs.addedFiles).count))
            }
            ForEach(files.folders) { folder in
                row(.localFolder(folder.id), detail: formatSongCount(files.files(in: folder.id).count))
            }
            Button {
                addingFiles = true
            } label: {
                Label("Add Songs from Files…", systemImage: "plus")
            }
        }
    }

    /// A section's playlists: the first few, then a row that shows the rest (and folds them again).
    @ViewBuilder
    private func playlists(_ items: [Music], in section: SidebarSection) -> some View {
        let isExpanded = expanded.contains(section)
        ForEach(isExpanded ? items : Array(items.prefix(Self.collapsedPlaylistCount))) { playlist in
            row(.playlist(playlist), detail: model.listDetail(of: playlist))
        }
        if items.count > Self.collapsedPlaylistCount {
            Button {
                withAnimation {
                    if isExpanded { expanded.remove(section) } else { expanded.insert(section) }
                }
            } label: {
                let hidden = items.count - Self.collapsedPlaylistCount
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isExpanded ? "Show Less" : "Show More")
                        if !isExpanded {
                            Text(hidden == 1 ? "1 more playlist" : "\(hidden) more playlists").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                }
            }
        }
    }

    private func row(_ item: SidebarItem, detail: String? = nil) -> some View {
        NavigationLink(value: item) {
            PageRow(item: item, detail: detail)
        }
        .contextMenu {
            Button("Play", systemImage: "play.fill") { model.play(item) }
            Button("Shuffle", systemImage: "shuffle") { model.play(item, shuffled: true) }
            if case .playlist(let playlist) = item, playlist.source == .local {
                Divider()
                Button("Rename…", systemImage: "pencil") { model.playlistToRename = playlist }
                if let csv = model.playlistCSV(playlist.id) {
                    ShareLink(item: CSVFile(name: csv.fileName, text: csv.text), preview: SharePreview(csv.name)) {
                        Label("Export as CSV…", systemImage: "square.and.arrow.up")
                    }
                }
                Button("Delete Playlist…", systemImage: "trash", role: .destructive) { model.playlistToRemove = playlist }
            }
            if case .localFolder(let id) = item, id != LocalFileIDs.addedFiles {
                Divider()
                Button("Remove Folder…", systemImage: "trash", role: .destructive) { model.localFolderToRemove = model.context(for: item) }
            }
        }
        .swipeActions {
            if case .playlist(let playlist) = item, playlist.source == .local {
                Button("Delete", systemImage: "trash", role: .destructive) { model.playlistToRemove = playlist }
            }
        }
    }

    private func error(of section: SidebarSection) -> String? {
        switch section {
        case .spotify: model.libraryErrors[.spotify]
        case .youtubeMusic: model.libraryErrors[.youtubeMusic]
        case .soundCloud: model.libraryErrors[.soundCloud]
        case .local, .files: nil
        }
    }
}

/// A section being dragged, in the list's coordinates.
struct SectionDrag {
    /// The sections shown, in the order the drop would leave them.
    var sections: [SidebarSection]
    let dragged: SidebarSection
    /// Where the first card starts.
    let top: CGFloat
    /// Where the finger is, top down.
    var pointer: CGFloat

    /// The place among the cards the finger is over, from the first to the last.
    func slot(at y: CGFloat) -> Int {
        let slot = Int(((y - top) / SectionCardsLayer.pitch).rounded(.down))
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
/// places, and its own card under the finger.
struct SectionCardsLayer: View {
    let drag: SectionDrag
    let detail: (SidebarSection) -> String

    static let cardHeight: CGFloat = 52
    static let spacing: CGFloat = 8
    static var pitch: CGFloat { cardHeight + spacing }
    static let padding: CGFloat = 12

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color(.systemGroupedBackground))
            VStack(spacing: Self.spacing) {
                ForEach(drag.sections) { section in
                    if section == drag.dragged {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Theme.ink.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                            .frame(height: Self.cardHeight)
                    } else {
                        card(section, lifted: false)
                    }
                }
            }
            .padding(.top, drag.top)
            .padding(.horizontal, 16)
            card(drag.dragged, lifted: true)
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                .scaleEffect(1.03)
                .padding(.horizontal, 16)
                .offset(y: drag.pointer - Self.cardHeight / 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func card(_ section: SidebarSection, lifted: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
            Text(section.title).font(.headline)
            Spacer(minLength: 4)
            Text(detail(section)).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .frame(height: Self.cardHeight)
        .background {
            RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground))
            if lifted { RoundedRectangle(cornerRadius: 12).fill(Theme.ink.opacity(0.18)) }
        }
    }
}

/// A local playlist as a CSV file, written when it is shared.
struct CSVFile: Transferable {
    let name: String
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(file.name)
            try Data(file.text.utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
        .suggestedFileName { $0.name }
    }
}

/// The Music folder in Unify's Documents, shown in the Files app under On My iPhone › Unify. Songs
/// chosen elsewhere in Files are copied there, as Unify may not read them where they are once
/// it is closed.
enum PhoneMusicFolder {
    static var url: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Music", isDirectory: true)
    }

    /// Copies [urls] into the Music folder (each folder as a folder of its own, songs into Songs) and
    /// adds the copies to Local Audio Files.
    @MainActor
    static func importFiles(_ urls: [URL], into model: AppModel) async {
        let base = url
        let copies = await Task.detached { copy(urls, into: base) }.value
        guard !copies.isEmpty else {
            model.notice = Notice(title: "Nothing Added", message: "The items chosen could not be copied to this iPhone.")
            return
        }
        await model.importLocalFiles(copies)
    }

    /// The copies: one per folder, and each song file on its own. Something already inside the Music
    /// folder is used where it is.
    nonisolated static func copy(_ urls: [URL], into base: URL) -> [URL] {
        let manager = FileManager.default
        try? manager.createDirectory(at: base, withIntermediateDirectories: true)
        let songs = base.appendingPathComponent("Songs", isDirectory: true)
        var copies = [URL]()
        for source in urls {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            if source.standardizedFileURL.path.hasPrefix(base.standardizedFileURL.path) {
                copies.append(source)
                continue
            }
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: source.path, isDirectory: &isDirectory) else { continue }
            let folder = isDirectory.boolValue ? base : songs
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = free(folder.appendingPathComponent(source.lastPathComponent))
            do {
                try manager.copyItem(at: source, to: target)
                copies.append(target)
            } catch {
                continue
            }
        }
        return copies
    }

    /// [url], or the same name with a number when it is taken.
    private nonisolated static func free(_ url: URL) -> URL {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return url }
        let name = url.deletingPathExtension().lastPathComponent
        let suffix = url.pathExtension
        for number in 2... {
            let candidate = url.deletingLastPathComponent()
                .appendingPathComponent(suffix.isEmpty ? "\(name) \(number)" : "\(name) \(number).\(suffix)")
            if !manager.fileExists(atPath: candidate.path) { return candidate }
        }
        return url
    }
}
