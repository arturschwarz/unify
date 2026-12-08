import Foundation
import SwiftUI
import Observation

enum SidebarItem: Hashable {
    case search
    /// Opened from the toolbar's account button; not listed in the sidebar.
    case accounts
    case spotifyLiked
    case soundCloudLikes
    case playlist(Music)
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

    var selection: SidebarItem? = .search
    /// Whether the large player covers the window.
    private(set) var nowPlayingShown = false

    func setNowPlaying(_ shown: Bool) {
        withAnimation(.smooth(duration: 0.3)) { nowPlayingShown = shown }
    }
    /// The text of the sidebar's search field, kept while other pages are shown.
    var searchQuery = ""
    /// Counts Return presses in the search field, each of which searches at once.
    var searchSubmissions = 0
    private(set) var spotifyUser: String?
    /// The display name and picture of [spotifyUser], kept between launches.
    private(set) var spotifyProfile: SpotifyProfile? = AppModel.savedProfile()
    private(set) var youtubeAccount: YouTubeAccountInfo?
    private(set) var soundCloudAccount: SoundCloudAccountInfo?

    private(set) var spotifyPlaylists: [Music] = []
    private(set) var youtubePlaylists: [Music] = []
    private(set) var soundCloudPlaylists: [Music] = []
    private(set) var libraryErrors: [MusicSource: String] = [:]
    /// Covers built from the tracks of playlists that have no picture, by playlist id. Kept between
    /// launches (they are public image addresses), so the sidebar shows them before they are refreshed.
    private(set) var playlistCovers: [String: [URL]] = AppModel.savedCovers()
    private(set) var loadingLibraries = false

    var spotifySignIn: SpotifySignIn = .idle
    @ObservationIgnored private var codeContinuation: CheckedContinuation<String, Error>?
    @ObservationIgnored private var trackCache: [String: [Music]] = [:]

    func start() async {
        spotifyUser = await SpotifySession.shared.username
        youtubeAccount = await YouTubeAccount.shared.info
        soundCloudAccount = await SoundCloud.shared.info
        if spotifyUser == nil && youtubeAccount == nil && soundCloudAccount == nil { selection = .accounts }
        await refreshLibraries()
    }

    func refreshLibraries() async {
        loadingLibraries = true
        defer { loadingLibraries = false }
        async let spotify: Void = refreshSpotify()
        async let youtube: Void = refreshYouTube()
        async let soundCloud: Void = refreshSoundCloud()
        _ = await (spotify, youtube, soundCloud)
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
        playlist.imageURL.map { [$0] } ?? playlistCovers[playlist.id] ?? []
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

    func cachedTracks(for item: SidebarItem) -> [Music]? { cacheKey(item).flatMap { trackCache[$0] } }

    func tracks(for item: SidebarItem, reload: Bool = false) async throws -> [Music] {
        guard let key = cacheKey(item) else { return [] }
        if !reload, let known = trackCache[key] { return known }
        let tracks: [Music]
        switch item {
        case .spotifyLiked:
            tracks = try await SpotifyCatalog.shared.likedSongs()
        case .soundCloudLikes:
            tracks = try await SoundCloud.shared.likes()
        case .playlist(let playlist):
            if playlist.id.hasPrefix("spotify:") {
                tracks = try await SpotifyCatalog.shared.playlistTracks(playlist.id)
            } else if playlist.id.hasPrefix(YouTubeIDs.playlist) {
                let id = String(playlist.id.dropFirst(YouTubeIDs.playlist.count))
                tracks = await YouTubeAccount.shared.signedIn
                    ? try await YouTubeAccount.shared.playlist(id)
                    : try await YouTubeMusic.shared.playlist(id)
            } else if playlist.id.hasPrefix(SoundCloudIDs.playlist), let id = Int64(playlist.id.dropFirst(SoundCloudIDs.playlist.count)) {
                tracks = try await SoundCloud.shared.playlist(id)
            } else {
                tracks = []
            }
        case .search, .accounts:
            tracks = []
        }
        trackCache[key] = tracks
        if case .playlist(let playlist) = item { rememberCover(playlist, tracks: tracks) }
        return tracks
    }

    private func cacheKey(_ item: SidebarItem) -> String? {
        switch item {
        case .spotifyLiked: "spotify:liked"
        case .soundCloudLikes: SoundCloudIDs.likes
        case .playlist(let playlist): playlist.id
        case .search, .accounts: nil
        }
    }

    /// Searches the chosen services at once; a service that fails leaves the others' results.
    func search(_ query: String, in sources: Set<MusicSource>) async -> (tracks: [Music], errors: [String]) {
        let text = query.trimmed
        guard !text.isEmpty else { return ([], []) }
        let spotifyOn = sources.contains(.spotify) && spotifyUser != nil
        async let spotify = attempt(spotifyOn) { try await SpotifyCatalog.shared.search(text) }
        async let youtube = attempt(sources.contains(.youtubeMusic)) { try await YouTubeMusic.shared.search(text) }
        async let soundCloud = attempt(sources.contains(.soundCloud)) { try await SoundCloud.shared.searchTracks(text) }
        var tracks = [Music]()
        var errors = [String]()
        for (label, result) in [("Spotify", await spotify), ("YouTube Music", await youtube), ("SoundCloud", await soundCloud)] {
            switch result {
            case .success(let found): tracks += found.filter { $0.kind == .track }
            case .failure(let error): errors.append("\(label): \(error.localizedDescription)")
            }
        }
        return (tracks, errors)
    }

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
        if case .playlist(let item) = selection, item.source == .spotify { selection = .search }
        if selection == .spotifyLiked { selection = .search }
    }

    // MARK: YouTube Music

    func connectYouTube(cookie: String, visitorData: String?, dataSyncID: String?) async throws {
        youtubeAccount = try await YouTubeAccount.shared.connect(cookie: cookie, visitorData: visitorData, dataSyncID: dataSyncID)
        await refreshYouTube()
    }

    func signOutYouTube() async {
        await YouTubeAccount.shared.signOut()
        youtubeAccount = nil
        youtubePlaylists = []
        clearCache(prefix: YouTubeIDs.prefix)
        if case .playlist(let item) = selection, item.source == .youtubeMusic { selection = .search }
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
        if case .playlist(let item) = selection, item.source == .soundCloud { selection = .search }
        if selection == .soundCloudLikes { selection = .search }
    }

    private func clearCache(prefix: String) {
        trackCache = trackCache.filter { !$0.key.hasPrefix(prefix) }
    }
}

private func attempt(_ enabled: Bool, _ body: () async throws -> [Music]) async -> Result<[Music], Error> {
    guard enabled else { return .success([]) }
    do { return .success(try await body()) } catch { return .failure(error) }
}
