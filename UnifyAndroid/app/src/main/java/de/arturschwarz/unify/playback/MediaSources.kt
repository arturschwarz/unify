package de.arturschwarz.unify.playback

import android.net.Uri
import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import de.arturschwarz.unify.core.Http
import de.arturschwarz.unify.core.HttpFailure
import de.arturschwarz.unify.core.Unify
import de.arturschwarz.unify.youtube.YouTubeFailure
import de.arturschwarz.unify.youtube.YouTubeMedia
import de.arturschwarz.unify.youtube.YouTubeMusic
import de.arturschwarz.unify.youtube.YouTubeStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.io.RandomAccessFile
import java.util.concurrent.ExecutionException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.future.asCompletableFuture
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import okhttp3.Call
import okhttp3.Request
import okhttp3.Response

/**
 * Reads a YouTube video's audio or picture. The address is resolved through the player endpoint, then
 * read in bounded ranges with the user agent of the client that resolved it, since the CDN throttles
 * or refuses open-ended requests. A refused address is resolved again through another client.
 * Playback and downloads read through it alike.
 */
class YouTubeMediaReader(val videoID: String, val media: YouTubeMedia = YouTubeMedia.Audio) {
    private val lock = Any()
    @Volatile var stream: YouTubeStream? = null
        private set
    @Volatile var total: Long = C.LENGTH_UNSET.toLong()
        private set
    private val excluded = HashSet<String>()

    /** The stream and the file's length, resolved once. */
    fun resolved(): Pair<YouTubeStream, Long> {
        synchronized(lock) { stream?.let { if (total > 0 && it.expiresAt > System.currentTimeMillis() + 60_000) return it to total } }
        val found = blocking { YouTubeMusic.stream(videoID, media) }
        val length = if (found.contentLength > 0) found.contentLength else headLength(found)
        synchronized(lock) {
            stream = found
            total = length
        }
        return found to length
    }

    /** The answer to a range request from [start] through [last], with a usable status. */
    fun open(start: Long, last: Long, current: YouTubeStream): Response {
        val response = Http.media.newCall(request(current, start, last)).execute()
        // A whole file where a range was asked for is not what this part of the file holds.
        if (response.code !in 200..299 || (response.code != 206 && start != 0L)) {
            val status = response.code
            response.close()
            throw HttpFailure("YouTube audio: HTTP response $status.", status)
        }
        return response
    }

    /** Another client's address for the same file, after [refused] was refused by the CDN. */
    fun replace(refused: YouTubeStream): YouTubeStream {
        val skip = synchronized(lock) {
            excluded.add(refused.client)
            excluded.toSet()
        }
        Log.i(TAG, "audio server refused ${refused.client} for $videoID")
        val next = blocking {
            YouTubeMusic.forgetStream(videoID, media)
            // An anonymous address refused while signed in: ask again with the account.
            if (refused.headers["Cookie"] == null) YouTubeMusic.askWithAccount(videoID)
            YouTubeMusic.renewIdentity()
            YouTubeMusic.stream(videoID, media, skip)
        }
        val length = if (next.contentLength > 0) next.contentLength else headLength(next)
        if (total > 0 && length != total) throw YouTubeFailure("The replacement stream is a different file.")
        synchronized(lock) { stream = next }
        return next
    }

    private fun request(stream: YouTubeStream, start: Long, last: Long): Request {
        val builder = Request.Builder().url(stream.url).header("User-Agent", stream.userAgent).header("Range", "bytes=$start-$last")
        for ((name, value) in stream.headers) builder.header(name, value)
        return builder.build()
    }

    private fun headLength(stream: YouTubeStream): Long {
        Http.media.newCall(request(stream, 0, 0)).execute().use { response ->
            if (response.code !in 200..299) throw HttpFailure("YouTube audio: HTTP response ${response.code}.", response.code)
            return response.header("Content-Range")?.substringAfterLast("/")?.toLongOrNull()?.takeIf { it > 0 }
                ?: throw YouTubeFailure("The audio's length is unknown.")
        }
    }

