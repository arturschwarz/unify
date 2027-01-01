package de.arturschwarz.unify.playback

import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import de.arturschwarz.unify.core.AppFiles
import de.arturschwarz.unify.core.Http
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.SoundCloudIDs
import de.arturschwarz.unify.core.YouTubeIDs
import de.arturschwarz.unify.soundcloud.SoundCloud
import de.arturschwarz.unify.soundcloud.SoundCloudFailure
import de.arturschwarz.unify.youtube.MatchQuery
import de.arturschwarz.unify.youtube.TrackMatcher
import de.arturschwarz.unify.youtube.YouTubeFailure
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import java.io.File
import java.net.URI

/** A song kept on this phone: its file in the downloads folder, its size, and the YouTube video its audio came from. */
@Serializable
data class DownloadedTrack(val file: String, val bytes: Long, val videoID: String? = null)

/** A playlist or list of likes kept on this phone, with its songs as last seen. */
@Serializable
data class DownloadedCollection(val item: Music, val tracks: List<Music>) {
    val id: String get() = item.id
}

/** What is downloaded: songs by id, and the lists that asked for them, in the order they were added. */
@Serializable
data class DownloadManifest(
    val tracks: Map<String, DownloadedTrack> = emptyMap(),
    val collections: List<DownloadedCollection> = emptyList(),
    /** Songs with no recording to download, by id with why: skipped until tried again by hand. */
    val unavailable: Map<String, String> = emptyMap(),
    /** Lists paused by hand: their missing songs wait until they are resumed, also across launches. */
    val pausedLists: Set<String> = emptySet(),
) {
    /** Every song a kept list holds, each once, in list order. Audio files on this phone are there already. */
    val wanted: List<Music> get() = collections.flatMap { it.tracks }.filter { it.kind == MusicKind.track && !it.isLocalFile }.distinctBy { it.id }

    /** Songs the lists hold that are not on disk yet, but for those only paused lists hold. */
    val missing: List<Music> get() = collections.filter { it.id !in pausedLists }.flatMap { it.tracks }
        .filter { it.kind == MusicKind.track && !it.isLocalFile && it.id !in tracks && it.id !in unavailable }.distinctBy { it.id }

    /** Songs on disk that no kept list holds any more. */
    val unreferenced: List<String> get() = (tracks.keys - wanted.map { it.id }.toSet()).sorted()

    fun collection(id: String): DownloadedCollection? = collections.firstOrNull { it.id == id }

    /** How many of a list's songs are on disk, of how many it has. Audio files on this phone count as done. */
    fun progress(id: String): Pair<Int, Int>? {
        val collection = collection(id) ?: return null
        val available = collection.tracks.filter { it.kind == MusicKind.track && it.id !in unavailable }
        return available.count { it.isLocalFile || it.id in tracks } to available.size
    }

    val bytes: Long get() = tracks.values.sumOf { it.bytes }
}

/** The parts of an HLS media playlist needed to put its audio in one file. */
data class HlsMediaPlaylist(val initialization: Part? = null, val segments: List<Part> = emptyList()) {
    data class Part(val url: String, val range: LongRange?)

    companion object {
        fun parse(text: String, base: String): HlsMediaPlaylist {
            var initialization: Part? = null
            val segments = mutableListOf<Part>()
            var range: LongRange? = null
            var nextOffset = 0L
            fun byteRange(value: String): LongRange? {
                val parts = value.split("@")
                val length = parts.firstOrNull()?.toLongOrNull()?.takeIf { it > 0 } ?: return null
                val start = if (parts.size > 1) parts[1].toLongOrNull() ?: nextOffset else nextOffset
                nextOffset = start + length
                return start until start + length
            }
            for (raw in text.lines()) {
                val line = raw.trim()
                when {
                    line.startsWith("#EXT-X-MAP:") -> {
                        val uri = Regex("URI=\"([^\"]+)\"").find(line)?.groupValues?.get(1) ?: continue
                        val mapRange = Regex("BYTERANGE=\"([^\"]+)\"").find(line)?.groupValues?.get(1)?.let(::byteRange)
                        initialization = Part(URI(base).resolve(uri).toString(), mapRange)
                    }
                    line.startsWith("#EXT-X-BYTERANGE:") -> range = byteRange(line.removePrefix("#EXT-X-BYTERANGE:"))
                    line.isNotEmpty() && !line.startsWith("#") -> {
                        segments.add(Part(URI(base).resolve(line).toString(), range))
                        range = null
                    }
                }
            }
            return HlsMediaPlaylist(initialization, segments)
        }
    }
}

