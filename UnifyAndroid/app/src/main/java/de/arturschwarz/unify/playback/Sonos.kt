package de.arturschwarz.unify.playback

import android.content.Context
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.PowerManager
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.documentfile.provider.DocumentFile
import de.arturschwarz.unify.core.AppFiles
import de.arturschwarz.unify.core.DEVICE_NAME
import de.arturschwarz.unify.core.HttpFailure
import de.arturschwarz.unify.core.JsonFormat
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.SoundCloudIDs
import de.arturschwarz.unify.core.Unify
import de.arturschwarz.unify.core.YouTubeIDs
import de.arturschwarz.unify.core.await
import de.arturschwarz.unify.library.LocalFiles
import de.arturschwarz.unify.youtube.MatchQuery
import de.arturschwarz.unify.youtube.TrackMatcher
import de.arturschwarz.unify.youtube.YouTubeFailure
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.asRequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlin.math.roundToInt

/** A Sonos room, or several that play as one. */
@Serializable
data class SonosRoom(
    val id: String,
    val name: String,
    /** The speakers in it: one's id stays the same as rooms are grouped and ungrouped. */
    val members: List<String> = emptyList(),
) {
    fun holds(speaker: String) = id == speaker || speaker in members
}

/** The rooms, and the version to ask for changes with. */
@Serializable
data class SonosRooms(val rooms: List<SonosRoom>, val version: String? = null)

/** What the Sonos server says of a room: its volume, and what Unify plays there. */
@Serializable
data class SonosState(
    val volume: Int = 0,
    val session: String? = null,
    val item: String? = null,
    /** loading, playing, paused, ended, failed, or released: something else plays there now. */
    val state: String? = null,
    val position: Double? = null,
    val duration: Double? = null,
)

/** A song as the server is told of it: [id] is this place in the queue, [audio] the file it plays. */
@Serializable
data class SonosItem(val id: String, val audio: String, val title: String, val artist: String, val album: String, val artwork: String, val duration: Double) {
    constructor(id: String, audio: String, music: Music) :
        this(id, audio, music.title, music.subtitle, music.album, music.imageURL ?: "", music.durationMs / 1000.0)
}

@Serializable
data class SonosCommand(val session: String? = null, val items: List<SonosItem>? = null, val position: Double? = null, val volume: Int? = null)

/** What plays in a room, as [SonosPlayback] uses it: the server, or a double in tests. */
interface SonosHost {
    suspend fun state(room: String): SonosState
    /** `play`, `upcoming`, `seek`, `pause`, `resume`, `stop` or `volume`. */
    suspend fun tell(command: String, room: String, body: SonosCommand): SonosState
}

/** The server at home that plays on the Sonos speakers (UnifySonos in this repository), over HTTP. */
class SonosServer private constructor(private val base: HttpUrl) : SonosHost {
    override fun equals(other: Any?) = other is SonosServer && other.base == base
    override fun hashCode() = base.hashCode()
    override fun toString() = base.toString()

    @Serializable
    private data class Refusal(val error: String)

    /** The rooms now; or, given the version last told, once they are others (or after a while the same). */
    suspend fun rooms(known: String?): SonosRooms =
        JsonFormat.decodeFromString(SonosRooms.serializer(), send("v1/rooms", client = waiting, known = known))

    override suspend fun state(room: String): SonosState = JsonFormat.decodeFromString(SonosState.serializer(), send("v1/rooms/$room"))

    override suspend fun tell(command: String, room: String, body: SonosCommand): SonosState {
        val text = JsonFormat.encodeToString(SonosCommand.serializer(), body)
        return JsonFormat.decodeFromString(SonosState.serializer(), send("v1/rooms/$room/$command", "POST", text.toRequestBody("application/json".toMediaType())))
    }

    suspend fun has(audio: String): Boolean = try {
        send("v1/audio/$audio", "HEAD")
        true
    } catch (failure: HttpFailure) {
        if (failure.status != 404) throw failure
        false
    }

