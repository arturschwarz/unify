package de.arturschwarz.unify.youtube

import android.content.Context
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.Unify
import de.arturschwarz.unify.core.YouTubeIDs
import de.arturschwarz.unify.core.folded
import de.arturschwarz.unify.core.replacing
import kotlinx.coroutines.CancellationException
import kotlin.math.abs
import kotlin.math.max

/** What is known of a track that has to be found on YouTube Music. */
data class MatchQuery(val key: String, val title: String, val artists: String, val durationMs: Int, val album: String = "")

/**
 * Finds the YouTube Music recording of a track known by title, artists and duration: every Spotify
 * track plays through its match. Matches are kept on the phone, so a track is looked up once.
 */
object TrackMatcher {
    private const val ACCEPTED = 0.55
    private const val CONFIDENT = 0.8
    private const val MIN_TITLE = 0.45
    private const val SONG_BONUS = 0.05
    private const val ALBUM_BONUS = 0.05
    private const val VERSION_PENALTY = 0.25
    private val versionWords = listOf(
        "live", "remix", "acoustic", "instrumental", "karaoke", "cover", "sped", "slowed", "nightcore",
        "8d", "reverb", "demo", "lyrics", "reaction", "tutorial", "lesson", "edit", "extended",
    )
    private const val PARENTHETICALS = "[(\\[][^)\\]]*[)\\]]"

    /** In unit tests there is no store: nothing is remembered. */
    var store: MutableMap<String, String>? = null
    private val preferences by lazy { Unify.context.getSharedPreferences("youtube.matches", Context.MODE_PRIVATE) }

    fun known(key: String): String? = store?.get(key) ?: if (Unify.isStarted) preferences.getString(key, null) else null

    private fun remember(key: String, videoID: String) {
        store?.let { it[key] = videoID; return }
        if (Unify.isStarted) preferences.edit().putString(key, videoID).apply()
    }

    fun forget(key: String) {
        store?.remove(key)
        if (Unify.isStarted) preferences.edit().remove(key).apply()
    }

    /**
     * Searches the songs shelf, then the videos shelf when no song is a confident match. Null when the
     * searches worked and found nothing that matches; a search that failed throws instead, since it says
     * nothing about whether a recording exists (the song is tried again rather than skipped).
     */
    suspend fun resolve(query: MatchQuery): String? {
        known(query.key)?.let { return it }
        val primaryArtist = query.artists.split(",").firstOrNull()?.trim() ?: ""
        val text = "${coreTitle(query.title)} $primaryArtist".trim()
        val songs = try {
            YouTubeMusic.searchSongs(text)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            throw searchFailure(error)
        }
        var chosen = bestMatch(query, songs, emptyList())
        if (chosen == null || chosen.second < CONFIDENT) {
            try {
                chosen = bestMatch(query, songs, YouTubeMusic.searchVideos(text))
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                // A song found already will do; without one, nothing is known.
                if (chosen == null) throw searchFailure(error)
            }
        }
        val music = chosen?.first?.takeIf { it.id.startsWith(YouTubeIDs.TRACK) } ?: return null
        val videoID = music.id.removePrefix(YouTubeIDs.TRACK)
        remember(query.key, videoID)
        return videoID
    }

    /** Why no match could be looked for, keeping YouTube's status (a bot check pauses downloads). */
    private fun searchFailure(error: Exception): YouTubeFailure =
        YouTubeFailure("YouTube Music could not be searched for this song: ${error.message}", (error as? YouTubeFailure)?.status)

    /** The candidate with the highest score, if it reaches the accepted score. Songs get a small advantage. */
    fun bestMatch(query: MatchQuery, songs: List<Music>, videos: List<Music>): Pair<Music, Double>? =
        (songs.map { it to score(query, it) + SONG_BONUS } + videos.map { it to score(query, it) })
            .filter { it.second >= ACCEPTED }
            .maxByOrNull { it.second }