/** A song with nothing to download: YouTube Music has no recording that matches it. */
class NoRecording(title: String) : Exception("No YouTube Music recording matches “$title”.")

/** Puts one song's audio in a file: YouTube Music tracks are read like playback reads them; SoundCloud files are copied or joined. */
object TrackDownloader {
    suspend fun download(music: Music, folder: File, progress: (Double) -> Unit): DownloadedTrack = download(music, folder, false, progress)

    /** [quickly] reads YouTube's audio over several connections, for a song that is waited for. */
    suspend fun download(music: Music, folder: File, quickly: Boolean, progress: (Double) -> Unit): DownloadedTrack {
        val name = fileName(music.id)
        if (music.id.startsWith(SoundCloudIDs.TRACK)) {
            val id = music.id.removePrefix(SoundCloudIDs.TRACK).toLongOrNull() ?: throw SoundCloudFailure("This item cannot be downloaded.")
            val stream = SoundCloud.stream(id)
            val file = File(folder, name + if (stream.mimeType.contains("mp4")) ".m4a" else ".mp3")
            if (stream.hls) joinHls(stream.url, file, progress) else {
                val data = Http.data(Http.request(stream.url), "SoundCloud audio").first
                withContext(Dispatchers.IO) { file.writeBytes(data) }
            }
            return DownloadedTrack(file.name, file.length(), null)
        }
        val videoID = when {
            music.id.startsWith(YouTubeIDs.TRACK) -> music.id.removePrefix(YouTubeIDs.TRACK)
            music.id.startsWith("spotify:track:") ->
                TrackMatcher.resolve(MatchQuery(music.id, music.title, music.subtitle, music.durationMs, music.album)) ?: throw NoRecording(music.title)
            else -> throw YouTubeFailure("This item cannot be downloaded.")
        }
        val file = File(folder, "$name.m4a")
        val partial = File(folder, "$name.m4a.part")
        try {
            val reader = YouTubeMediaReader(videoID)
            if (quickly) reader.downloadQuickly(partial) else runInterruptible(Dispatchers.IO) { reader.download(partial, progress) }
            file.delete()
            partial.renameTo(file)
        } finally {
            partial.delete()
        }
        return DownloadedTrack(file.name, file.length(), videoID)
    }

    /** The id as a file name: letters, digits, dots and dashes only. */
    fun fileName(id: String): String = id.map { if (it.isLetterOrDigit() || it == '-' || it == '.') it else '_' }.joinToString("")

    private suspend fun joinHls(address: String, file: File, progress: (Double) -> Unit) {
        val text = Http.data(Http.request(address), "SoundCloud playlist").first.toString(Charsets.UTF_8)
        val playlist = HlsMediaPlaylist.parse(text, address)
        if (playlist.segments.isEmpty()) throw SoundCloudFailure("The SoundCloud stream has no segments.")
        val parts = listOfNotNull(playlist.initialization) + playlist.segments
        val partial = File(file.path + ".part")
        try {
            partial.outputStream().use { output ->
                parts.forEachIndexed { index, part ->
                    val headers = part.range?.let { mapOf("Range" to "bytes=${it.first}-${it.last}") } ?: emptyMap()
                    val data = Http.data(Http.request(part.url, headers = headers), "SoundCloud audio").first
                    withContext(Dispatchers.IO) { output.write(data) }
                    progress((index + 1).toDouble() / parts.size)
                }
            }
            file.delete()
            partial.renameTo(file)
        } finally {
            partial.delete()
        }
    }
}

/**
 * The playlists kept on this phone and their songs' files. A kept list follows its playlist: a newer
 * copy seen online adds its new songs and lets go of those taken out, and a song no kept list holds
 * any more is deleted. Songs download two at a time, in list order; one that fails is tried again the
 * next time downloads start. YouTube's bot check pauses them all, since every song after would be
 * refused too.
 */
object Downloads {
    private const val TAG = "UnifyDownloads"
    private const val CONCURRENT = 2

    var manifest: DownloadManifest by mutableStateOf(DownloadManifest())
        private set
    /** The songs being read now, with how far each has got. */
    val active = mutableStateMapOf<String, Double>()
    /** Songs that failed since downloads last started, with why. */
    val failures = mutableStateMapOf<String, String>()
    /** Why downloads stopped by themselves, when they did. */
    var paused: String? by mutableStateOf(null)
        private set

