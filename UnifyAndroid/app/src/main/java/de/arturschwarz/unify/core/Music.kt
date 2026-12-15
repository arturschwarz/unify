package de.arturschwarz.unify.core

import kotlinx.serialization.Serializable
import java.text.Normalizer

@Serializable
enum class MusicKind { track, album, playlist, artist }

/** Where an item comes from. Spotify items are metadata only: their audio is the YouTube Music match. */
enum class MusicSource(val label: String) {
    spotify("Spotify"),
    youtubeMusic("YouTube Music"),
    soundCloud("SoundCloud"),
    /** A playlist kept on this phone (made here or imported); its tracks keep their own services. */
    local("Local Playlist"),
    /** An audio file on this phone, added to Local Audio Files. */
    file("Local File"),
}

/**
 * One track, playlist, album or artist, whatever its service. The id carries the service:
 * `spotify:track:…`, `ytm:track:…`, `ytm:playlist:…`, `sc:track:…`, `sc:playlist:…`, `local:playlist:…`,
 * `file:track:…` (an audio file on this phone).
 */
@Serializable
data class Music(
    val id: String,
    val title: String,
    val subtitle: String,
    val kind: MusicKind,
    val imageURL: String? = null,
    val durationMs: Int = 0,
    val album: String = "",
    val note: String = "",
    val owner: String? = null,
) {
    val source: MusicSource
        get() = when {
            id.startsWith(LocalFileIDs.PREFIX) -> MusicSource.file
            id.startsWith(LocalIDs.PREFIX) -> MusicSource.local
            id.startsWith(SoundCloudIDs.PREFIX) -> MusicSource.soundCloud
            id.startsWith(YouTubeIDs.PREFIX) -> MusicSource.youtubeMusic
            else -> MusicSource.spotify
        }

    val duration: String get() = formatDuration(durationMs)

    /** An audio file on this phone: it plays from there and always counts as downloaded. */
    val isLocalFile: Boolean get() = id.startsWith(LocalFileIDs.TRACK)

    /**
     * The artists a track credits, each with a page of their own. Spotify lists its credits joined by
     * commas; the other services and audio files give one credit, kept whole.
     */
    val artistNames: List<String>
        get() {
            if (kind != MusicKind.track || subtitle.isBlank()) return emptyList()
            if (source != MusicSource.spotify) return listOf(subtitle.trim())
            return subtitle.split(", ").map { it.trim() }.filter { it.isNotEmpty() }
        }
}

object YouTubeIDs {
    const val PREFIX = "ytm:"
    const val TRACK = "ytm:track:"
    const val PLAYLIST = "ytm:playlist:"
    const val ARTIST = "ytm:artist:"
}

object LocalFileIDs {
    const val PREFIX = "file:"
    const val TRACK = "file:track:"
    /** An added folder, as a list the library, the player and the history name. */
    const val FOLDER = "file:folder:"
    /** The files added on their own rather than with a folder. */
    const val ADDED_FILES = "file:folder:added"
}

object LocalIDs {
    const val PREFIX = "local:"
    const val PLAYLIST = "local:playlist:"
}

object SpotifyCollectionIDs {
    const val LIKED = "spotify:liked"
}

object SoundCloudIDs {
    const val PREFIX = "sc:"
    const val TRACK = "sc:track:"
    const val PLAYLIST = "sc:playlist:"
    const val LIKES = "sc:likes"
}

fun formatDuration(ms: Int): String {
    if (ms <= 0) return ""
    val seconds = ms / 1000
    if (seconds >= 3600) return "%d:%02d:%02d".format(seconds / 3600, seconds / 60 % 60, seconds % 60)
    return "%d:%02d".format(seconds / 60, seconds % 60)
}

/**
 * The cover of a playlist without a picture of its own, as Spotify draws it: the first four
 * different album covers of its tracks in a grid, or the first cover when there are fewer.
 */
fun playlistCover(tracks: List<Music>): List<String> {
    val covers = tracks.mapNotNull { it.imageURL }.distinct()
    return if (covers.size >= 4) covers.take(4) else covers.take(1)
}

fun formatSongCount(count: Int): String = if (count == 1) "1 song" else "$count songs"

/** The first match of [pattern] and its capture groups (index 0 is the whole match). */
fun String.firstMatch(pattern: String, options: Set<RegexOption> = emptySet()): List<String>? {
    val match = Regex(pattern, options).find(this) ?: return null
    return match.groupValues
}

fun String.replacing(pattern: String, with: String, options: Set<RegexOption> = emptySet()): String =
    Regex(pattern, options).replace(this, with)

/** Whether the whole string matches [pattern]. */
fun String.matchesPattern(pattern: String): Boolean = Regex("^(?:$pattern)$").containsMatchIn(this)

fun String.nilIfEmpty(): String? = ifEmpty { null }

/** Lowercased, without accents: how names and words compare when case and accents should not count. */
fun String.folded(): String =
    Normalizer.normalize(this, Normalizer.Form.NFD).replace(Regex("\\p{Mn}+"), "").lowercase()

/** Whether [text] holds [part], ignoring case and accents. */
fun String.containsFolded(part: String): Boolean = folded().contains(part.folded())
