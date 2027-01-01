package de.arturschwarz.unify.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicSource
import kotlinx.coroutines.delay

/** Where a search looks: every source, or one of them. */
enum class SearchScope(val label: String, val sources: Set<MusicSource>) {
    all("All", setOf(MusicSource.file, MusicSource.spotify, MusicSource.youtubeMusic, MusicSource.soundCloud)),
    spotify("Spotify", setOf(MusicSource.spotify)),
    youtube("YouTube", setOf(MusicSource.youtubeMusic)),
    soundCloud("SoundCloud", setOf(MusicSource.soundCloud)),
    files("Files", setOf(MusicSource.file)),
}

/**
 * What a search found: the songs, the artists (those of Spotify's results, whose pages the app shows in
 * full), the public playlists of Spotify and YouTube Music, and what went wrong.
 */
data class SearchResults(
    val tracks: List<Music> = emptyList(),
    val artists: List<Music> = emptyList(),
    val playlists: List<Music> = emptyList(),
    val errors: List<String> = emptyList(),
) {
    val isEmpty: Boolean get() = tracks.isEmpty() && artists.isEmpty() && playlists.isEmpty()

    companion object {
        /** Files on this phone first; then the services' results alternate, so each one's best matches come first. */
        fun interleave(items: List<Music>): List<Music> {
            val groups = listOf(MusicSource.youtubeMusic, MusicSource.spotify, MusicSource.soundCloud).map { source -> items.filter { it.source == source } }
            val merged = items.filter { it.isLocalFile }.toMutableList()
            for (rank in 0 until groups.maxOf { it.size }) for (group in groups) group.getOrNull(rank)?.let(merged::add)
            return merged
        }
    }
}

/**
 * The search page's state. The model keeps it, so that coming back from a page opened from the results
 * shows them as they were, without asking the services again.
 */
class MusicSearch {
    /** Changing any part starts a new search and cancels the one under way. */
    data class Request(
        val text: String,
        val scope: SearchScope,
        /** Counts the times Search was pressed on the keyboard, each of which searches at once. */
        val submissions: Int,
        /** Whether Spotify is signed in, and so searched too. */
        val spotify: Boolean,
    )

    data class Outcome(val query: String, val results: SearchResults)

    var scope by mutableStateOf(SearchScope.all)
    /** What the last finished search found, and for which words. */
    var outcome: Outcome? by mutableStateOf(null)
        private set
    var searching by mutableStateOf(false)
        private set
    /** The request [outcome] answers. */
    private var answered: Request? = null
    /** The submissions and the scope last seen: a change in either searches at once. */
    private var seen = 0 to SearchScope.all

    /** Answers [request] with [find], unless the results shown are its answer already. */
    suspend fun run(request: Request, pause: Long = 400, find: suspend (String, Set<MusicSource>) -> SearchResults) {
        val now = request.submissions to request.scope
        val typed = now == seen
        seen = now
        if (request == answered) {
            searching = false
            return
        }
        if (request.text.isEmpty() || (request.scope == SearchScope.spotify && !request.spotify)) {
            outcome = null
            answered = null
            searching = false
            return
        }
        // Typing waits for a pause; Search on the keyboard or a new scope searches at once.
        if (typed) delay(pause)
        searching = true
        val found = find(request.text, request.scope.sources)
        outcome = Outcome(request.text, found)
        // One that failed is asked again when the page is next opened.
        answered = request.takeUnless { found.isEmpty && found.errors.isNotEmpty() }
        searching = false
    }
}
