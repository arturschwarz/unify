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
    private const val ACCEPTED = 0.6
    private const val CONFIDENT = 0.93
    private const val MIN_TITLE = 0.6
    /** Two recordings this close in length are taken for the same version. */
    private const val SAME_LENGTH_MS = 5000
    private const val SONG_BONUS = 0.05
    private const val ALBUM_BONUS = 0.05
    private const val VERSION_PENALTY = 0.25
    private val versionWords = listOf(
        "live", "remix", "acoustic", "instrumental", "karaoke", "cover", "sped", "slowed", "nightcore",
        "8d", "reverb", "demo", "lyrics", "reaction", "tutorial", "lesson", "edit", "extended",
    )
    /** The words that name another recording: a track that carries one is not matched by the original. */
    private val recordingWords = listOf(
        "live", "remix", "acoustic", "instrumental", "karaoke", "cover", "sped", "slowed", "nightcore", "8d", "demo", "extended",
    )
    /** What stands between artists, also as YouTube Music writes "and" in other languages. */
    private const val ARTIST_SEPARATORS = ",|&|;|/|\\s(?:feat\\.?|ft\\.?|featuring|with|x|vs\\.?|and|und|et|y|e|og|och|en)\\s"
    /** What divides an upload's title: "Artist - Title", "Artist | Title", "Title (feat. Artist)". */
    private const val TITLE_SEPARATORS = "[()\\[\\]|\"“”]|\\s[^\\p{L}\\p{N}\\s]+\\s"
    private const val PARENTHETICALS = "[(\\[][^)\\]]*[)\\]]"

    /** In unit tests there is no store: nothing is remembered. */
    var store: MutableMap<String, String>? = null

    /** Named anew when the matching changes, so that songs are looked up again: older matches could be another artist's song. */
    private val preferences by lazy { Unify.context.getSharedPreferences("youtube.matches.2", Context.MODE_PRIVATE) }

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
     * Searches the songs shelf for the title and all artists, then for the title and the first artist, then
     * the videos shelf, until a match is certain. Null when the searches worked and found nothing that
     * matches; a search that failed throws instead, since it says nothing about whether a recording exists
     * (the song is tried again rather than skipped).
     */
    suspend fun resolve(query: MatchQuery): String? {
        known(query.key)?.let { return it }
        val texts = searchTexts(query)
        val songs = mutableListOf<Music>()
        val videos = mutableListOf<Music>()
        var failure: Exception? = null
        var chosen: Pair<Music, Double>? = null
        suspend fun look(search: suspend () -> Unit) {
            try {
                search()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                failure = failure ?: error
            }
            chosen = bestMatch(query, songs, videos)
        }
        for (text in texts) {
            if (isCertain(query, chosen)) break
            look { songs += YouTubeMusic.searchSongs(text) }
            // YouTube Music that does not answer is not asked again and again.
            failure?.let { if (songs.isEmpty()) throw searchFailure(it) }
        }
        if (!isCertain(query, chosen)) look { videos += YouTubeMusic.searchVideos(texts[0]) }
        if (chosen == null && failure == null && texts.size > 1) look { videos += YouTubeMusic.searchVideos(texts[1]) }
        // A song found already will do; without one, nothing is known.
        failure?.let { if (chosen == null) throw searchFailure(it) }
        val music = chosen?.first?.takeIf { it.id.startsWith(YouTubeIDs.TRACK) } ?: return null
        val videoID = music.id.removePrefix(YouTubeIDs.TRACK)
        // Kept only when every search answered: the one that failed may have had the better recording.
        if (failure == null) remember(query.key, videoID)
        return videoID
    }

    /**
     * What to search for: the title with all artists, which finds songs whose first artist has a common
     * name, then with the first one alone. A remix or live recording is searched for as such.
     */
    fun searchTexts(query: MatchQuery): List<String> {
        val artists = query.artists.split(",").map { it.trim() }.filter { it.isNotEmpty() }
        val core = coreTitle(query.title)
        val normalized = normalize(query.title)
        val full = if (recordingWords.any { containsWord(normalized, it) }) query.title.replacing("[()\\[\\]]", " ") else core
        return listOf("$full ${artists.take(3).joinToString(" ")}".trim(), "$core ${artists.firstOrNull() ?: ""}".trim()).distinct()
    }

    /** Whether title, artists and length agree so well that no further search is needed. */
    fun isCertain(query: MatchQuery, match: Pair<Music, Double>?): Boolean {
        if (match == null || match.second < CONFIDENT) return false
        return query.durationMs <= 0 || abs(query.durationMs - match.first.durationMs) <= SAME_LENGTH_MS
    }

    /** Why no match could be looked for, keeping YouTube's status (a bot check pauses downloads). */
    private fun searchFailure(error: Exception): YouTubeFailure =
        YouTubeFailure("YouTube Music could not be searched for this song: ${error.message}", (error as? YouTubeFailure)?.status)

    /** The candidate with the highest score, if it reaches the accepted score. Songs get a small advantage. */
    fun bestMatch(query: MatchQuery, songs: List<Music>, videos: List<Music>): Pair<Music, Double>? =
        (songs.map { it to score(query, it) + SONG_BONUS } + videos.map { it to score(query, it) })
            .filter { it.second >= ACCEPTED }
            .maxByOrNull { it.second }

    /**
     * Title (45 %), artist (35 %) and duration (20 %), about 0…1, minus versions the original is not and
     * songs by someone else.
     */
    fun score(query: MatchQuery, candidate: Music): Double {
        val title = titleSimilarity(query.title, candidate.title)
        if (title < MIN_TITLE) return 0.0
        val artist = artistSimilarity(query.artists, candidate.subtitle, candidate.title, query.title)
        var total = 0.45 * title + 0.35 * artist + 0.20 * durationSimilarity(query.durationMs, candidate.durationMs)
        val timed = query.durationMs > 0 && candidate.durationMs > 0
        val apart = if (timed) abs(query.durationMs - candidate.durationMs) else 0
        val sameLength = timed && apart <= SAME_LENGTH_MS
        val wantedTitle = normalize(query.title)
        val wantedAlbum = normalize(query.album)
        val foundTitle = normalize(candidate.title)
        val foundAlbum = normalize(candidate.album)
        for (word in versionWords) {
            if (!containsWord(foundTitle, word) || containsWord("$wantedTitle $wantedAlbum", word)) continue
            // "Edit" and "Extended" speak of the length, which says it better.
            if (sameLength && (word == "edit" || word == "extended")) continue
            total -= VERSION_PENALTY
        }
        val versions = recordingWords.filter { containsWord(wantedTitle, it) }
        for (word in versions) {
            if (!containsWord("$foundTitle $foundAlbum", word) && !(sameLength && word == "extended")) total -= VERSION_PENALTY
        }
        // Which remix it is stands in the rest of the title: "Song - Someone Remix".
        if (versions.isNotEmpty()) {
            val words = wantedTitle.split(" ").toSet()
            val missing = words - "$foundTitle ${normalize(candidate.subtitle)}".split(" ").toSet()
            total -= 0.3 * missing.size / words.size
        }
        if (apart > 60_000) total -= 0.2
        if (title < 0.85 && apart > 10_000) total -= 0.2
        val sameAlbum = wantedAlbum.isNotEmpty() && wantedAlbum == foundAlbum
        if (sameAlbum) total += ALBUM_BONUS
        // The same title by someone else is another song. Only the album can vouch for a name written
        // differently, and not that of a single, which is called like the song.
        val vouched = sameAlbum && wantedAlbum != normalize(coreTitle(query.title)) && apart <= 3000
        if (artist < 0.7 && !vouched) total -= 0.3
        return max(total, 0.0)
    }

    fun titleSimilarity(wanted: String, found: String): Double {
        val a = normalize(coreTitle(wanted))
        if (a.isEmpty()) return 0.0
        // A video title often wraps the song title: "Artist - Title (Official Video)".
        val forms = (listOf(coreTitle(found), found.replacing(PARENTHETICALS, " ")) + parts(found, TITLE_SEPARATORS))
            .map(::normalize).filter { it.isNotEmpty() }
        var best = 0.0
        for (b in forms) {
            if (compact(a) == compact(b)) return 1.0
            val edit = 1 - levenshtein(a, b).toDouble() / max(a.length, b.length)
            best = maxOf(best, tokenSimilarity(a, b), edit, if (containsWord(b, a)) 0.7 else 0.0)
        }
        return best
    }

    /**
     * 1 when all artists are credited, a little less when only some are. A name that merely occurs in
     * another one ("Alexander" in "Alex Alexander") counts for little.
     */
    fun artistSimilarity(wanted: String, found: String, foundTitle: String, wantedTitle: String = ""): Double {
        val names = artistNames(wanted)
        val primary = names.firstOrNull() ?: return 0.5
        val channel = found.replacing("vevo|- topic|official", " ", setOf(RegexOption.IGNORE_CASE))
        // An upload names the artists in its title. The song's own title there is no artist.
        val title = compact(normalize(coreTitle(wantedTitle)))
        val credited = artistNames(channel) + parts(foundTitle, TITLE_SEPARATORS).flatMap {
            artistNames(it.replacing("\\b(feat|ft|by)\\b\\.?", ",", setOf(RegexOption.IGNORE_CASE)))
        }.filter { it != title }
        val words = parts(wanted, ARTIST_SEPARATORS).map(::normalize).filter { it.isNotEmpty() }
        val normalizedChannel = normalize(channel)
        if (credited.containsAll(names)) return 1.0
        if (words.size > 1 && words.all { containsWord(normalizedChannel, it) }) return 1.0
        if (primary in credited) return 0.9
        if (names.any { it in credited }) return 0.75
        val haystack = "$normalizedChannel ${normalize(foundTitle)}"
        if (words.any { containsWord(haystack, it) }) return 0.4
        return tokenSimilarity(normalize(wanted), normalizedChannel) * 0.4
    }

    /** The artists a line credits, each written so that spacing and a leading "The" do not count. */
    private fun artistNames(text: String): List<String> =
        parts(text, ARTIST_SEPARATORS).map { compact(normalize(it).removePrefix("the ")) }.filter { it.isNotEmpty() }

    private fun parts(text: String, separators: String): List<String> =
        text.replacing(separators, "\n", setOf(RegexOption.IGNORE_CASE)).split("\n")

    private fun compact(text: String): String = text.replace(" ", "")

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