    /** Reads the whole file into [file], in the same bounded ranges and with the same fallback as playback. */
    fun download(file: File, progress: (Double) -> Unit) {
        val (first, length) = resolved()
        var current = first
        var offset = 0L
        var attempts = 0
        file.outputStream().use { output ->
            while (offset < length) {
                if (Thread.currentThread().isInterrupted) throw InterruptedIOException()
                val last = minOf(offset + RANGE_BYTES, length) - 1
                try {
                    open(offset, last, current).use { response ->
                        val body = response.body ?: throw YouTubeFailure("The audio ended early.")
                        val read = body.byteStream().copyTo(output)
                        if (read == 0L) throw YouTubeFailure("The audio ended early.")
                        offset += read
                    }
                    progress(offset.toDouble() / length)
                } catch (failure: HttpFailure) {
                    if (failure.status !in REFUSED) throw failure
                    attempts++
                    if (attempts >= 3) throw failure
                    current = replace(current)
                }
            }
        }
    }

    /**
     * The same file sooner, for when nothing plays before all of it is here: some of YouTube's servers send
     * each connection little more than a song needs to play. When the first piece takes longer than [patience]
     * milliseconds, several read side by side; otherwise one does, which is as fast and asks YouTube for less.
     * What they are refused is left to [download].
     */
    suspend fun downloadQuickly(file: File, patience: Long = 1500) {
        val (current, length) = runInterruptible(Dispatchers.IO) { resolved() }
        try {
            RandomAccessFile(file, "rw").use { output ->
                output.setLength(0)
                suspend fun read(start: Long) = runInterruptible(Dispatchers.IO) {
                    var offset = start
                    val end = minOf(start + QUICK_RANGE_BYTES, length)
                    while (offset < end) {
                        val data = open(offset, end - 1, current).use { it.body?.bytes() } ?: ByteArray(0)
                        if (data.isEmpty() || data.size > end - offset) throw YouTubeFailure("The audio ended early.")
                        synchronized(output) {
                            output.seek(offset)
                            output.write(data)
                        }
                        offset += data.size
                    }
                }
                val began = System.currentTimeMillis()
                read(0)
                val connections = Semaphore(if (System.currentTimeMillis() - began > patience) QUICK_CONNECTIONS else 1)
                coroutineScope {
                    for (start in QUICK_RANGE_BYTES until length step QUICK_RANGE_BYTES) launch { connections.withPermit { read(start) } }
                }
            }
            return
        } catch (failure: HttpFailure) {
            if (failure.status !in REFUSED) throw failure
            Log.i(TAG, "audio server answered ${failure.status} to ranges side by side")
        }
        runInterruptible(Dispatchers.IO) { download(file) {} }
    }

    companion object {
        private const val QUICK_RANGE_BYTES = 300_000L
        private const val QUICK_CONNECTIONS = 6
        const val TAG = "UnifyPlayback"
        /** The CDN serves ranges of about a megabyte at full speed and slows down larger ones. */
        const val RANGE_BYTES = 900_000L
        val REFUSED = setOf(401, 403, 404, 410)

        private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

        /** Runs [body] on the coroutine side, waiting in a way the player's loader can interrupt. */
        fun <T> blocking(body: suspend () -> T): T {
            val future = scope.async { body() }.asCompletableFuture()
            try {
                return future.get()
            } catch (interrupted: InterruptedException) {
                future.cancel(true)
                throw InterruptedIOException("Cancelled")
            } catch (failure: ExecutionException) {
                throw failure.cause ?: failure
            }
        }
    }
}

/** The player's reader of `unify-ytm://{videoID}/audio` and `…/video`: one range at a time, handed on as it arrives. */
@OptIn(UnstableApi::class)
class YouTubeDataSource : BaseDataSource(true) {
    private var reader: YouTubeMediaReader? = null
    private var uri: Uri? = null
    private var position = 0L
    private var end = 0L
    private var response: Response? = null
    private var input: InputStream? = null
    private var rangeEnd = 0L
    private var attempts = 0
    private var opened = false