    suspend fun upload(file: File, audio: String) {
        send("v1/audio/$audio", "PUT", file.asRequestBody("application/octet-stream".toMediaType()), uploads)
    }

    private suspend fun send(path: String, method: String = "GET", body: RequestBody? = null, client: OkHttpClient = commands, known: String? = null): String =
        withContext(Dispatchers.IO) {
            val request = Request.Builder().url(base.newBuilder().addPathSegments(path).apply { known?.let { addQueryParameter("known", it) } }.build()).method(method, body).build()
            try {
                client.newCall(request).await().use { response ->
                    val text = response.body?.string() ?: ""
                    if (!response.isSuccessful) {
                        val reason = runCatching { JsonFormat.decodeFromString(Refusal.serializer(), text).error }.getOrNull()
                        throw HttpFailure(reason ?: "The Sonos server answered with an error (${response.code}).", response.code)
                    }
                    text
                }
            } catch (error: IOException) {
                ensureActive()
                throw HttpFailure("The Sonos server does not answer.")
            }
        }

    companion object {
        const val DEFAULT_PORT = 8674

        /** Commands answer at once; a long song takes its time to arrive and be prepared. */
        private val commands = OkHttpClient.Builder().connectTimeout(5, TimeUnit.SECONDS).callTimeout(15, TimeUnit.SECONDS).followRedirects(false).build()
        private val uploads = commands.newBuilder().callTimeout(30, TimeUnit.MINUTES).readTimeout(10, TimeUnit.MINUTES).writeTimeout(1, TimeUnit.MINUTES).build()

        /** The server answers when the rooms change, or after 25 seconds. */
        private val waiting = commands.newBuilder().callTimeout(40, TimeUnit.SECONDS).readTimeout(35, TimeUnit.SECONDS).build()

        /** A server by what it says of itself on the network: only an address at home is believed. */
        fun announced(text: String): SonosServer? =
            if (Regex("(10\\.|192\\.168\\.|172\\.(1[6-9]|2\\d|3[01])\\.)[\\d.]+:\\d+").matches(text)) parse(text) else null

        /** A server by its address, with a port or `http://` or without. */
        fun parse(text: String): SonosServer? {
            val typed = text.trim()
            if (typed.isEmpty()) return null
            val url = (if ("://" in typed) typed else "http://$typed").toHttpUrlOrNull() ?: return null
            val port = if (!url.isHttps && !Regex("^(http://)?[^/]*:\\d+(/.*)?$").matches(typed)) DEFAULT_PORT else url.port
            return SonosServer(HttpUrl.Builder().scheme(url.scheme).host(url.host).port(port).build())
        }
    }
}

/**
 * A song's audio as a file for the server, under a name that stays the same for the same recording, so
 * that one handed over before (by any of the house's devices) is not sent again.
 */
object SonosAudio {
    const val TAG = "UnifySonos"

