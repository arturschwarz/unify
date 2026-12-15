import SwiftUI

enum PhoneTab: Hashable {
    case home, search, library
}

/// Home, Search and the Library in tabs, each with its own stack of pages, and the mini player over
/// them. A page opened anywhere through the model (an artist's name, an account button) is pushed on
/// the tab shown; the large player slides up over everything.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var tab = PhoneTab.home
    @State private var homePath: [SidebarItem] = []
    @State private var searchPath: [SidebarItem] = []
    @State private var libraryPath: [SidebarItem] = []
    /// Whether the keyboard is up. The search field rises above it, and the mini player would too and
    /// cover the field, so the mini player steps aside while typing, as in Apple Music.
    @State private var keyboardShown = false
    /// The mini player's height, which each page keeps free at its bottom.
    @State private var miniPlayerHeight: CGFloat = 0
    /// Counts the times the Search tab was chosen: each one puts the cursor in the search field.
    @State private var searchActivations = 0

    var body: some View {
        @Bindable var model = model
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house.fill", value: PhoneTab.home) {
                stack($homePath) { HomeScreen() }
            }
            Tab("Library", systemImage: "square.stack.fill", value: PhoneTab.library) {
                stack($libraryPath) { LibraryScreen() }
            }
            Tab("Search", systemImage: "magnifyingglass", value: PhoneTab.search, role: .search) {
                stack($searchPath) { SearchScreen(activation: searchActivations) }
            }
        }
        // Choosing Search goes straight into the search field with the keyboard up, in the system's own
        // transition; before iOS 26 the page focuses its field itself.
        .activatesSearchOnTabSelection()
        .background { VideoLoader() }
        .onChange(of: tab) { _, now in
            if now == .search { searchActivations += 1 }
        }
        // Not animated here: an animation around the whole tab view would also move the tab bar while it
        // runs its own transition out of search. Only the mini player animates (in `stack`).
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardShown = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardShown = false
        }
        .onChange(of: model.openings) { show(model.selection) }
        // A toast leaves by itself after a moment; a newer one starts the wait again.
        .task(id: model.toast?.id) {
            guard let toast = model.toast else { return }
            UIAccessibility.post(notification: .announcement, argument: toast.message)
            try? await Task.sleep(for: .seconds(2.5))
            if model.toast?.id == toast.id { model.toast = nil }
        }
        .sheet(isPresented: Binding(get: { model.nowPlayingShown }, set: { model.setNowPlaying($0) })) {
            NowPlayingScreen()
        }
        .modelPresentations(active: !model.nowPlayingShown && !model.onboarding)
        .fullScreenCover(isPresented: Binding(get: { model.onboarding }, set: { if !$0 { model.finishOnboarding() } })) {
            OnboardingScreen()
        }
        .fileImporter(isPresented: $model.importingPlaylist, allowedContentTypes: [.commaSeparatedText, .plainText],
                      allowsMultipleSelection: true) { result in
            if case .success(let files) = result { model.importPlaylists(from: files) }
        }
    }

    /// A tab's stack of pages with the mini player floating over its bottom. The mini player stays put
    /// while pages are pushed and popped; each page keeps its height free at the bottom, so lists and
    /// scrolling pages end above it rather than under it. (An inset on the stack itself does not
    /// reach the pages' scroll views.)
    private func stack<Root: View>(_ path: Binding<[SidebarItem]>, @ViewBuilder root: () -> Root) -> some View {
        let showsMiniPlayer = player.current != nil && !keyboardShown
        let room = showsMiniPlayer ? miniPlayerHeight : 0
        return NavigationStack(path: path) {
            root()
                .miniPlayerRoom(room)
                .navigationDestination(for: SidebarItem.self) { PageScreen(item: $0).miniPlayerRoom(room) }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if let toast = model.toast {
                    ToastView(toast: toast)
                        .id(toast.id)
                        .onTapGesture { model.toast = nil }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if showsMiniPlayer {
                    MiniPlayer()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { miniPlayerHeight = $0 }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.25), value: showsMiniPlayer)
            .animation(.spring(duration: 0.35), value: model.toast)
        }
    }

    /// Follows a page the model opened: Home and Search are tabs, every other page is pushed on the
    /// tab shown, unless it is the page on top already.
    private func show(_ item: SidebarItem?) {
        guard let item else { return }
        switch item {
        case .home:
            tab = .home
            homePath = []
        case .search:
            tab = .search
            searchPath = []
        default:
            switch tab {
            case .home: if homePath.last != item { homePath.append(item) }
            case .search: if searchPath.last != item { searchPath.append(item) }
            case .library: if libraryPath.last != item { libraryPath.append(item) }
            }
        }
    }
}

