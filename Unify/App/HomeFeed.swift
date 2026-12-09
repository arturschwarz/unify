import Foundation
import Observation

/// What the Home page gets from YouTube Music: its suggestions (personal when signed in to Google)
/// and the new releases. Read once an hour at most, or when asked.
@MainActor
@Observable
final class HomeFeed {
    private(set) var suggestions: [HomeShelf] = []
    private(set) var releases: [HomeShelf] = []
    private(set) var loading = false
    private(set) var error: String?

    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var generation = 0

    func refresh(force: Bool = false) async {
        if !force {
            if loading { return }
            if let loadedAt, Date().timeIntervalSince(loadedAt) < 3600 { return }
        }
        generation += 1
        let attempt = generation
        loading = true
        async let suggested = Self.capture { try await Self.suggestedShelves() }
        async let released = Self.capture { try await YouTubeMusic.shared.newReleaseShelves() }
        let (home, new) = await (suggested, released)
        // A later refresh (an account signed in or out meanwhile) has the say.
        guard attempt == generation else { return }
        loading = false
        // A page that fails keeps what it showed before.
        if case .success(let shelves) = home { suggestions = shelves }
        if case .success(let shelves) = new { releases = shelves }
        switch (home, new) {
        case (.failure(let failure), _), (_, .failure(let failure)):
            error = failure.localizedDescription
            loadedAt = nil
        default:
            error = nil
            loadedAt = Date()
        }
    }

    /// The signed-in listener's own Home; the anonymous one without an account, or when theirs fails.
    private static func suggestedShelves() async throws -> [HomeShelf] {
        if await YouTubeAccount.shared.signedIn, let own = try? await YouTubeAccount.shared.homeShelves(), !own.isEmpty {
            return own
        }
        return try await YouTubeMusic.shared.homeShelves()
    }

    private static func capture(_ body: () async throws -> [HomeShelf]) async -> Result<[HomeShelf], Error> {
        do { return .success(try await body()) } catch { return .failure(error) }
    }
}