    val folder: File by lazy { AppFiles.folder("Downloads") }
    private val file: File get() = File(folder, "downloads.json")
    private val workers = HashMap<String, Job>()
    private var unsaved = 0
    private var loaded = false
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    /** Under tests: nothing is fetched from the network. */
    var fetch: suspend (Music, File, (Double) -> Unit) -> DownloadedTrack = TrackDownloader::download

    fun load() {
        if (loaded) return
        loaded = true
        manifest = AppFiles.read(DownloadManifest.serializer(), file) ?: DownloadManifest()
        // A list kept while the app was closed picks up where it stopped.
        schedule()
    }

    fun isKept(id: String): Boolean = manifest.collection(id) != null

    fun isComplete(id: String): Boolean = manifest.progress(id)?.let { it.first == it.second } ?: false

    fun progress(id: String): Pair<Int, Int>? = manifest.progress(id)

    /** How much of the list is on disk, counting songs partly read. */
    fun fraction(id: String): Double {
        val collection = manifest.collection(id) ?: return 0.0
        val progress = manifest.progress(id) ?: return 0.0
        if (progress.second <= 0) return 0.0
        val partial = collection.tracks.map { it.id }.toSet().sumOf { active[it] ?: 0.0 }
        return ((progress.first + partial) / progress.second).coerceAtMost(1.0)
    }

    fun failed(id: String): Int = manifest.collection(id)?.tracks?.count { it.id in failures } ?: 0

    fun skipped(id: String): Int = manifest.collection(id)?.tracks?.count { it.id in manifest.unavailable } ?: 0

    fun isDownloading(id: String): Boolean = manifest.collection(id)?.tracks?.any { it.id in active } ?: false

    /** Whether the list was paused by hand. */
    fun isPaused(id: String): Boolean = id in manifest.pausedLists

    /**
     * Whether nothing is left to do for the list until asked again: every song is on disk, skipped (no
     * recording to download) or failed. A paused list, or one stopped by YouTube's bot check before all
     * its songs were tried, is not finished.
     */
    fun isFinished(id: String): Boolean {
        val collection = manifest.collection(id) ?: return false
        if (id in manifest.pausedLists) return false
        return collection.tracks.all {
            it.kind != MusicKind.track || it.isLocalFile || it.id in manifest.tracks || it.id in manifest.unavailable || it.id in failures
        }
    }

    /** A song of a list that is not downloaded, and why; [skipped] when it has no recording to download, rather than having failed. */
    data class Problem(val music: Music, val skipped: Boolean, val reason: String)

    /** The list's songs that were skipped or failed, in list order, each with why. */
    fun problems(id: String): List<Problem> = manifest.collection(id)?.tracks.orEmpty().distinctBy { it.id }.mapNotNull { music ->
        when {
            music.id in manifest.unavailable -> Problem(music, true, "YouTube Music has no recording of this song.")
            music.id in failures -> Problem(music, false, failures.getValue(music.id))
            else -> null
        }
    }

    /** The list's songs being read now, in list order, with how far each has got. */
    fun reading(id: String): List<Pair<Music, Double>> =
        manifest.collection(id)?.tracks.orEmpty().distinctBy { it.id }.mapNotNull { music -> active[music.id]?.let { music to it } }

    /** The file a song plays from without the network, and the video its audio came from. */
    fun local(trackID: String): Pair<File, String?>? {
        load()
        val track = manifest.tracks[trackID] ?: return null
        val file = File(folder, track.file)
        return if (file.exists()) file to track.videoID else null
    }

    val collections: List<DownloadedCollection> get() = manifest.collections

    fun isDownloaded(trackID: String): Boolean = trackID.startsWith("file:track:") || trackID in manifest.tracks

    // Changes

    /** Keeps [item]'s songs on this phone from now on. */
    fun keep(item: Music, tracks: List<Music>) {
        val index = manifest.collections.indexOfFirst { it.id == item.id }
        val updated = DownloadedCollection(item, tracks)
        manifest = manifest.copy(
            collections = if (index >= 0) manifest.collections.toMutableList().also { it[index] = updated } else manifest.collections + updated,
            pausedLists = manifest.pausedLists - item.id,
        )
        failures.clear()
        paused = null
        changed()
    }

    /** A newer copy of a kept list: its new songs are fetched, songs taken out are let go. Lists not kept are left alone. */
    fun update(item: Music, tracks: List<Music>) {
        val index = manifest.collections.indexOfFirst { it.id == item.id }
        if (index < 0) return
        val updated = DownloadedCollection(item, tracks)
        if (manifest.collections[index] == updated) return
        manifest = manifest.copy(collections = manifest.collections.toMutableList().also { it[index] = updated })
        changed()
    }