/// The song playing, above the tabs: a tap opens the large player.
struct MiniPlayer: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player

    var body: some View {
        HStack(spacing: 12) {
            Artwork(url: player.current?.imageURL, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(player.message == nil ? Color.secondary : Color.red)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(action: player.togglePlayPause) {
                ZStack {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .opacity(player.isLoading ? 0 : 1)
                    if player.isLoading { ProgressView() }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Button(action: player.next) {
                Image(systemName: "forward.fill")
                    .font(.title3)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(!player.hasNext)
            .accessibilityLabel("Next")
        }
        .buttonStyle(.plain)
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(alignment: .bottom) { progress }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .onTapGesture { model.setNowPlaying(true) }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens Now Playing")
        .accessibilityIdentifier("miniPlayer")
    }

    private var subtitle: String {
        if let message = player.message { return message }
        guard let current = player.current else { return "" }
        return [current.subtitle, current.source.label].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// How far the song has played, as a thin lime line along the bottom.
    private var progress: some View {
        GeometryReader { geometry in
            let fraction = player.duration > 0 ? min(max(player.position / player.duration, 0), 1) : 0
            Rectangle()
                .fill(Theme.ink)
                .frame(width: geometry.size.width * fraction, height: 2)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .padding(.horizontal, 12)
        .allowsHitTesting(false)
    }
}

extension View {
    @ViewBuilder
    func activatesSearchOnTabSelection() -> some View {
        if #available(iOS 26.0, *) {
            tabViewSearchActivation(.searchTabSelection)
        } else {
            self
        }
    }

    /// Keeps `height` free at the bottom of a page, under the floating mini player.
    func miniPlayerRoom(_ height: CGFloat) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: height) }
    }

    /// The model's sheets, alerts and confirmations. Only one place presents them at a time: the
    /// root, or the large player while it covers the root.
    func modelPresentations(active: Bool) -> some View { modifier(ModelPresentations(active: active)) }
}

private struct ModelPresentations: ViewModifier {
    @Environment(AppModel.self) private var model
    let active: Bool
    @State private var newName = ""

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .sheet(item: active ? $model.addingToPlaylist : .constant(nil)) { addition in
                AddToPlaylistView(addition: addition)
                    .environment(model)
                    .presentationDetents([.medium, .large])
            }
            .alert(model.notice?.title ?? "", isPresented: Binding(get: { active && model.notice != nil },
                                                                    set: { if !$0 { model.notice = nil } })) {
                Button("OK") { model.notice = nil }
            } message: {
                Text(model.notice?.message ?? "")
            }
            .alert("New Playlist", isPresented: Binding(get: { active && model.creatingPlaylist },
                                                        set: { model.creatingPlaylist = $0 })) {
                TextField("Playlist Name", text: $newName)
                Button("Cancel", role: .cancel) { newName = "" }
                Button("Create") {
                    model.createLocalPlaylist(named: newName)
                    newName = ""
                }
            }
            .alert("Rename Playlist", isPresented: Binding(get: { active && model.playlistToRename != nil },
                                                           set: { if !$0 { model.playlistToRename = nil } })) {
                TextField("Playlist Name", text: $newName)
                Button("Cancel", role: .cancel) { newName = "" }
                Button("Rename") {
                    if let playlist = model.playlistToRename { model.renameLocalPlaylist(playlist.id, to: newName) }
                    newName = ""
                }
            }
            .onChange(of: model.playlistToRename) { _, playlist in
                if let playlist { newName = playlist.title }
            }
            .confirmationDialog("Delete “\(model.playlistToRemove?.title ?? "")”?",
                                isPresented: Binding(get: { active && model.playlistToRemove != nil },
                                                     set: { if !$0 { model.playlistToRemove = nil } }),
                                titleVisibility: .visible) {
                Button("Delete Playlist", role: .destructive) {
                    if let playlist = model.playlistToRemove { model.removeLocalPlaylist(playlist.id) }
                }
            } message: {
                Text("The playlist is deleted from this iPhone. Its songs stay where they are.")
            }
            .confirmationDialog("Remove “\(model.localFolderToRemove?.title ?? "")” from Unify?",
                                isPresented: Binding(get: { active && model.localFolderToRemove != nil },
                                                     set: { if !$0 { model.localFolderToRemove = nil } }),
                                titleVisibility: .visible) {
                Button("Remove Folder", role: .destructive) {
                    if let folder = model.localFolderToRemove { model.removeLocalFolder(folder.id) }
                }
            } message: {
                Text("Its songs leave Unify and your playlists. The files stay in the Files app.")
            }
            .confirmationDialog(removeFilesTitle,
                                isPresented: Binding(get: { active && model.localFilesToRemove != nil },
                                                     set: { if !$0 { model.localFilesToRemove = nil } }),
                                titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    if let files = model.localFilesToRemove { model.removeLocalFiles(files) }
                }
            } message: {
                Text("They leave Unify and your playlists. The files stay in the Files app.")
            }
    }

    private var removeFilesTitle: String {
        guard let files = model.localFilesToRemove else { return "" }
        return files.count == 1 ? "Remove “\(files[0].title)” from Unify?" : "Remove \(files.count) songs from Unify?"
    }
}
