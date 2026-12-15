package de.arturschwarz.unify.playback

import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import de.arturschwarz.unify.core.MusicSource
import de.arturschwarz.unify.core.Unify
import de.arturschwarz.unify.youtube.YouTubeMusic
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.abs

/** What the picture does to stay with the audio. */
object VideoSync {
    sealed class Correction {
        /** Stay paused on the current frame. */
        data object Hold : Correction()
        /** Too far apart for a change of speed: seek to the audio. */
        data object Jump : Correction()
        /** Play at this speed, closing any small gap. */
        data class Run(val speed: Float) : Correction()
    }

    const val FAR_OFF = 0.75
    const val IN_STEP = 0.04
    /** The head start a jump gives the picture to load before the audio reaches it. */
    const val FIRST_LEAD = 0.5

    /** [drift] is how far the picture is ahead of the audio, in seconds (negative: behind). */
    fun correction(drift: Double, playing: Boolean): Correction {
        if (!playing) return if (abs(drift) > 0.25) Correction.Jump else Correction.Hold
        if (abs(drift) > FAR_OFF) return Correction.Jump
        if (abs(drift) <= IN_STEP) return Correction.Run(1f)
        return Correction.Run((1 - (drift * 0.5).coerceIn(-0.1, 0.1)).toFloat())
    }
}

/** Whether the current track's music video is shown and loaded. */
data class VideoPreference(val byDefault: Boolean, val source: MusicSource?, val choice: Boolean?) {
    /** Loaded as the track plays, so the large player opens on it. */
    val preloads: Boolean get() = byDefault && source == MusicSource.youtubeMusic
    val shows: Boolean get() = choice ?: preloads

    /** Without the setting the picture is read only while the large player shows it. */
    fun loads(playerOnScreen: Boolean): Boolean = preloads || (playerOnScreen && shows)
}

/**
 * The music video of the track playing: a second, silent player that follows the audio player. The
 * audio is left as it is, so a picture that fails only brings the cover back.
 */
@OptIn(UnstableApi::class)
object MusicVideo {
    const val MAX_HEIGHT = 1080

    /** Whether the picture is loaded and can be shown. */
    var ready by mutableStateOf(false)
        private set
    /** Whether the video asked for could not be opened, so the cover takes its place. */
    var failed by mutableStateOf(false)
        private set
    /** The picture's width over its height. */
    var aspect by mutableDoubleStateOf(16.0 / 9)
        private set

    val engine: ExoPlayer by lazy {
        ExoPlayer.Builder(Unify.context)
            .setMediaSourceFactory(DefaultMediaSourceFactory(MediaSources.factory))
            .build().apply {
                volume = 0f
                trackSelectionParameters = trackSelectionParameters.buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, true).build()
                addListener(object : androidx.media3.common.Player.Listener {
                    override fun onRenderedFirstFrame() {
                        ready = true
                    }

                    override fun onVideoSizeChanged(videoSize: VideoSize) {
                        if (videoSize.width > 0 && videoSize.height > 0) {
                            aspect = videoSize.width * videoSize.pixelWidthHeightRatio.toDouble() / videoSize.height
                        }
                    }

                    override fun onPlayerError(error: PlaybackException) {
                        followed?.let { unavailable.add(it) }
                        failed = true
                        ready = false
                    }
                })
            }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var followed: String? = null
    private var following: Job? = null
    /** Videos that could not be opened: not tried again, so their cover is there from the start. */
    private val unavailable = HashSet<String>()
    private var lead = VideoSync.FIRST_LEAD
    /** The audio time a jump made the picture wait for. */
    private var waiting: Double? = null

    /** Keeps the picture of [videoID] (null for none) with the audio player, in place of whatever was followed before. */
    fun follow(videoID: String?, visible: () -> Boolean) {
        if (videoID == followed) return
        followed = videoID
        following?.cancel()
        stopPicture()
        if (videoID == null) return
        if (videoID in unavailable) {
            failed = true
            return
        }
        following = scope.launch {
            if (runCatching { YouTubeMusic.hasMusicVideo(videoID) }.getOrDefault(false) != true) return@launch
            engine.setMediaItem(MediaItem.Builder().setUri(YouTubeDataSource.uri(videoID, video = true)).setMimeType(MimeTypes.VIDEO_MP4).build())
            engine.prepare()
            engine.playWhenReady = false
            lead = VideoSync.FIRST_LEAD
            while (isActive) {
                sync(visible())
                delay(250)
            }
        }
    }

    private fun sync(visible: Boolean) {
        val audio = Player.engine
        if (engine.playbackState == androidx.media3.common.Player.STATE_IDLE || failed) return
        val playing = audio.isPlaying && visible
        val audioTime = audio.currentPosition / 1000.0
        waiting?.let { target ->
            // After a jump the picture holds its frame until the audio reaches it, then starts with it.
            if (playing && audioTime < target - 0.03 && audioTime > target - 3) {
                engine.playWhenReady = false
                return
            }
            waiting = null
        }
        val drift = engine.currentPosition / 1000.0 - audioTime
        when (val correction = VideoSync.correction(drift, playing)) {
            VideoSync.Correction.Hold -> engine.playWhenReady = false
            VideoSync.Correction.Jump -> {
                val target = audioTime + if (playing) lead else 0.0
                engine.seekTo((target * 1000).toLong())
                engine.playWhenReady = false
                waiting = if (playing) target else null
                // The next jump gives the picture a longer head start if it still could not keep up.
                lead = minOf(lead + 0.25, 2.0)
            }
            is VideoSync.Correction.Run -> {
                if (correction.speed == 1f) lead = VideoSync.FIRST_LEAD
                if (engine.playbackParameters.speed != correction.speed) engine.playbackParameters = PlaybackParameters(correction.speed)
                if (engine.playbackState == androidx.media3.common.Player.STATE_READY) engine.playWhenReady = true
            }
        }
    }

    private fun stopPicture() {
        ready = false
        failed = false
        waiting = null
        aspect = 16.0 / 9
        engine.stop()
        engine.clearMediaItems()
    }
}
