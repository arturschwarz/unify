package de.arturschwarz.unify.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import java.io.File

/** One play: a track, when it was heard (epoch ms) and the playlist it was played from. */
@Serializable
data class Play(val track: Music, val playedAt: Long, val context: Music? = null)

/** An artist as the listening history counts them. */
data class ArtistTally(val name: String, val plays: Int, val imageURL: String?) {
    val id: String get() = name.lowercase()
}

/**
 * What was played in Unify on this phone, newest first. The Home page is ranked from it; it is not
 * sent anywhere.
 */
class ListeningHistory(private val file: File?) {
    var plays: List<Play> by mutableStateOf(file?.let { AppFiles.read(ListSerializer(Play.serializer()), it) } ?: emptyList())
        private set

    fun record(track: Music, context: Music?, date: Long = System.currentTimeMillis()) {
        // The same listening seen again (the song restarted before it could have ended) is not a new play.
        plays.firstOrNull()?.let { newest ->
            if (newest.track.id == track.id) {
                val length = if (newest.track.durationMs > 0) newest.track.durationMs / 1000.0 else 180.0
                val since = (date - newest.playedAt) / 1000.0
                if (since >= 0 && since < maxOf(length * 0.9, 30.0)) return
            }
        }
        plays = (listOf(Play(track, date, context)) + plays).take(LIMIT)
        file?.let { AppFiles.write(ListSerializer(Play.serializer()), plays, it) }
    }

    fun clear() {
        plays = emptyList()
        file?.delete()
    }

    /** The songs heard lately, each once, newest first. */
    fun recentTracks(limit: Int): List<Music> = firstOfEach(plays.map { it.track }, limit)

    /** The songs heard at least [atLeast] times since [since], most played first. */
    fun topTracks(limit: Int, since: Long = Long.MIN_VALUE, atLeast: Int = 1): List<Music> =
        ranked(plays.filter { it.playedAt >= since }) { it.track.id }.filter { it.first >= atLeast }.map { it.second.track }.take(limit)

    /** The artists heard most. A song counts for the first artist it credits. */
    fun topArtists(limit: Int): List<ArtistTally> {
        val artist = leadArtist()
        val covers = HashMap<String, String>()
        for (play in plays) {
            val url = play.track.imageURL ?: continue
            val key = artist(play)?.lowercase() ?: continue
            covers.putIfAbsent(key, url)
        }
        return ranked(plays) { artist(it)?.lowercase() }.mapNotNull { (count, latest) ->
            artist(latest)?.let { ArtistTally(it, count, covers[it.lowercase()]) }
        }.take(limit)
    }

    /** The songs heard by [name], most played first. */
    fun tracks(by: String): List<Music> {
        val artist = leadArtist()
        val key = by.lowercase()
        return ranked(plays.filter { artist(it)?.lowercase() == key }) { it.track.id }.map { it.second.track }
    }

    /** The playlists songs were most often played from. */
    fun topPlaylists(limit: Int): List<Music> = ranked(plays) { it.context?.id }.mapNotNull { it.second.context }.take(limit)

    /** The playlists played from lately, newest first. */
    fun recentPlaylists(limit: Int): List<Music> = firstOfEach(plays.mapNotNull { it.context }, limit)

    private fun firstOfEach(items: List<Music>, limit: Int): List<Music> = items.distinctBy { it.id }.take(limit)

    /**
     * Reads the first artist of a play's credit. "A & B" counts for A only when A is also credited
     * alone somewhere, so that a band with an "&" in its name stays whole.
     */
    private fun leadArtist(): (Play) -> String? {
        val alone = plays.mapNotNull { firstCredit(it.track.subtitle)?.lowercase() }.toSet()
        return { play ->
            firstCredit(play.track.subtitle)?.let { credit ->
                var lead = credit
                for (joint in listOf(" & ", " x ")) {
                    val index = credit.indexOf(joint)
                    if (index < 0) continue
                    val head = credit.substring(0, index)
                    if (alone.contains(head.lowercase())) {
                        lead = head
                        break
                    }
                }
                lead
            }
        }
    }

    /** Plays grouped by [key], the largest group first and, between equals, the one heard last. */
    private fun ranked(plays: List<Play>, key: (Play) -> String?): List<Pair<Int, Play>> {
        data class Group(var count: Int, val latest: Play, val position: Int)
        val groups = LinkedHashMap<String, Group>()
        plays.forEachIndexed { position, play ->
            val name = key(play) ?: return@forEachIndexed
            val group = groups[name]
            if (group != null) group.count++ else groups[name] = Group(1, play, position)
        }
        return groups.values.sortedWith { a, b -> if (a.count == b.count) a.position.compareTo(b.position) else b.count.compareTo(a.count) }
            .map { it.count to it.latest }
    }

    companion object {
        const val LIMIT = 2000

        /** The credit up to its first comma or featuring. */
        fun firstCredit(credit: String): String? {
            var first = credit.substringBefore(",")
            for (featuring in listOf(" feat. ", " ft. ")) {
                val index = first.indexOf(featuring, ignoreCase = true)
                if (index >= 0) first = first.substring(0, index)
            }
            return first.trim().ifEmpty { null }
        }
    }
}
