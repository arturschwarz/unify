package de.arturschwarz.unify.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import de.arturschwarz.unify.core.ListeningHistory
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.Play
import de.arturschwarz.unify.core.YouTubeIDs
import de.arturschwarz.unify.core.folded
import de.arturschwarz.unify.youtube.ArtistPage
import de.arturschwarz.unify.youtube.HomeShelf
import de.arturschwarz.unify.youtube.YouTubeAccount
import de.arturschwarz.unify.youtube.YouTubeMusic
import de.arturschwarz.unify.youtube.YouTubeParsing
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.Calendar

/**
 * What the Home page gets from YouTube Music: its suggestions (personal when signed in to Google) and
 * the new releases. Read once an hour at most, or when asked.
 */
class HomeFeed {
    var suggestions: List<HomeShelf> by mutableStateOf(emptyList())
        private set
    var releases: List<HomeShelf> by mutableStateOf(emptyList())
        private set
    /** Whether the new music is picked for the listener, rather than what everyone sees. */
    var releasesArePersonal: Boolean by mutableStateOf(false)
        private set
    var loading: Boolean by mutableStateOf(false)
        private set
    var error: String? by mutableStateOf(null)
        private set
    /** The listener's artists, asked for at each refresh. */
    var taste: () -> List<TasteArtist> = { emptyList() }
    private var loadedAt: Long? = null
    private var generation = 0

    suspend fun refresh(force: Boolean = false) {
        if (!force) {
            if (loading) return
            loadedAt?.let { if (System.currentTimeMillis() - it < 3_600_000) return }
        }
        generation++
        val attempt = generation
        loading = true
        val taste = taste()
        val (home, new, mine) = coroutineScope {
            val suggested = async { runCatching { suggestedShelves() } }
            val released = async { runCatching { YouTubeMusic.newReleaseShelves() } }
            val personal = async { NewMusicFeed.releases(taste) }
            Triple(suggested.await(), released.await(), personal.await())
        }
        // A later refresh (an account signed in or out meanwhile) has the say.
        if (attempt != generation) return
        loading = false
        // A page that fails keeps what it showed before.
        home.getOrNull()?.let { suggestions = it }
        val everyone = new.getOrNull()?.flatMap { it.items } ?: emptyList()
        val year = Calendar.getInstance().get(Calendar.YEAR)
        val picked = NewMusicPicks.shelves(mine.first, mine.second, everyone, year)
        if (picked.isNotEmpty()) {
            releases = picked
            releasesArePersonal = true
        } else {
            new.getOrNull()?.let {
                // Nothing new from anyone the listener likes (or nothing known of them yet).
                releases = it
                releasesArePersonal = false
            }
        }
        val failure = home.exceptionOrNull() ?: new.exceptionOrNull()
        if (failure != null) {
            error = failure.message
            loadedAt = null
        } else {
            error = null
            loadedAt = System.currentTimeMillis()
        }
    }

    /** The signed-in listener's own Home; the anonymous one without an account, or when theirs fails. */
    private suspend fun suggestedShelves(): List<HomeShelf> {
        if (YouTubeAccount.signedIn) runCatching { YouTubeAccount.homeShelves() }.getOrNull()?.takeIf { it.isNotEmpty() }?.let { return it }
        return YouTubeMusic.homeShelves()
    }
}

/** An artist the listener likes, and how much: from the songs played and the songs kept. */
data class TasteArtist(val name: String, val weight: Double)

/** The releases of one artist's page, as Home weighs them. */
data class ArtistReleases(val artist: String, val weight: Double, val releases: List<Music>)

/**
 * How Home's new music is picked: new releases by the artists the listener plays and keeps, then by
 * the artists those relate, and the new releases everyone sees only where they come from one of those
 * artists. Only this year's and last year's.
 */
object NewMusicPicks {
    const val PLAY_WEIGHT = 3.0
    const val KEPT_WEIGHT = 1.0
    const val PER_ARTIST = 3
    const val SHELF_LIMIT = 18

    /** The listener's artists, most liked first. A song counts for the first artist it credits. */
    fun taste(plays: List<Play>, library: List<Music>, limit: Int = 12): List<TasteArtist> {
        val weights = LinkedHashMap<String, Pair<String, Double>>()
        fun add(track: Music, weight: Double) {
            if (track.kind != MusicKind.track) return
            val name = ListeningHistory.firstCredit(track.subtitle) ?: return
            val key = name.lowercase()
            weights[key] = (weights[key]?.first ?: name) to ((weights[key]?.second ?: 0.0) + weight)
        }
        for (play in plays) add(play.track, PLAY_WEIGHT)
        for (track in library.distinctBy { it.id }) add(track, KEPT_WEIGHT)
        return weights.values.sortedWith { a, b -> if (a.second == b.second) a.first.compareTo(b.first) else b.second.compareTo(a.second) }
            .take(limit).map { TasteArtist(it.first, it.second) }
    }

    /** Whether [release] came out in [year] or the year before. */
    fun isNew(release: Music, year: Int): Boolean {
        val released = YouTubeParsing.releaseYear(release.subtitle) ?: return false
        return released == year || released == year - 1
    }