    override fun open(dataSpec: DataSpec): Long {
        transferInitializing(dataSpec)
        uri = dataSpec.uri
        val videoID = dataSpec.uri.host ?: throw IOException("No video.")
        val media = if (dataSpec.uri.path == "/video") YouTubeMedia.Video(MusicVideo.MAX_HEIGHT) else YouTubeMedia.Audio
        val reader = synchronized(readers) { readers.getOrPut(videoID + media.suffix) { YouTubeMediaReader(videoID, media) } }
        this.reader = reader
        val total = try {
            reader.resolved().second
        } catch (error: IOException) {
            throw error
        } catch (error: Exception) {
            throw ResolutionException(error)
        }
        position = dataSpec.position
        end = if (dataSpec.length != C.LENGTH_UNSET.toLong()) minOf(total, position + dataSpec.length) else total
        if (position > total) throw IOException("Read past the end of the audio.")
        attempts = 0
        opened = true
        transferStarted(dataSpec)
        return end - position
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (position >= end) return C.RESULT_END_OF_INPUT
        val reader = reader ?: throw IOException("Not open.")
        while (true) {
            val stream = input ?: run {
                val last = minOf(position + YouTubeMediaReader.RANGE_BYTES, end) - 1
                val current = reader.stream ?: reader.resolved().first
                val answer = try {
                    reader.open(position, last, current)
                } catch (failure: HttpFailure) {
                    if (failure.status !in YouTubeMediaReader.REFUSED) throw IOException(failure.message, failure)
                    attempts++
                    if (attempts >= 3) throw HttpDataSource.InvalidResponseCodeException(failure.status ?: 403, failure.message, null,
                        emptyMap(), DataSpec(uri ?: Uri.EMPTY), ByteArray(0))
                    try {
                        reader.replace(current)
                    } catch (error: IOException) {
                        throw error
                    } catch (error: Exception) {
                        throw ResolutionException(error)
                    }
                    continue
                }
                response = answer
                rangeEnd = last + 1
                (answer.body?.byteStream() ?: throw IOException("No audio.")).also { input = it }
            }
            val wanted = minOf(length.toLong(), rangeEnd - position).toInt()
            val read = stream.read(buffer, offset, wanted)
            if (read <= 0) {
                closeRange()
                if (position >= end) return C.RESULT_END_OF_INPUT
                if (read < 0 && position < rangeEnd) throw IOException("The audio server closed the connection early.")
                continue
            }
            position += read
            bytesTransferred(read)
            if (position >= rangeEnd) closeRange()
            return read
        }
    }

    private fun closeRange() {
        runCatching { input?.close() }
        runCatching { response?.close() }
        input = null
        response = null
    }

    override fun getUri(): Uri? = uri

    override fun close() {
        closeRange()
        if (opened) {
            opened = false
            transferEnded()
        }
    }

    /** A track that could not be resolved, with the reason the services gave. */
    class ResolutionException(cause: Throwable) : IOException(cause.message, cause)

    companion object {
        const val SCHEME = "unify-ytm"
        private val readers = object : LinkedHashMap<String, YouTubeMediaReader>(16, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, YouTubeMediaReader>?): Boolean = size > 8
        }

        fun uri(videoID: String, video: Boolean = false): Uri = Uri.parse("$SCHEME://$videoID/${if (video) "video" else "audio"}")

        /** Forgets what was read of [videoID], so the next play resolves it again. */
        fun forget(videoID: String) = synchronized(readers) { readers.keys.removeAll { it.startsWith(videoID) } }
    }
}

/**
 * Every source the player reads: YouTube streams through their reader, SoundCloud's addresses over
 * plain HTTP, and files and documents on this phone.
 */
@OptIn(UnstableApi::class)
object MediaSources {
    private val http = OkHttpDataSource.Factory(Http.media as Call.Factory)
        .setUserAgent("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")

    private val routing = DataSource.Factory {
        object : DataSource {
            private var current: DataSource? = null
            private val listeners = mutableListOf<androidx.media3.datasource.TransferListener>()
            override fun addTransferListener(transferListener: androidx.media3.datasource.TransferListener) {
                listeners.add(transferListener)
            }

            override fun open(dataSpec: DataSpec): Long {
                val source = if (dataSpec.uri.scheme == YouTubeDataSource.SCHEME) YouTubeDataSource() else http.createDataSource()
                listeners.forEach(source::addTransferListener)
                current = source
                return source.open(dataSpec)
            }

            override fun read(buffer: ByteArray, offset: Int, length: Int): Int = current?.read(buffer, offset, length) ?: C.RESULT_END_OF_INPUT
            override fun getUri(): Uri? = current?.uri
            override fun getResponseHeaders(): Map<String, List<String>> = current?.responseHeaders ?: emptyMap()
            override fun close() {
                current?.close()
                current = null
            }
        }
    }

    val factory: DataSource.Factory by lazy { DefaultDataSource.Factory(Unify.context, routing) }
}
