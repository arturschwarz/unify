#if os(macOS)
import AppKit
#endif
import Foundation
import SwiftUI
import Observation

/// An artist whose page is opened: by name, with what tells their Spotify artist apart from others of
/// that name where it is known.
struct ArtistRef: Hashable {
    let name: String
    /// Their Spotify artist URI, when the page is opened from a Spotify artist.
    var spotifyID: String?
    /// A Spotify track that credits them: its credits link the artist under this name.
    var track: String?
}

/// Songs on their way to a playlist, while the playlist is chosen.
struct PlaylistAddition: Identifiable {
    let id = UUID()
    let tracks: [Music]
}

enum SidebarItem: Hashable {
    case home
    case search
    /// Opened from the header's account button; not listed in the sidebar.
    case settings
    /// Account Settings, opened from Settings.
    case accounts
    case spotifyLiked
    case soundCloudLikes
    /// A folder of Local Audio Files: one added from this Mac, or Added Files (`LocalFileIDs.addedFiles`).
    case localFolder(String)
    case playlist(Music)
    /// An artist's page: from Spotify where it knows them, and the songs heard by them.
    case artist(ArtistRef)

    /// A playlist's page is the same page when its name or song count changes: the sidebar keeps it
    /// highlighted and the page keeps its place.
    static func == (lhs: SidebarItem, rhs: SidebarItem) -> Bool { lhs.identity == rhs.identity }
    func hash(into hasher: inout Hasher) { hasher.combine(identity) }

    private var identity: String {
        switch self {
        case .home: "home"
        case .search: "search"
        case .settings: "settings"
        case .accounts: "accounts"
        case .spotifyLiked: "liked.spotify"
        case .localFolder(let id): "folder.\(id)"
        case .soundCloudLikes: "liked.soundcloud"
        case .playlist(let playlist): "playlist.\(playlist.id)"
        case .artist(let artist): "artist.\(artist.name.lowercased())"
        }
    }

    /// Whether the page is a list of tracks that can be played as a whole.
    var isCollection: Bool {
        switch self {
        case .spotifyLiked, .soundCloudLikes, .localFolder, .playlist, .artist: true
        case .home, .search, .settings, .accounts: false
        }
    }
}

/// Something to tell the user once.
struct Notice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// A short line shown for a moment over the page, which asks for nothing (the iPhone's toast).
struct Toast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    var systemImage: String?
}

/// The accounts, the libraries they open and what each page shows.
@MainActor
@Observable
final class AppModel {
    enum SpotifySignIn: Equatable {
        case idle
        case working
        case awaitingCode(length: Int)
        case failed(String)
    }

    /// The page shown. Each page left is remembered, whether by the sidebar or a link, so Back returns
    /// to it.
    var selection: SidebarItem? = .home {
        didSet {
            guard !goingBack, let oldValue, selection != oldValue else { return }
            visited.append(oldValue)
            if visited.count > Self.visitedLimit { visited.removeFirst(visited.count - Self.visitedLimit) }
        }
    }
    /// The pages left, the latest last.
    private(set) var visited: [SidebarItem] = []
    @ObservationIgnored private var goingBack = false
    private static let visitedLimit = 100
    /// Whether the large player covers the window.
    private(set) var nowPlayingShown = false
    /// Whether the large player has finished sliding up. What it would only add on the way waits,
    /// since SwiftUI draws a view added then where the slide ends.
    private(set) var nowPlayingSettled = false
    /// Whether any of the large player is in the window, its slide away included.
    private(set) var nowPlayingOnScreen = false
    /// The music video beside the audio, kept here so it can load before the large player opens.
    let video = MusicVideo()
    /// Whether the menu bar player's panel is open, which plays the video behind its controls.
    var menuBarPlayerShown = false

    func setNowPlaying(_ shown: Bool) {
        // With a video known, its frame is there from the first and slides up with the player. Kept
        // while the player slides away, so nothing on it changes on the way down.
        if shown && !nowPlayingShown { nowPlayingSettled = video.ready || Player.shared.hasMusicVideo }
        if shown { nowPlayingOnScreen = true }
        withAnimation(.smooth(duration: 0.3), completionCriteria: .removed) {
            nowPlayingShown = shown
        } completion: { [weak self] in
            guard let self else { return }
            if nowPlayingShown { nowPlayingSettled = true } else { nowPlayingOnScreen = false }
        }
    }

    /// Whether the music video fills the screen, with its own controls over it.
    private(set) var videoFullScreen = false
    /// Whether the window went into full screen for the video, so leaving it ends that too.
    @ObservationIgnored private var windowWentFullScreen = false