    /** Stops keeping a list; songs no other kept list holds are deleted. */
    fun remove(id: String) {
        manifest = manifest.copy(collections = manifest.collections.filter { it.id != id }, pausedLists = manifest.pausedLists - id)
        changed()
    }

    /** Stops reading the list's songs: those on disk stay, the rest wait until it is resumed. Songs another list still downloads go on. */
    fun pause(id: String) {
        if (!isKept(id) || isPaused(id)) return
        manifest = manifest.copy(pausedLists = manifest.pausedLists + id)
        changed()
    }

    /** Goes on with a list paused by hand, or after YouTube's bot check stopped every download. */
    fun resume(id: String) {
        manifest = manifest.copy(pausedLists = manifest.pausedLists - id)
        paused = null
        changed()
    }

    /** Tries the list's skipped and failed songs again, and goes on with it if it was paused. */
    fun retry(id: String) {
        val collection = manifest.collection(id) ?: return
        val ids = collection.tracks.map { it.id }.toSet()
        ids.forEach { failures.remove(it) }
        manifest = manifest.copy(unavailable = manifest.unavailable - ids, pausedLists = manifest.pausedLists - id)
        paused = null
        save()
        schedule()
    }

    /** Tries the songs that failed again, and goes on after a pause. */
    fun retry() {
        failures.clear()
        manifest = manifest.copy(unavailable = emptyMap())
        paused = null
        schedule()
    }

    fun removeAll() {
        manifest = manifest.copy(collections = emptyList(), pausedLists = emptySet())
        changed()
    }

    private fun changed() {
        stopUnwanted()
        prune()
        save()
        schedule()
    }

    /** Deletes the files of songs no kept list holds. */
    private fun prune() {
        val tracks = manifest.tracks.toMutableMap()
        for (id in manifest.unreferenced) {
            if (id in workers) continue
            tracks.remove(id)?.let { File(folder, it.file).delete() }
        }
        manifest = manifest.copy(tracks = tracks)
    }

    private fun save() {
        unsaved = 0
        AppFiles.write(DownloadManifest.serializer(), manifest, file)
    }

    /** Stops reading songs no longer asked for, from a list paused or no longer kept. Their partial files are deleted on the way out. */
    private fun stopUnwanted() {
        val missing = manifest.missing.map { it.id }.toSet()
        for (id in workers.keys.filter { it !in missing }) {
            workers.remove(id)?.cancel()
            active.remove(id)
        }
    }

    /** Starts reading missing songs, as many at a time as allowed. */
    private fun schedule() {
        if (paused != null) return
        val waiting = manifest.missing.filter { it.id !in workers && it.id !in failures }
        for (music in waiting.take(maxOf(0, CONCURRENT - workers.size))) {
            // Noted before it starts, so a song read at once still finds itself among the workers.
            val worker = scope.launch(start = CoroutineStart.LAZY) { run(music) }
            workers[music.id] = worker
            worker.start()
        }
    }

    private suspend fun run(music: Music) {
        val id = music.id
        val worker = currentCoroutineContext()[Job]
        active[id] = 0.0
        try {
            val track = fetch(music, folder) { share -> scope.launch { if (id in active) active[id] = share } }
            if (id in manifest.wanted.map { it.id }) {
                manifest = manifest.copy(tracks = manifest.tracks + (id to track))
                unsaved++
                if (unsaved >= 5 || manifest.missing.isEmpty()) save()
            } else {
                // The list let go of it while it was on its way.
                File(folder, track.file).delete()
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            // Stopped on purpose (`stopUnwanted`), the read interrupted: not a failure.
            if (worker?.isActive == false) throw CancellationException("Stopped")
            Log.i(TAG, "download failed: ${error.message}")
            if (error is NoRecording) {
                manifest = manifest.copy(unavailable = manifest.unavailable + (id to (error.message ?: "")))
                save()
            } else {
                failures[id] = error.message ?: "Download failed."
            }
            if ((error as? YouTubeFailure)?.status == YouTubeFailure.BOT_CHECK) {
                paused = "YouTube asked to confirm this connection is not a bot, so downloads are paused. They go on the next time you start one."
            }
        } finally {
            // A worker stopped on purpose was let go of already; a new one may hold its place.
            if (workers[id] === worker) {
                active.remove(id)
                workers.remove(id)
            }
        }
        if (manifest.missing.isEmpty() || workers.isEmpty()) save()
        schedule()
    }
}