    /** Makes sure the server has the song, and gives the name it has it under. */
    suspend fun handOver(music: Music, server: SonosServer): String {
        val folder = File(AppFiles.cacheFolder("Sonos"), UUID.randomUUID().toString())
        try {
            if (music.isLocalFile) {
                val uri = LocalFiles.uri(music.id) ?: throw PlaybackSource.LocalFileFailure("The file of “${music.title}” is no longer on this $DEVICE_NAME.")
                val name = withContext(Dispatchers.IO) { nameOfFile(music.id, uri) }
                if (server.has(name)) return name
                val copy = withContext(Dispatchers.IO) {
                    folder.mkdirs()
                    File(folder, "song").also { file ->
                        val input = Unify.context.contentResolver.openInputStream(uri)
                            ?: throw PlaybackSource.LocalFileFailure("The file of “${music.title}” cannot be read.")
                        input.use { source -> file.outputStream().use { source.copyTo(it) } }
                    }
                }
                server.upload(copy, name)
                return name
            }
            val local = Downloads.local(music.id)
            val name = when {
                music.id.startsWith(SoundCloudIDs.TRACK) -> "sc-" + music.id.removePrefix(SoundCloudIDs.TRACK)
                local?.second != null -> "yt-" + local.second
                music.id.startsWith(YouTubeIDs.TRACK) -> "yt-" + music.id.removePrefix(YouTubeIDs.TRACK)
                music.id.startsWith("spotify:track:") -> "yt-" + (TrackMatcher.resolve(
                    MatchQuery(music.id, music.title, music.subtitle, music.durationMs, music.album)) ?: throw NoRecording(music.title))
                else -> throw YouTubeFailure("This item cannot be played.")
            }
            if (server.has(name)) return name
            val started = System.currentTimeMillis()
            val file = local?.first ?: run {
                folder.mkdirs()
                File(folder, TrackDownloader.download(music, folder, quickly = true) {}.file)
            }
            val fetched = System.currentTimeMillis()
            server.upload(file, name)
            Log.i(TAG, "$name: ${file.length()} bytes, fetched in ${fetched - started} ms, handed over in ${System.currentTimeMillis() - fetched} ms")
            return name
        } finally {
            folder.deleteRecursively()
        }
    }

    private fun nameOfFile(id: String, uri: Uri): String {
        val document = DocumentFile.fromSingleUri(Unify.context, uri)
        return name(id, document?.length() ?: 0, document?.lastModified() ?: 0)
    }

    /** A file's name on the server: another one once the file has changed. */
    fun name(id: String, bytes: Long, changed: Long): String =
        "file-" + MessageDigest.getInstance("SHA-256").digest("$id|$bytes|$changed".toByteArray()).take(16).joinToString("") { "%02x".format(it) }
}

/** The Sonos server on the home network, and the rooms it knows. */
object Sonos {
    var rooms: List<SonosRoom> by mutableStateOf(emptyList())
        private set
    /** The server that told the network of itself. */
    var server: SonosServer? = null
        internal set
    /** Whether it did not answer when last asked. */
    private var isLost = false
    /** What the server calls the rooms as last told. */
    private var version: String? = null
    private var browser: NsdManager.DiscoveryListener? = null
    private val network by lazy { Unify.context.getSystemService(NsdManager::class.java) }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var looking: Job? = null

    /** Follows the rooms while the app is open: the server tells of speakers being grouped and ungrouped as it happens. */
    fun look() {
        looking?.cancel()
        looking = scope.launch {
            while (isActive) {
                // Asked again while there is none, or the one found is gone: it may have a new address.
                if (server == null || isLost) browse()
                refresh()
                delay(if (server == null) 30_000 else if (isLost) 5_000 else if (version == null) 30_000 else 0)
            }
        }
    }

    fun rest() {
        looking?.cancel()
        stopBrowsing()
    }

    private fun stopBrowsing() {
        browser?.let { runCatching { network.stopServiceDiscovery(it) } }
        browser = null
    }

    private fun browse() {
        stopBrowsing()
        val listener = object : NsdManager.DiscoveryListener {
            override fun onServiceFound(service: NsdServiceInfo) = resolve(service)
            override fun onServiceLost(service: NsdServiceInfo) {}
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStopDiscoveryFailed(type: String, error: Int) {}
            override fun onStartDiscoveryFailed(type: String, error: Int) {
                Log.i(SonosAudio.TAG, "not looking for the server: $error")
            }
        }
        browser = listener
        runCatching { network.discoverServices("_unify-sonos._tcp", NsdManager.PROTOCOL_DNS_SD, listener) }
            .onFailure { Log.i(SonosAudio.TAG, "not looking for the server: ${it.message}") }
    }

    @Suppress("DEPRECATION")
    private fun resolve(service: NsdServiceInfo) {
        network.resolveService(service, object : NsdManager.ResolveListener {
            override fun onResolveFailed(service: NsdServiceInfo, error: Int) {
                Log.i(SonosAudio.TAG, "the server was not resolved: $error")
            }

            override fun onServiceResolved(service: NsdServiceInfo) {
                val announced = service.attributes["address"]?.toString(Charsets.UTF_8)?.let(SonosServer::announced) ?: return
                scope.launch {
                    if (server == announced) return@launch
                    server = announced
                    isLost = false
                    version = null
                    if (looking?.isActive == true) look()
                }
            }
        })
    }