    /** 0…1: title (45 %), artist (35 %) and duration (20 %), minus versions the original is not. */
    fun score(query: MatchQuery, candidate: Music): Double {
        val title = titleSimilarity(query.title, candidate.title)
        if (title < MIN_TITLE) return 0.0
        val artist = artistSimilarity(query.artists, candidate.subtitle, candidate.title)
        val duration = durationSimilarity(query.durationMs, candidate.durationMs)
        var total = 0.45 * title + 0.35 * artist + 0.20 * duration
        val wanted = normalize(query.title + " " + query.album)
        val found = normalize(candidate.title)
        for (word in versionWords) if (containsWord(found, word) && !containsWord(wanted, word)) total -= VERSION_PENALTY
        if (query.durationMs > 0 && candidate.durationMs > 0 && abs(query.durationMs - candidate.durationMs) > 60_000) total -= 0.2
        if (query.album.isNotEmpty() && normalize(query.album) == normalize(candidate.album)) total += ALBUM_BONUS
        return total.coerceIn(0.0, 1.0)
    }

    fun titleSimilarity(wanted: String, found: String): Double {
        val a = normalize(coreTitle(wanted))
        if (a.isEmpty()) return 0.0
        // A video title often wraps the song title: "Artist - Title (Official Video)".
        val bare = found.replacing(PARENTHETICALS, " ")
        val afterDash = bare.indexOf(" - ").let { if (it >= 0) bare.substring(it + 3) else "" }
        val forms = listOf(coreTitle(found), bare, afterDash).map(::normalize).filter { it.isNotEmpty() }.distinct()
        var best = 0.0
        for (b in forms) {
            if (a == b) return 1.0
            val tokens = tokenSimilarity(a, b)
            val edit = 1 - levenshtein(a, b).toDouble() / max(a.length, b.length)
            val contained = if (containsWord(b, a)) 0.9 else 0.0
            best = maxOf(best, tokens, edit, contained)
        }
        return best
    }

    fun artistSimilarity(wanted: String, found: String, foundTitle: String): Double {
        var names = listOf(wanted)
        for (separator in listOf(",", "&", " feat.", " ft.", " x ")) names = names.flatMap { it.split(separator) }
        names = names.map(::normalize).filter { it.isNotEmpty() }
        val primary = names.firstOrNull() ?: return 0.5
        val channel = normalize(found.replacing("vevo|- topic|official", " ", setOf(RegexOption.IGNORE_CASE)))
        val haystack = "$channel ${normalize(foundTitle)}"
        if (channel.isNotEmpty() && (channel == primary || containsWord(haystack, primary) ||
                channel.replace(" ", "") == primary.replace(" ", ""))) return 1.0
        if (names.any { containsWord(haystack, it) }) return 0.8
        return tokenSimilarity(primary, channel) * 0.8
    }

    fun durationSimilarity(wanted: Int, found: Int): Double {
        if (wanted <= 0 || found <= 0) return 0.5
        val seconds = abs(wanted - found) / 1000.0
        if (seconds <= 2) return 1.0
        if (seconds >= 30) return 0.0
        return 1 - (seconds - 2) / 28
    }

    fun normalize(text: String): String =
        text.folded().replace("&", " and ").replacing("[^\\p{L}\\p{N}]+", " ").trim()

    /** "Song - Remastered 2011", "Song (feat. X)" and "Song [Live]" all compare as "Song". */
    fun coreTitle(text: String): String {
        val core = text.replacing(PARENTHETICALS, " ")
            .replacing("\\s+-\\s+.*$", " ")
            .replacing("\\s(feat|ft)\\.?\\s.*$", " ", setOf(RegexOption.IGNORE_CASE))
            .trim()
        return core.ifEmpty { text }
    }

    private fun containsWord(text: String, word: String): Boolean = word.isNotEmpty() && " $text ".contains(" $word ")

    private fun tokenSimilarity(a: String, b: String): Double {
        val first = a.split(" ").filter { it.isNotEmpty() }.toSet()
        val second = b.split(" ").filter { it.isNotEmpty() }.toSet()
        if (first.isEmpty() || second.isEmpty()) return 0.0
        return (first intersect second).size.toDouble() / (first union second).size
    }

    private fun levenshtein(a: String, b: String): Int {
        if (a.isEmpty()) return b.length
        var previous = IntArray(b.length + 1) { it }
        for (i in 1..a.length) {
            val current = IntArray(b.length + 1)
            current[0] = i
            for (j in 1..b.length) {
                current[j] = minOf(current[j - 1] + 1, previous[j] + 1, previous[j - 1] + if (a[i - 1] == b[j - 1]) 0 else 1)
            }
            previous = current
        }
        return previous[b.length]
    }
}