    /** Home's new music: "New from Your Artists", then "New for Your Taste". */
    fun shelves(own: List<ArtistReleases>, related: List<ArtistReleases>, everyone: List<Music>, year: Int): List<HomeShelf> {
        val mine = ranked(own, year)
        val near = ranked(related, year, mine.map { it.id }.toSet())
        val seen = (mine + near).map { it.id }.toMutableSet()
        val known = (own + related).map { it.artist.lowercase() }.toSet()
        val matching = everyone.filter { item -> item.kind != MusicKind.artist && seen.add(item.id) && credits(item.subtitle).any { it in known } }
        val taste = near + matching
        return listOf(
            HomeShelf("New from Your Artists", mine.take(SHELF_LIMIT)),
            HomeShelf("New for Your Taste", capped(taste).take(SHELF_LIMIT)),
        ).filter { it.items.isNotEmpty() }
    }

    private fun ranked(pages: List<ArtistReleases>, year: Int, excluded: Set<String> = emptySet()): List<Music> {
        val seen = excluded.toMutableSet()
        val entries = pages.flatMap { page -> page.releases.filter { isNew(it, year) && seen.add(it.id) }.map { page to it } }
        val sorted = entries.sortedWith { a, b ->
            val yearA = YouTubeParsing.releaseYear(a.second.subtitle) ?: 0
            val yearB = YouTubeParsing.releaseYear(b.second.subtitle) ?: 0
            if (yearA == yearB) b.first.weight.compareTo(a.first.weight) else yearB.compareTo(yearA)
        }
        return capped(sorted.map { it.second })
    }

    private fun capped(items: List<Music>): List<Music> {
        val counts = HashMap<String, Int>()
        return items.filter { item ->
            val artist = credits(item.subtitle).firstOrNull() ?: ""
            val count = (counts[artist] ?: 0) + 1
            counts[artist] = count
            count <= PER_ARTIST
        }
    }

    /** The names a release line credits, lowercased: "Single • A, B & C" gives a, b and c. */
    fun credits(subtitle: String): List<String> {
        val labels = setOf("single", "album", "ep", "song", "video")
        return subtitle.split(" • ")
            .filter { it.trim().lowercase() !in labels && YouTubeParsing.releaseYear(it) == null }
            .flatMap { it.split(", ") }
            .flatMap { it.split(" & ") }
            .map { it.trim().lowercase() }
            .filter { it.isNotEmpty() }
    }
}

/** Reads the artist pages Home's new music is picked from. Pages are kept for an hour. */
object NewMusicFeed {
    const val OWN_ARTISTS = 8
    const val RELATED_ARTISTS = 8
    private val lock = Mutex()
    private val ids = HashMap<String, String>()
    private val pages = HashMap<String, Pair<ArtistPage, Long>>()

    /** The listener's artists' releases, and those of the artists they relate. */
    suspend fun releases(taste: List<TasteArtist>): Pair<List<ArtistReleases>, List<ArtistReleases>> = coroutineScope {
        val artists = taste.take(OWN_ARTISTS)
        val found = artists.map { artist -> async { page(artist.name) } }.awaitAll()
        val own = mutableListOf<ArtistReleases>()
        val closeness = LinkedHashMap<String, Pair<Music, Int>>()
        val mine = artists.map { it.name.lowercase() }.toSet()
        artists.forEachIndexed { index, artist ->
            val page = found[index] ?: return@forEachIndexed
            own.add(ArtistReleases(artist.name, artist.weight, page.releases))
            for (related in page.related) {
                if (related.title.lowercase() in mine) continue
                closeness[related.id] = related to ((closeness[related.id]?.second ?: 0) + 1)
            }
        }
        val nearest = closeness.values.sortedWith { a, b -> if (a.second == b.second) a.first.title.compareTo(b.first.title) else b.second.compareTo(a.second) }
            .take(RELATED_ARTISTS)
        val related = nearest.map { (artist, count) ->
            async {
                val page = page(artist.id.removePrefix(YouTubeIDs.ARTIST), artist.title) ?: return@async null
                ArtistReleases(artist.title, count.toDouble(), page.releases)
            }
        }.awaitAll().filterNotNull().sortedWith { a, b -> if (a.weight == b.weight) a.artist.compareTo(b.artist) else b.weight.compareTo(a.weight) }
        own to related
    }

    /** The page of the artist named [name]: found through a search for their songs, which credits them with a link to it. */
    private suspend fun page(name: String): ArtistPage? {
        val key = name.lowercase()
        val known = lock.withLock { ids[key] }
        val id = known ?: run {
            val links = runCatching { YouTubeMusic.searchArtistLinks(name) }.getOrDefault(emptyList())
            val wanted = name.folded()
            val link = links.firstOrNull { it.name.folded() == wanted } ?: return null
            lock.withLock { ids[key] = link.browseID }
            link.browseID
        }
        return page(id, name)
    }

    private suspend fun page(id: String, artist: String): ArtistPage? {
        lock.withLock { pages[id] }?.let { if (System.currentTimeMillis() - it.second < 3_600_000) return it.first }
        val page = runCatching { YouTubeMusic.artistPage(id, artist) }.getOrNull() ?: return null
        lock.withLock { pages[id] = page to System.currentTimeMillis() }
        return page
    }
}

object HomePicks {
    /** A playlist Spotify made for this listener, rather than an editorial one or the listener's own. */
    fun isSpotifyMix(playlist: Music): Boolean {
        if (playlist.owner?.lowercase() != "spotify") return false
        val name = playlist.title.trim().lowercase()
        val personal = listOf("discover weekly", "release radar", "on repeat", "repeat rewind", "daylist", "your top songs", "time capsule")
        return name.contains("mix") || personal.any { name.startsWith(it) }
    }
}