    private suspend fun refresh() {
        val asking = server ?: return
        try {
            val found = asking.rooms(version)
            if (asking != server) return
            rooms = found.rooms
            version = found.version
            isLost = false
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            if (asking != server) return
            isLost = true
        }
    }
}

/**
 * Plays the queue in a Sonos room: hands the songs over and passes on what the room does. The queue
 * stays the player's. Requests go out one after another, so the last command stands. On the main thread.
 */
class SonosPlayback(
    val room: SonosRoom,
    private val server: SonosHost,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
    private val now: () -> Long = System::currentTimeMillis,
    private val handOver: suspend (Music) -> String,
) {
    /** A song handed over, and its place in the player's queue. */
    data class Entry(val id: String, val index: Int, val music: Music)

    /** Whether a song was put on in the room and is still Unify's there. */
    var loaded = false
        private set
    var session = ""
        private set
    var current: Entry? = null
        private set
    private var entries = emptyList<Entry>()
    private val handing = HashMap<String, Deferred<String>>()
    private var filling: Job? = null
    private var following: Job? = null
    private val line = Mutex()
    /** Counts the commands given, so an answer from before the latest one is not taken for what it did. */
    private var given = 0
    private var volumeWanted: Int? = null
    private var volumeSet = Long.MIN_VALUE / 2
    private var failures = 0

    /** What the room does, asked every second while a song is on; and its volume from 0 to 1, when it is not being set. */
    var onState: ((SonosState, Float?) -> Unit)? = null
    /** The server could not be reached for a while, or can be again (null). */
    var onTrouble: ((String?) -> Unit)? = null

    fun start() {
        following = scope.launch {
            while (isActive) {
                ask()
                delay(if (loaded) 1000 else 4000)
            }
        }
    }

    /** Puts [music] on, once it is handed over. Null when another song was asked for meanwhile. */
    suspend fun play(music: Music, index: Int, position: Double, isWanted: () -> Boolean): SonosState? {
        filling?.cancel()
        entries = emptyList()
        loaded = false
        val audio = hand(music)
        if (!isWanted()) return null
        val entry = Entry(UUID.randomUUID().toString(), index, music)
        val identity = UUID.randomUUID().toString()
        current = entry
        session = identity
        val state = send("play", SonosCommand(identity, listOf(SonosItem(entry.id, audio, music)), position)).first
        if (session != identity) return null
        loaded = true
        return state
    }

    /**
     * Hands over the songs that follow, in order, each lined up as soon as it is there. One that cannot be
     * had ends the line: the player deals with it when it gets there.
     */
    fun lineUp(songs: List<Pair<Int, Music>>) {
        filling?.cancel()
        val first = current
        if (!loaded || first == null) return
        entries = listOf(first)
        val identity = session
        filling = scope.launch {
            val items = ArrayList<SonosItem>()
            val lined = ArrayList<Entry>()
            for ((index, music) in songs.take(AHEAD)) {
                val audio = attempt { hand(music) } ?: break
                if (identity != session) return@launch
                val entry = Entry(UUID.randomUUID().toString(), index, music)
                items.add(SonosItem(entry.id, audio, music))
                lined.add(entry)
                entries = listOf(first) + lined
                attempt { send("upcoming", SonosCommand(identity, items.toList())) }
            }
            // The songs lined up before are not to follow any more, whatever comes now.
            if (items.isEmpty()) attempt { send("upcoming", SonosCommand(identity, emptyList())) }
        }
    }

    private suspend fun <T> attempt(work: suspend () -> T): T? = try {
        work()
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: Exception) {
        Log.i(SonosAudio.TAG, "not done: ${error.message}")
        null
    }

    /** The song the room went on to, when it is one of those lined up. */
    fun advance(id: String): Entry? {
        val place = entries.indexOfFirst { it.id == id }
        if (place < 0) return null
        entries = entries.drop(place)
        current = entries[0]
        return current
    }

    /** Quiet, before another song is put on. */
    fun hush() {
        filling?.cancel()
        if (!loaded) return
        loaded = false
        tell("pause")
    }

    fun pause() = tell("pause")
    fun resume() = tell("resume")
    fun seek(position: Double) = tell("seek", position)

    /** Lets go of the song. */
    fun stop() {
        filling?.cancel()
        if (!loaded) return
        loaded = false
        tell("stop")
    }

    /** The song there is no longer Unify's. */
    fun lost() {
        filling?.cancel()
        loaded = false
    }

    /** Ends following the room. */
    fun leave() {
        onState = null
        onTrouble = null
        following?.cancel()
        stop()
    }

    /** Sets the room's volume; while a slider is dragged, only as often as the speaker follows. */
    fun setVolume(volume: Float) {
        volumeSet = now()
        val waiting = volumeWanted != null
        volumeWanted = (volume * 100).roundToInt().coerceIn(0, 100)
        if (waiting) return
        scope.launch {
            while (true) {
                val wanted = volumeWanted ?: break
                attempt { server.tell("volume", room.id, SonosCommand(volume = wanted)) }
                if (volumeWanted == wanted) volumeWanted = null
            }
            volumeSet = now()
        }
    }

    private fun tell(command: String, position: Double? = null) {
        val body = SonosCommand(session, position = position)
        scope.launch {
            try {
                val (state, latest) = send(command, body)
                if (latest) report(state)
            } catch (failure: HttpFailure) {
                if (failure.status == 409) {
                    if (loaded) onState?.invoke(SonosState(session = session, state = "released"), null)
                } else onTrouble?.invoke(failure.message)
            }
        }
    }

    /** Sends one request after those before it; also tells whether no other was given meanwhile. */
    private suspend fun send(command: String, body: SonosCommand): Pair<SonosState, Boolean> {
        val number = ++given
        val state = line.withLock { server.tell(command, room.id, body) }
        return state to (number == given)
    }

    private suspend fun ask() {
        val number = given
        try {
            val state = line.withLock { server.state(room.id) }
            if (failures >= PATIENCE) onTrouble?.invoke(null)
            failures = 0
            if (number == given) report(state)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            if (++failures == PATIENCE) onTrouble?.invoke(error.message)
        }
    }

    private fun report(state: SonosState) {
        val settled = volumeWanted == null && now() - volumeSet > 2000
        onState?.invoke(state, if (settled) state.volume / 100f else null)
    }

    /** The song on the server, handed over once however often it is asked for. */
    private suspend fun hand(music: Music): String {
        val running = handing[music.id] ?: scope.async(start = CoroutineStart.LAZY) { handOver(music) }.also { task ->
            handing[music.id] = task
            task.invokeOnCompletion { scope.launch { if (handing[music.id] === task) handing.remove(music.id) } }
        }
        return running.await()
    }

    companion object {
        /** The songs after the current one that wait on the server. */
        const val AHEAD = 3
        /** Questions without an answer before it is said. */
        private const val PATIENCE = 4
    }
}

/** Keeps the phone awake enough to hand over the next songs while the music plays on Sonos and the screen is off. */
class SonosAwake {
    private val power by lazy {
        Unify.context.getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "unify:sonos").apply { setReferenceCounted(false) }
    }

    @Suppress("DEPRECATION")
    private val wifi by lazy {
        (Unify.context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
            .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "unify:sonos").apply { setReferenceCounted(false) }
    }
    private var on = false

    fun set(wanted: Boolean) {
        if (wanted == on) return
        on = wanted
        if (wanted) {
            power.acquire()
            wifi.acquire()
        } else {
            power.release()
            wifi.release()
        }
    }
}