    func setVideoFullScreen(_ on: Bool) {
        guard on != videoFullScreen else { return }
        #if os(macOS)
        let window = playerWindow
        if on {
            let already = window?.styleMask.contains(.fullScreen) ?? true
            windowWentFullScreen = !already
            if !already { window?.toggleFullScreen(nil) }
        } else {
            // Hidden by hand after the window went full screen, so SwiftUI may not know to show it.
            window?.toolbar?.isVisible = true
            if windowWentFullScreen {
                windowWentFullScreen = false
                if window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) }
            }
        }
        #endif
        withAnimation(.easeInOut(duration: 0.25)) { videoFullScreen = on }
    }

    #if os(macOS)
    /// The window the player is in.
    private var playerWindow: NSWindow? { NSApp.keyWindow ?? NSApp.mainWindow }

    /// The window left full screen by other means (its green button, a gesture): the video leaves it too.
    func windowLeftFullScreen() {
        windowWentFullScreen = false
        if videoFullScreen { playerWindow?.toolbar?.isVisible = !onboarding }
        if videoFullScreen { withAnimation(.easeInOut(duration: 0.25)) { videoFullScreen = false } }
    }
    #endif

    /// Counts the pages opened, so the iPhone's navigation follows each one, also a page opened twice.
    private(set) var openings = 0

    /// Shows [item], leaving the large player if it is open.
    func open(_ item: SidebarItem) {
        if nowPlayingShown { setNowPlaying(false) }
        selection = item
        openings += 1
    }

    var canGoBack: Bool { visited.contains(where: isOpenable) }

    /// Returns to the page shown before this one, passing over pages gone since (a playlist removed, an
    /// account signed out). Going back from the search's results clears the search and folds the
    /// header's field back into its button.
    func goBack() {
        let leavingSearch = selection == .search
        while let previous = visited.popLast() {
            guard isOpenable(previous), previous != selection else { continue }
            goingBack = true
            defer { goingBack = false }
            open(previous)
            if leavingSearch {
                searchQuery = ""
                searchResets += 1
            }
            return
        }
    }

    private func isOpenable(_ item: SidebarItem) -> Bool {
        switch item {
        case .playlist(let playlist): canOpen(playlist)
        case .localFolder(let id): id == LocalFileIDs.addedFiles || LocalFiles.shared.folder(id) != nil
        case .spotifyLiked: spotifyUser != nil
        case .soundCloudLikes: soundCloudAccount != nil
        case .home, .search, .settings, .accounts, .artist: true
        }
    }

    /// The text of the header's search field, kept while other pages are shown.
    var searchQuery = ""
    /// The search page's scope and results, kept while other pages are shown.
    let musicSearch = MusicSearch()
    /// Counts Return presses in the search field, each of which searches at once.
    var searchSubmissions = 0
    /// Counts the times the search was cleared from elsewhere: the header's field closes each time.
    private(set) var searchResets = 0
    private(set) var spotifyUser: String?
    /// The display name and picture of [spotifyUser], kept between launches.
    private(set) var spotifyProfile: SpotifyProfile? = AppModel.savedProfile()
    private(set) var youtubeAccount: YouTubeAccountInfo?
    private(set) var soundCloudAccount: SoundCloudAccountInfo?

    /// The accounts' playlists, kept between launches: the sidebar shows them at once, and without
    /// the network, so downloaded ones can be opened offline.
    private(set) var spotifyPlaylists: [Music] = [] { didSet { saveLibrary() } }
    private(set) var youtubePlaylists: [Music] = [] { didSet { saveLibrary() } }
    private(set) var soundCloudPlaylists: [Music] = [] { didSet { saveLibrary() } }
    @ObservationIgnored private let libraryFile: URL
    private(set) var libraryErrors: [MusicSource: String] = [:]
    /// Covers built from the tracks of playlists that have no picture, by playlist id. Kept between
    /// launches (they are public image addresses), so the sidebar shows them before they are refreshed.
    private(set) var playlistCovers: [String: [URL]] = AppModel.savedCovers()
    private(set) var loadingLibraries = false

    var spotifySignIn: SpotifySignIn = .idle
    @ObservationIgnored private var codeContinuation: CheckedContinuation<String, Error>?
    @ObservationIgnored private var trackCache: [String: TrackList] = [:]
    /// Moves on when a list read before is changed here (songs added to a service's playlist), so the
    /// pages that show it read it again.
    private var trackCacheEdits = 0
    /// Lists being read, so a page and a double-click on its sidebar row share one request.
    @ObservationIgnored private var trackLoads: [String: Task<TrackList, Error>] = [:]

    let history: ListeningHistory
    let local: LocalPlaylists
    let home = HomeFeed()
    private(set) var sortOrders = UserDefaults.standard.dictionary(forKey: Preferences.sortOrders) as? [String: String] ?? [:]
    private(set) var sidebarSections = SidebarSection.arranged(
        from: UserDefaults.standard.stringArray(forKey: Preferences.sidebarSections) ?? [])
    /// The collection a double-click is reading before it plays.
    private(set) var startingPlayback: SidebarItem?
    @ObservationIgnored private var playRequest = 0
    /// Whether the file chooser for CSV playlists is open.
    var importingPlaylist = false
    /// Whether the name of a new local playlist is being asked for.
    var creatingPlaylist = false
    /// Songs whose playlist is being chosen.
    var addingToPlaylist: PlaylistAddition?
    /// An imported playlist whose removal is being confirmed.
    var playlistToRemove: Music?
    /// A local playlist whose new name is being asked for.
    var playlistToRename: Music?
    /// Local audio files whose removal from Unify is being confirmed.
    var localFilesToRemove: [Music]?
    /// An added folder whose removal from Unify is being confirmed.
    var localFolderToRemove: Music?
    var notice: Notice?
    /// The toast shown now, on the iPhone.
    var toast: Toast?
    /// Whether the introduction covers the window: at the first launch only (`OnboardingView`).
    private(set) var onboarding = false

    init(history: ListeningHistory? = nil, local: LocalPlaylists? = nil, library: URL? = nil) {
        self.history = history ?? ListeningHistory(file: AppFiles.url("listening-history.json"))
        self.local = local ?? LocalPlaylists(file: AppFiles.url("playlists.json"))
        // Tests never read or replace the library kept for the app.
        libraryFile = library ?? (NSClassFromString("XCTestCase") != nil
            ? FileManager.default.temporaryDirectory.appendingPathComponent("unify-library-\(UUID().uuidString).json")
            : AppFiles.url("library.json"))
        if let saved = AppFiles.read(LibrarySnapshot.self, from: libraryFile) {
            spotifyPlaylists = saved.spotify
            youtubePlaylists = saved.youtubeMusic
            soundCloudPlaylists = saved.soundCloud
        }
        home.taste = { [unowned self] in self.tasteArtists() }
        // Someone who used Unify before this introduction existed has playlists, plays or files: they
        // skip it. Signed-in accounts are known only in `start`.
        if !UserDefaults.standard.bool(forKey: Preferences.onboardingDone) {
            if self.history.plays.isEmpty && self.local.all.isEmpty && LocalFiles.shared.all.isEmpty {
                onboarding = true
            } else {
                UserDefaults.standard.set(true, forKey: Preferences.onboardingDone)
            }
        }
        // A downloaded local playlist follows its playlist: new songs are fetched, removed ones let go.
        self.local.onSave = { playlists in
            for collection in Downloads.shared.collections where collection.id.hasPrefix(LocalIDs.playlist) {
                if let playlist = playlists.first(where: { $0.id == collection.id }) {
                    Downloads.shared.update(playlist.music, tracks: playlist.tracks)
                } else {
                    Downloads.shared.remove(collection.id)
                }
            }
        }
    }

    private struct LibrarySnapshot: Codable {
        var spotify: [Music]
        var youtubeMusic: [Music]
        var soundCloud: [Music]
    }

    private func saveLibrary() {
        AppFiles.write(LibrarySnapshot(spotify: spotifyPlaylists, youtubeMusic: youtubePlaylists, soundCloud: soundCloudPlaylists),
                       to: libraryFile)
    }

    /// Whether `start` has run. The window runs it each time it opens, and it can open again after
    /// being closed to the menu bar.
    @ObservationIgnored private var started = false

    func start() async {
        // Looks for the rooms from now on, so the player lists them the first time it is asked.
        _ = Sonos.shared
        guard !started else { return }
        started = true
        Player.shared.onListened = { [history] track, context in history.record(track, context: context) }
        #if os(macOS)
        Updater.shared.start()
        Player.shared.onTrackStarted = { Updater.shared.checkSoon() }
        #endif
        Player.shared.listedOrder = { [weak self] context in
            guard let self else { return nil }
            let page = page(for: context)
            return cachedList(for: page)?.ordered(order(for: page))
        }
        // Files put in the added folders since the last launch appear, deleted ones drop out.
        Task { for folder in LocalFiles.shared.folders { await rescanLocalFolder(folder.id) } }
        spotifyUser = await SpotifySession.shared.username
        youtubeAccount = await YouTubeAccount.shared.info
        soundCloudAccount = await SoundCloud.shared.info
        if onboarding && hasAccount { finishOnboarding() }
        // Once the accounts are read, so a song from one of them can be opened.
        if !onboarding, UserDefaults.standard.bool(forKey: Preferences.resumeAtLaunch) { Player.shared.playRestored() }
        Task { await home.refresh() }
        await refreshLibraries()
    }

    var hasAccount: Bool { spotifyUser != nil || youtubeAccount != nil || soundCloudAccount != nil }

    /// Closes the introduction for good, signed in or not.
    func finishOnboarding() {
        onboarding = false
        UserDefaults.standard.set(true, forKey: Preferences.onboardingDone)
    }

    /// Shows the introduction again, from Settings.
    func showOnboarding() {
        setNowPlaying(false)
        onboarding = true
    }

    func refreshLibraries() async {
        loadingLibraries = true
        defer { loadingLibraries = false }
        async let spotify: Void = refreshSpotify()
        async let youtube: Void = refreshYouTube()
        async let soundCloud: Void = refreshSoundCloud()
        _ = await (spotify, youtube, soundCloud)
        // Outside the library refresh, so the sidebar's progress does not wait for it.
        Task { await refreshDownloadedLists() }
        Task { await refreshLikes() }
    }

    // MARK: Likes

    /// The songs liked on their own service, by id, for the services in `likesKnown`.
    private(set) var likedIDs: Set<String> = []
    /// The services whose likes have been read: only their songs show a heart.
    private(set) var likesKnown: Set<MusicSource> = []
    /// Songs whose like or unlike is on its way.
    @ObservationIgnored private var likesSending: Set<String> = []

    /// Whether [music] can be liked here: a song of a service signed in, whose likes are known.
    func canLike(_ music: Music) -> Bool {
        guard music.kind == .track, likesKnown.contains(music.source) else { return false }
        return switch music.source {
        case .spotify: spotifyUser != nil && music.id.hasPrefix("spotify:track:")
        case .youtubeMusic: youtubeAccount != nil && music.id.hasPrefix(YouTubeIDs.track)
        case .soundCloud: soundCloudAccount != nil && music.id.hasPrefix(SoundCloudIDs.track)
        case .local, .file: false
        }
    }

    func isLiked(_ music: Music) -> Bool { likedIDs.contains(music.id) }

    /// The name of the list a song's like puts it in.
    func likesListName(_ source: MusicSource) -> String {
        switch source {
        case .spotify: "Liked Songs"
        case .youtubeMusic: "Liked Music"
        case .soundCloud: "Likes"
        case .local, .file: ""
        }
    }

    /// Reads the likes of every service signed in, together. A service that cannot be read keeps what
    /// was known.
    func refreshLikes() async {
        let (hasSpotify, hasYouTube, hasSoundCloud) = (spotifyUser != nil, youtubeAccount != nil, soundCloudAccount != nil)
        async let spotify: Set<String>? = hasSpotify ? try? await SpotifyCatalog.shared.likedTrackURIs() : nil
        async let youtube: Set<String>? = hasYouTube
            ? (try? await YouTubeAccount.shared.likedVideoIDs()).map { Set($0.map { YouTubeIDs.track + $0 }) } : nil
        async let soundCloud: Set<String>? = hasSoundCloud
            ? (try? await SoundCloud.shared.likedTrackIDs()).map { Set($0.map { SoundCloudIDs.track + String($0) }) } : nil
        let found: [(MusicSource, Bool, Set<String>?)] = [(.spotify, hasSpotify, await spotify),
                                                          (.youtubeMusic, hasYouTube, await youtube),
                                                          (.soundCloud, hasSoundCloud, await soundCloud)]
        for (source, signedIn, ids) in found {
            if !signedIn {
                likesKnown.remove(source)
                likedIDs = likedIDs.filter { Music(id: $0, title: "", subtitle: "", kind: .track).source != source }
            } else if let ids {
                likedIDs = likedIDs.filter { Music(id: $0, title: "", subtitle: "", kind: .track).source != source }.union(ids)
                likesKnown.insert(source)
            }
        }
    }

    /// Likes [music] on its service, or takes the like back. The heart changes at once; if the service
    /// refuses, it changes back and says why.
    func toggleLike(_ music: Music) {
        guard canLike(music), likesSending.insert(music.id).inserted else { return }
        let liked = !isLiked(music)
        keepLike(music, liked)
        Task {
            defer { likesSending.remove(music.id) }
            do {
                switch music.source {
                case .spotify:
                    try await SpotifyCatalog.shared.setLiked(music.id, liked)
                case .youtubeMusic:
                    try await YouTubeAccount.shared.setLiked(String(music.id.dropFirst(YouTubeIDs.track.count)), liked)
                case .soundCloud:
                    guard let id = Int64(music.id.dropFirst(SoundCloudIDs.track.count)) else { return }
                    try await SoundCloud.shared.setLiked(id, liked)
                case .local, .file:
                    return
                }
            } catch {
                keepLike(music, !liked)
                notice = Notice(title: liked ? "Couldn’t Like the Song" : "Couldn’t Remove the Like", message: error.localizedDescription)
            }
        }
    }

    /// Marks [music] liked or not here, and puts it at the top of its service's list of likes, or takes
    /// it out, if that list was read. A kept list follows.
    private func keepLike(_ music: Music, _ liked: Bool) {
        if liked { likedIDs.insert(music.id) } else { likedIDs.remove(music.id) }
        let list: Music?
        switch music.source {
        case .spotify: list = context(for: .spotifyLiked)
        case .soundCloud: list = context(for: .soundCloudLikes)
        case .youtubeMusic: list = youtubePlaylists.first { $0.id == YouTubeIDs.playlist + "LM" }
        case .local, .file: list = nil
        }
        let key = music.source == .youtubeMusic ? YouTubeIDs.playlist + "LM" : list?.id
        guard let key, var known = trackCache[key] else { return }
        let dated = known.addedAt.count == known.tracks.count && !known.addedAt.isEmpty
        if liked {
            guard !known.tracks.contains(where: { $0.id == music.id }) else { return }
            // Lists of likes keep the newest first.
            known.tracks.insert(music, at: 0)
            if dated { known.addedAt.insert(Date(), at: 0) }
        } else {
            let kept = known.tracks.indices.filter { known.tracks[$0].id != music.id }
            if dated { known.addedAt = kept.map { known.addedAt[$0] } }
            known.tracks = kept.map { known.tracks[$0] }
        }
        trackCache[key] = known
        if let list { Downloads.shared.update(list, tracks: known.tracks) }
        trackCacheEdits += 1
    }

    /// Reads each downloaded list of a service again, so a song taken out of it there (and in no other
    /// downloaded list) is deleted from this Mac, and one put in is fetched. Local playlists follow
    /// their changes as they happen. A list that cannot be read (offline, signed out) keeps what it has.
    func refreshDownloadedLists() async {
        for collection in Downloads.shared.collections {
            let item = collection.item
            guard !item.id.hasPrefix(LocalIDs.prefix), !item.id.hasPrefix(LocalFileIDs.prefix), canOpen(item) else { continue }
            _ = try? await trackList(for: page(for: item), reload: true)
        }
    }

    private func refreshSpotify() async {
        guard spotifyUser != nil else { spotifyPlaylists = []; return }
        do {
            spotifyPlaylists = try await SpotifyCatalog.shared.playlists()
            libraryErrors[.spotify] = nil
            Task { await refreshSpotifyProfile() }
            // Outside the library refresh, so the sidebar's progress does not wait for covers.
            let playlists = spotifyPlaylists
            Task { await loadMissingCovers(playlists) }
        } catch {
            libraryErrors[.spotify] = error.localizedDescription
            if (error as? SpotifyFailure)?.kind == .authRequired { await signOutSpotify() }
        }
    }

    private func refreshYouTube() async {
        guard youtubeAccount != nil else { youtubePlaylists = []; return }
        do {
            youtubePlaylists = try await YouTubeAccount.shared.libraryPlaylists()
            libraryErrors[.youtubeMusic] = nil
        } catch {
            libraryErrors[.youtubeMusic] = error.localizedDescription
        }
    }

    private func refreshSoundCloud() async {
        guard soundCloudAccount != nil else { soundCloudPlaylists = []; return }
        do {
            soundCloudPlaylists = try await SoundCloud.shared.libraryPlaylists()
            libraryErrors[.soundCloud] = nil
        } catch {
            libraryErrors[.soundCloud] = error.localizedDescription
        }
        // A refresh token SoundCloud refused signs the account out.
        soundCloudAccount = await SoundCloud.shared.info
    }

    // MARK: Covers

    /// The picture of [playlist], or the cover built from its tracks; empty while neither is known.
    func cover(for playlist: Music) -> [URL] {
        if let imported = local.playlist(playlist.id) { return playlistCover(from: imported.tracks) }
        return playlist.imageURL.map { [$0] } ?? playlistCovers[playlist.id] ?? []
    }

    /// Builds covers for the Spotify playlists without a picture from their first tracks, four
    /// playlists at a time. A playlist that fails keeps the cover it had.
    private func loadMissingCovers(_ playlists: [Music]) async {
        let bare = playlists.filter { $0.imageURL == nil }.map(\.id)
        var found = [String: [URL]]()
        for start in stride(from: 0, to: bare.count, by: 4) {
            let group = bare[start..<min(start + 4, bare.count)]
            await withTaskGroup(of: (String, [Music]?).self) { tasks in
                for id in group {
                    tasks.addTask { (id, try? await SpotifyCatalog.shared.playlistOpening(id)) }
                }
                for await (id, tracks) in tasks {
                    if let tracks { found[id] = playlistCover(from: tracks) }
                }
            }
        }
        guard !found.isEmpty else { return }
        playlistCovers.merge(found) { $1 }
        saveCovers()
    }

    private func rememberCover(_ playlist: Music, tracks: [Music]) {
        guard playlist.imageURL == nil else { return }
        let cover = playlistCover(from: tracks)
        guard playlistCovers[playlist.id] != cover else { return }
        playlistCovers[playlist.id] = cover
        saveCovers()
    }

    private static let coversKey = "library.playlistCovers"

    private static func savedCovers() -> [String: [URL]] {
        let saved = UserDefaults.standard.dictionary(forKey: coversKey) as? [String: [String]] ?? [:]
        return saved.mapValues { $0.compactMap(URL.init(string:)) }
    }

    private func saveCovers() {
        UserDefaults.standard.set(playlistCovers.mapValues { $0.map(\.absoluteString) }, forKey: Self.coversKey)
    }

    // MARK: Pages

    /// The list of [item] if it needs no request: already read, or kept on this Mac.
    func cachedList(for item: SidebarItem) -> TrackList? {
        _ = trackCacheEdits
        if case .artist(let artist) = item { return TrackList(tracks: history.tracks(by: artist.name)) }
        if case .localFolder(let id) = item {
            let files = LocalFiles.shared.files(in: id)
            return TrackList(tracks: files.map(\.music), addedAt: files.map(\.addedAt))
        }
        if case .playlist(let playlist) = item, playlist.source == .local {
            return TrackList(tracks: local.playlist(playlist.id)?.tracks ?? [])
        }
        return cacheKey(item).flatMap { trackCache[$0] }
    }

    func trackList(for item: SidebarItem, reload: Bool = false) async throws -> TrackList {
        if !reload, let known = cachedList(for: item) { return known }
        guard let key = cacheKey(item) else { return TrackList() }
        if !reload, let running = trackLoads[key] { return try await running.value }
        let load = Task { try await fetchList(item) }
        trackLoads[key] = load
        defer { if trackLoads[key] == load { trackLoads[key] = nil } }
        let list: TrackList
        do {
            list = try await load.value
        } catch {
            // Without the network a downloaded list still opens, with its songs as last seen.
            if let kept = Downloads.shared.collections.first(where: { $0.id == key }) { return TrackList(tracks: kept.tracks) }
            throw error
        }
        // A sign-out meanwhile dropped the request: its answer is not kept.
        if trackLoads[key] == load {
            trackCache[key] = list
            if case .playlist(let playlist) = item { rememberCover(playlist, tracks: list.tracks) }
            if let context = context(for: item) { Downloads.shared.update(context, tracks: list.tracks) }
        }
        return list
    }

    /// The listener's artists, from what they played and from the songs in their playlists and likes
    /// known on this Mac (local playlists, downloads and the lists opened this session).
    func tasteArtists() -> [TasteArtist] {
        let library = local.all.flatMap(\.tracks) + Downloads.shared.collections.flatMap(\.tracks) + trackCache.values.flatMap(\.tracks)
        return NewMusicPicks.taste(plays: history.plays, library: library)
    }

    // MARK: Downloads

    /// Whether [item]'s songs can be kept on this Mac: playlists and lists of likes.
    func canDownload(_ item: SidebarItem) -> Bool {
        switch item {
        case .spotifyLiked, .soundCloudLikes, .playlist: true
        // Local files are on this Mac already.
        case .home, .search, .settings, .accounts, .artist, .localFolder: false
        }
    }

    /// Keeps [item]'s songs on this Mac, reading the list first when it is not known yet.
    func download(_ item: SidebarItem) async {
        guard canDownload(item), var context = context(for: item) else { return }
        do {
            let list = try await trackList(for: item)
            if let playlist = local.playlist(context.id) { context = playlist.music }
            Downloads.shared.keep(context, tracks: list.tracks)
            #if os(iOS)
            let title = title(of: item)
            toast = Downloads.shared.isComplete(context.id)
                ? Toast(message: "“\(title)” is downloaded", systemImage: "arrow.down.circle.fill")
                : Toast(message: "Downloading “\(title)”", systemImage: "arrow.down.circle")
            #endif
        } catch {
            notice = Notice(title: "Download Failed", message: error.localizedDescription)
        }
    }

    func removeDownload(_ item: SidebarItem) {
        guard let key = cacheKey(item) else { return }
        Downloads.shared.remove(key)
    }

    private func fetchList(_ item: SidebarItem) async throws -> TrackList {
        switch item {
        case .spotifyLiked:
            return try await SpotifyCatalog.shared.likedSongs()
        case .soundCloudLikes:
            return try await SoundCloud.shared.likes()
        case .playlist(let playlist):
            if playlist.id.hasPrefix("spotify:album:") {
                return try await SpotifyCatalog.shared.albumTracks(playlist.id)
            }
            if playlist.id.hasPrefix("spotify:") {
                return try await SpotifyCatalog.shared.playlistTracks(playlist.id)
            }
            if playlist.id.hasPrefix(YouTubeIDs.playlist) {
                let id = String(playlist.id.dropFirst(YouTubeIDs.playlist.count))
                let tracks = await YouTubeAccount.shared.signedIn
                    ? try await YouTubeAccount.shared.playlist(id)
                    : try await YouTubeMusic.shared.playlist(id)
                // Liked Music lists the latest like first; other playlists add at the end.
                return TrackList(tracks: tracks, newestFirst: id == "LM")
            }
            if playlist.id.hasPrefix(SoundCloudIDs.playlist), let id = Int64(playlist.id.dropFirst(SoundCloudIDs.playlist.count)) {
                return TrackList(tracks: try await SoundCloud.shared.playlist(id))
            }
            return TrackList()
        case .home, .search, .settings, .accounts, .artist, .localFolder:
            return TrackList()
        }
    }

    /// The key a list is cached and downloaded under.
    func cacheKey(_ item: SidebarItem) -> String? {
        switch item {
        case .spotifyLiked: SpotifyCollectionIDs.liked
        case .soundCloudLikes: SoundCloudIDs.likes
        case .playlist(let playlist): playlist.id
        case .localFolder(let id): id
        case .home, .search, .settings, .accounts, .artist: nil
        }
    }

    // MARK: Order and playing

    func order(for item: SidebarItem) -> TrackOrder {
        cacheKey(item).flatMap { sortOrders[$0] }.flatMap(TrackOrder.init(rawValue:)) ?? .original
    }

    func setOrder(_ order: TrackOrder, for item: SidebarItem) {
        guard let key = cacheKey(item) else { return }
        sortOrders[key] = order == .original ? nil : order.rawValue
        UserDefaults.standard.set(sortOrders, forKey: Preferences.sortOrders)
    }

    /// The sections the sidebar shows: those of the accounts signed in, and the playlists on this Mac.
    var shownSidebarSections: Set<SidebarSection> {
        var shown: Set<SidebarSection> = [.local, .files]
        if spotifyUser != nil { shown.insert(.spotify) }
        if youtubeAccount != nil { shown.insert(.youtubeMusic) }
        if soundCloudAccount != nil { shown.insert(.soundCloud) }
        return shown
    }

    func moveSidebarSection(_ section: SidebarSection, by direction: SidebarSection.Direction) {
        setSidebarSections(SidebarSection.moving(section, by: direction, in: sidebarSections, shown: shownSidebarSections))
    }

    func moveSidebarSection(_ section: SidebarSection, to edge: SidebarSection.Direction) {
        setSidebarSections(SidebarSection.moving(section, to: edge, in: sidebarSections))
    }

    func resetSidebarSections() { setSidebarSections(SidebarSection.allCases) }

    func setSidebarSections(_ order: [SidebarSection]) {
        sidebarSections = order
        if order == SidebarSection.allCases {
            UserDefaults.standard.removeObject(forKey: Preferences.sidebarSections)
        } else {
            UserDefaults.standard.set(order.map(\.rawValue), forKey: Preferences.sidebarSections)
        }
    }

    /// What the listening history notes a song as played from.
    func context(for item: SidebarItem) -> Music? {
        switch item {
        case .spotifyLiked: Music(id: SpotifyCollectionIDs.liked, title: "Liked Songs", subtitle: "Spotify", kind: .playlist)
        case .soundCloudLikes: Music(id: SoundCloudIDs.likes, title: "Likes", subtitle: "SoundCloud", kind: .playlist)
        case .playlist(let playlist): playlist
        case .localFolder(let id): LocalFiles.shared.music(of: id)
        case .home, .search, .settings, .accounts, .artist: nil
        }
    }

    /// The page of the artist named [name] among the credits of [track].
    func openArtist(_ name: String, of track: Music) {
        open(.artist(ArtistRef(name: name, track: track.id.hasPrefix("spotify:track:") ? track.id : nil)))
    }

    /// The page of a playlist, album or artist.
    func page(for music: Music) -> SidebarItem {
        if music.id == SpotifyCollectionIDs.liked { return .spotifyLiked }
        if music.id == SoundCloudIDs.likes { return .soundCloudLikes }
        if music.id.hasPrefix(LocalFileIDs.folder) { return .localFolder(music.id) }
        if music.kind == .artist {
            return .artist(ArtistRef(name: music.title, spotifyID: music.id.hasPrefix("spotify:artist:") ? music.id : nil))
        }
        // The library's own row, so the sidebar highlights it.
        let library = spotifyPlaylists + youtubePlaylists + soundCloudPlaylists + local.all.map(\.music)
        return .playlist(library.first { $0.id == music.id } ?? music)
    }

    /// Whether [playlist] can still be opened: not removed, and its account still signed in.
    func canOpen(_ playlist: Music) -> Bool {
        if playlist.id == SoundCloudIDs.likes { return soundCloudAccount != nil }
        return switch playlist.source {
        case .local: local.playlist(playlist.id) != nil
        case .file: playlist.id == LocalFileIDs.addedFiles || LocalFiles.shared.folder(playlist.id) != nil
        case .spotify: spotifyUser != nil
        case .youtubeMusic, .soundCloud: true
        }
    }

    /// Plays a whole collection in its chosen order, reading it first if needed.
    func play(_ item: SidebarItem, shuffled: Bool = false) {
        guard item.isCollection else { return }
        playRequest += 1
        let request = playRequest
        startingPlayback = item
        Task {
            defer { if request == playRequest { startingPlayback = nil } }
            do {
                let tracks = try await trackList(for: item).ordered(order(for: item))
                guard request == playRequest else { return }
                guard !tracks.isEmpty else {
                    notice = Notice(title: "Nothing to Play", message: "This list has no songs.")
                    return
                }
                Player.shared.play(tracks, startAt: 0, context: context(for: item), shuffled: shuffled)
            } catch {
                guard request == playRequest else { return }
                notice = Notice(title: "Couldn’t Play", message: error.localizedDescription)
            }
        }
    }

    // MARK: Local playlists

    /// Makes a local playlist of [tracks] (none by default) and opens it unless told not to. A blank
    /// name becomes "New Playlist".
    @discardableResult
    func createLocalPlaylist(named name: String, tracks: [Music] = [], opening: Bool = true) -> LocalPlaylist {
        let name = name.trimmed
        let playlist = local.add(name: name.isEmpty ? "New Playlist" : name, tracks: [])
        local.add(tracks, to: playlist.id)
        let made = local.playlist(playlist.id) ?? playlist
        if opening { open(.playlist(made.music)) }
        return made
    }

    /// A local playlist as a CSV file in the Android app's format: its text and a file name for it.
    func playlistCSV(_ id: String) -> (name: String, fileName: String, text: String)? {
        guard let playlist = local.playlist(id) else { return nil }
        let text = PlaylistCSV.write(name: playlist.name, tracks: playlist.tracks) { LocalFiles.shared.url(for: $0.id) }
        // A name that is a path elsewhere is not one here.
        let fileName = playlist.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".csv"
        return (playlist.name, fileName, text)
    }

    #if os(macOS)
    /// Saves a local playlist as a CSV file, where the user chooses, in the Android app's format.
    func exportPlaylist(_ id: String) {
        guard let (name, fileName, text) = playlistCSV(id) else { return }
        let panel = NSSavePanel()
        panel.title = "Export “\(name)”"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = fileName
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
            } catch {
                self?.notice = Notice(title: "Export Failed", message: error.localizedDescription)
            }
        }
    }
    #endif

    /// Adds the playlists of CSV files exported by the Android app, and opens the first.

    func importPlaylists(from files: [URL]) {
        var added = [LocalPlaylist]()
        var skipped = 0
        var problems = [String]()
        for file in files {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            do {
                let found = try PlaylistCSV.read(Data(contentsOf: file), fallbackName: file.deletingPathExtension().lastPathComponent)
                added.append(local.add(name: found.name, tracks: found.tracks))
                skipped += found.skipped
            } catch {
                problems.append("\(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if let first = added.first { open(.playlist(first.music)) }
        if skipped > 0 {
            problems.append("\(formatSongCount(skipped)) left out: files on the phone and add-on tracks cannot play on the \(deviceName).")
        }
        if !problems.isEmpty {
            notice = Notice(title: added.isEmpty ? "Import Failed" : "Imported With Exceptions", message: problems.joined(separator: "\n"))
        }
    }

    /// Removes the rows [rows] of a local playlist's page, which lists [shown] in the chosen order.
    /// Takes rows of the page out of a local playlist: [rows] are places in the list as the page orders it.
    func removeRows(_ rows: Set<Int>, from id: String) {
        guard let playlist = local.playlist(id) else { return }
        let listed = TrackList(tracks: playlist.tracks).places(order(for: .playlist(playlist.music)))
        local.remove(at: Set(rows.filter(listed.indices.contains).map { listed[$0] }), from: id)
    }

    // MARK: Local audio files

    /// Adds [urls] to Local Audio Files: each folder as a folder of its own, searched for audio files,
    /// and audio files chosen on their own to Added Files. With [playlistID], the songs go to that local
    /// playlist too; without, the first folder added (or Added Files) opens unless [opening] is false.
    /// Files that cannot play are named in a notice.
    func addLocalFiles(_ urls: [URL], to playlistID: String? = nil) {
        Task { await importLocalFiles(urls, to: playlistID) }
    }

    // MARK: Adding to the services' playlists

    /// The Spotify playlists songs can be added to: those of the account signed in.
    var editableSpotifyPlaylists: [Music] {
        guard let user = spotifyUser else { return [] }
        return spotifyPlaylists.filter { $0.owner == user }
    }

    /// The SoundCloud playlists songs can be added to: those the account made.
    var editableSoundCloudPlaylists: [Music] {
        guard let account = soundCloudAccount else { return [] }
        return soundCloudPlaylists.filter { $0.owner == String(account.id) }
    }

    /// Whether [tracks] can go to a Spotify playlist: all of them from Spotify, with an account signed in.
    func canAddToSpotify(_ tracks: [Music]) -> Bool {
        spotifyUser != nil && Self.all(tracks, startWith: "spotify:track:")
    }

    func canAddToYouTube(_ tracks: [Music]) -> Bool {
        youtubeAccount != nil && Self.all(tracks, startWith: YouTubeIDs.track)
    }

    func canAddToSoundCloud(_ tracks: [Music]) -> Bool {
        soundCloudAccount != nil && Self.all(tracks, startWith: SoundCloudIDs.track)
    }

    private static func all(_ tracks: [Music], startWith prefix: String) -> Bool {
        !tracks.isEmpty && tracks.allSatisfy { $0.id.hasPrefix(prefix) }
    }

    /// The YouTube Music playlists [tracks] can go to, as YouTube Music lists them, with whether each
    /// already has them all. A playlist of the library keeps its cover.
    func youtubePlaylistChoices(for tracks: [Music]) async throws -> [(playlist: Music, containsAll: Bool)] {
        let options = try await YouTubeAccount.shared.addOptions(for: tracks.map { String($0.id.dropFirst(YouTubeIDs.track.count)) })
        return options.map { option in
            let id = YouTubeIDs.playlist + option.playlistID
            let playlist = youtubePlaylists.first { $0.id == id } ?? Music(id: id, title: option.title, subtitle: "", kind: .playlist)
            return (playlist, option.containsAll)
        }
    }

    /// Adds [tracks] at the end of the Spotify [playlist].
    func addToSpotifyPlaylist(_ tracks: [Music], playlist: Music) async throws {
        try await SpotifyCatalog.shared.addTracks(tracks.map(\.id), to: playlist.id)
        keepAdded(tracks, in: playlist)
    }

    func addToYouTubePlaylist(_ tracks: [Music], playlist: Music) async throws {
        try await YouTubeAccount.shared.add(tracks.map { String($0.id.dropFirst(YouTubeIDs.track.count)) }, toPlaylist: playlist.id)
        keepAdded(tracks, in: playlist)
    }

    func addToSoundCloudPlaylist(_ tracks: [Music], playlist: Music) async throws {
        guard let id = Int64(playlist.id.dropFirst(SoundCloudIDs.playlist.count)) else {
            throw SoundCloudFailure(message: "This is not a SoundCloud playlist.")
        }
        let ids = tracks.compactMap { Int64($0.id.dropFirst(SoundCloudIDs.track.count)) }
        try await SoundCloud.shared.add(ids, toPlaylist: id)
        keepAdded(tracks, in: playlist)
    }

    /// The songs just added to a service's playlist join the list kept here, if it was read: the
    /// service may still answer with the old list for a moment, so it is not read back.
    private func keepAdded(_ tracks: [Music], in playlist: Music) {
        guard var list = trackCache[playlist.id] else { return }
        if list.addedAt.count == list.tracks.count, !list.addedAt.isEmpty {
            list.addedAt += Array(repeating: Date(), count: tracks.count)
        }
        list.tracks += tracks
        trackCache[playlist.id] = list
        // A kept playlist keeps the new songs too.
        Downloads.shared.update(playlist, tracks: list.tracks)
        trackCacheEdits += 1
    }

    /// What `addLocalFiles` does, awaited: the tracks of the audio files found, new or already added.
    @discardableResult
    func importLocalFiles(_ urls: [URL], to playlistID: String? = nil, opening: Bool = true) async -> [Music] {
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        let addition = await LocalFiles.shared.add(urls)
        let (tracks, skipped) = (addition.tracks, addition.skipped)
        if let playlistID {
            local.add(tracks, to: playlistID)
        } else if opening, let shown = addition.folders.first ?? (tracks.isEmpty ? nil : LocalFileIDs.addedFiles) {
            open(.localFolder(shown))
        }
        if tracks.isEmpty, skipped.isEmpty {
            notice = Notice(title: "No Audio Files", message: "There are no audio files among the items chosen.")
        } else if !skipped.isEmpty {
            let names = skipped.prefix(8).joined(separator: "\n") + (skipped.count > 8 ? "\n…" : "")
            notice = Notice(title: tracks.isEmpty ? "Files Not Added" : "Some Files Not Added",
                            message: "These files cannot be played on this \(deviceName):\n\(names)")
        }
        return tracks
    }

    /// Searches an added folder again; files gone from it leave the local playlists too.
    func rescanLocalFolder(_ id: String) async {
        let gone = await LocalFiles.shared.rescan(id)
        dropFromPlaylists(gone)
    }

    /// Stops listing an added folder; its files leave the local playlists too, and stay on disk.
    func removeLocalFolder(_ id: String) {
        dropFromPlaylists(LocalFiles.shared.removeFolder(id))
        if case .localFolder(let shown) = selection, shown == id { selection = .localFolder(LocalFileIDs.addedFiles) }
    }

    private func dropFromPlaylists(_ trackIDs: [String]) {
        guard !trackIDs.isEmpty else { return }
        let gone = trackIDs.map { Music(id: $0, title: "", subtitle: "", kind: .track) }
        for playlist in local.all where gone.contains(where: playlist.contains) { local.remove(gone, from: playlist.id) }
    }

    /// Takes files out of Local Audio Files and out of the local playlists; the files stay on disk.
    func removeLocalFiles(_ tracks: [Music]) {
        let files = tracks.filter(\.isLocalFile)
        guard !files.isEmpty else { return }
        for playlist in local.all where files.contains(where: playlist.contains) { local.remove(files, from: playlist.id) }
        LocalFiles.shared.remove(Set(files.map(\.id)))
    }

    /// Renames a local playlist; its page, if open, shows the new name.
    func renameLocalPlaylist(_ id: String, to name: String) {
        local.rename(id, to: name)
        guard let renamed = local.playlist(id) else { return }
        if case .playlist(let item) = selection, item.id == id { selection = .playlist(renamed.music) }
    }

    func removeLocalPlaylist(_ id: String) {
        local.remove(id)
        if case .playlist(let item) = selection, item.id == id { selection = .home }
    }

    /// Searches the chosen services at once; a service that fails leaves the others' results. With
    /// `.file`, the audio files on this Mac whose title, artist or album hold every word come first.
    func search(_ query: String, in sources: Set<MusicSource>) async -> SearchResults {
        let text = query.trimmed
        guard !text.isEmpty else { return SearchResults() }
        var files = [Music]()
        if sources.contains(.file) {
            let all = LocalFiles.shared.tracks
            files = TrackSearch.places(in: all, matching: text).map { all[$0] }
        }
        let spotifyOn = sources.contains(.spotify) && spotifyUser != nil
        async let spotify = attempt(spotifyOn) { try await SpotifyCatalog.shared.search(text) }
        async let youtube = attempt(sources.contains(.youtubeMusic)) { try await YouTubeMusic.shared.search(text) }
        // An extra, like the music videos among the songs: without it the songs still show.
        async let youtubePlaylists = attempt(sources.contains(.youtubeMusic)) { try await YouTubeMusic.shared.searchPlaylists(text) }
        async let soundCloud = attempt(sources.contains(.soundCloud)) { try await SoundCloud.shared.searchTracks(text) }
        var results = SearchResults()
        for (label, result) in [("Spotify", await spotify), ("YouTube Music", await youtube), ("SoundCloud", await soundCloud)] {
            switch result {
            case .success(let found):
                results.tracks += found.filter { $0.kind == .track }
                if label == "Spotify" {
                    results.artists = Array(found.filter { $0.kind == .artist }.prefix(Self.searchedArtists))
                    results.playlists = Array(found.filter { $0.kind == .playlist }.prefix(Self.searchedPlaylists))
                }
            case .failure(let error): results.errors.append("\(label): \(error.localizedDescription)")
            }
        }
        if case .success(let found) = await youtubePlaylists { results.playlists += found.prefix(Self.searchedPlaylists) }
        results.tracks = SearchResults.interleave(files + results.tracks)
        results.playlists = SearchResults.interleave(results.playlists)
        return results
    }

    /// How many artists a search shows at most.
    static let searchedArtists = 12
    /// How many playlists of each service a search shows at most.
    static let searchedPlaylists = 12

    // MARK: Spotify

    func signInSpotify(email: String) {
        startSpotifySignIn { session, code in try await session.signIn(email: email, code: code) }
    }

    func signInSpotify(username: String, password: String) {
        startSpotifySignIn { session, code in try await session.signIn(username: username, password: password, code: code) }
    }

    private func startSpotifySignIn(_ run: @escaping (SpotifySession, @escaping @Sendable (Int) async throws -> String) async throws -> Void) {
        spotifySignIn = .working
        Task {
            do {
                try await run(SpotifySession.shared) { length in try await self.askCode(length) }
                spotifyUser = await SpotifySession.shared.username
                spotifySignIn = .idle
                await refreshSpotify()
            } catch {
                codeContinuation = nil
                spotifySignIn = .failed(error.localizedDescription)
            }
        }
    }

    private func askCode(_ length: Int) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            codeContinuation?.resume(throwing: CancellationError())
            codeContinuation = continuation
            spotifySignIn = .awaitingCode(length: length)
        }
    }

    func submitSpotifyCode(_ code: String) {
        guard let continuation = codeContinuation else { return }
        codeContinuation = nil
        spotifySignIn = .working
        continuation.resume(returning: code.trimmed)
    }

    func cancelSpotifySignIn() {
        codeContinuation?.resume(throwing: SpotifyFailure(message: "Sign-in cancelled."))
        codeContinuation = nil
        spotifySignIn = .idle
    }

    /// Signs Spotify in with the code and ID token Google returned in the browser window.
    func connectSpotifyGoogle(code: String?, idToken: String?) async throws {
        spotifySignIn = .working
        do {
            try await SpotifySession.shared.signInGoogle(authCode: code, idToken: idToken, redirectURI: SpotifyGoogle.redirectURI)
            spotifyUser = await SpotifySession.shared.username
            spotifySignIn = .idle
            await refreshSpotify()
        } catch {
            spotifySignIn = .failed(error.localizedDescription)
            throw error
        }
    }

    /// The account page falls back to the username while the profile is unknown or cannot be read.
    private func refreshSpotifyProfile() async {
        guard let profile = try? await SpotifyCatalog.shared.profile(), profile.username == spotifyUser else { return }
        spotifyProfile = profile
        UserDefaults.standard.set(try? JSONEncoder().encode(profile), forKey: Self.profileKey)
    }

    private static let profileKey = "spotify.profile"

    private static func savedProfile() -> SpotifyProfile? {
        UserDefaults.standard.data(forKey: profileKey).flatMap { try? JSONDecoder().decode(SpotifyProfile.self, from: $0) }
    }

    func signOutSpotify() async {
        await SpotifySession.shared.signOut()
        spotifyUser = nil
        spotifyProfile = nil
        UserDefaults.standard.removeObject(forKey: Self.profileKey)
        spotifyPlaylists = []
        clearCache(prefix: "spotify:")
        if case .playlist(let item) = selection, item.source == .spotify { selection = .home }
        if selection == .spotifyLiked { selection = .home }
    }

    // MARK: YouTube Music

    func connectYouTube(cookie: String, visitorData: String?, dataSyncID: String?) async throws {
        youtubeAccount = try await YouTubeAccount.shared.connect(cookie: cookie, visitorData: visitorData, dataSyncID: dataSyncID)
        // The suggestions become the account's own.
        Task { await home.refresh(force: true) }
        await refreshYouTube()
    }

    func signOutYouTube() async {
        await YouTubeAccount.shared.signOut()
        youtubeAccount = nil
        youtubePlaylists = []
        clearCache(prefix: YouTubeIDs.prefix)
        if case .playlist(let item) = selection, item.source == .youtubeMusic { selection = .home }
        Task { await home.refresh(force: true) }
    }

    // MARK: SoundCloud

    func connectSoundCloud(token: String, refreshToken: String?) async throws {
        soundCloudAccount = try await SoundCloud.shared.connect(token: token, refreshToken: refreshToken)
        clearCache(prefix: SoundCloudIDs.prefix)
        await refreshSoundCloud()
    }

    func signOutSoundCloud() async {
        await SoundCloud.shared.signOut()
        soundCloudAccount = nil
        soundCloudPlaylists = []
        clearCache(prefix: SoundCloudIDs.prefix)
        if case .playlist(let item) = selection, item.source == .soundCloud { selection = .home }
        if selection == .soundCloudLikes { selection = .home }
    }

    private func clearCache(prefix: String) {
        trackCache = trackCache.filter { !$0.key.hasPrefix(prefix) }
        trackLoads = trackLoads.filter { !$0.key.hasPrefix(prefix) }
    }
}

private func attempt(_ enabled: Bool, _ body: () async throws -> [Music]) async -> Result<[Music], Error> {
    guard enabled else { return .success([]) }
    do { return .success(try await body()) } catch { return .failure(error) }
}
