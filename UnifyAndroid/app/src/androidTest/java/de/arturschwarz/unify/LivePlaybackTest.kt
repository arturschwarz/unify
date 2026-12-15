package de.arturschwarz.unify

import androidx.media3.common.MediaItem
import androidx.media3.session.MediaBrowser
import androidx.media3.session.SessionToken
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.Preferences
import de.arturschwarz.unify.playback.PlaybackService
import de.arturschwarz.unify.playback.Player
import de.arturschwarz.unify.playback.RepeatMode
import de.arturschwarz.unify.soundcloud.SoundCloud
import de.arturschwarz.unify.youtube.TrackMatcher
import de.arturschwarz.unify.youtube.YouTubeMusic
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.guava.await
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Playback against the services, without an account: run with `-Pandroid.testInstrumentationRunnerArguments.live=1`.
 * A moving position, the playing state or a full buffer does not prove there is sound: every check reads
 * the decoded signal the player renders, after seeks and across track transitions.
 */
@RunWith(AndroidJUnit4::class)
class LivePlaybackTest {
    @Before
    fun live() {
        assumeTrue("Live tests run with live=1.", InstrumentationRegistry.getArguments().getString("live") == "1")
        runBlocking { main { Player.setRepeat(RepeatMode.off) } }
        Prefs.setDouble(Preferences.CROSSFADE, 0.0)
    }

    @After
    fun stop() = runBlocking {
        main { Player.pause() }
        Prefs.setDouble(Preferences.CROSSFADE, 0.0)
    }

    private suspend fun <T> main(block: () -> T): T = withContext(Dispatchers.Main) { block() }

    private suspend fun waitFor(seconds: Int, what: String, condition: () -> Boolean) {
        withTimeout(seconds * 1000L) {
            while (!main(condition)) delay(250)
        }
        assertTrue(what, main(condition))
    }

    /** The RMS level of what the player renders over [seconds]. */
    private suspend fun signal(seconds: Double = 2.0): Double {
        val start = Player.meter.snapshot()
        delay((seconds * 1000).toLong())
        val (rms, samples) = Player.meter.snapshot().since(start)
        assertTrue("No audio was rendered ($samples samples).", samples > 10_000)
        return rms
    }

    private suspend fun assertSound(where: String) {
        val rms = signal()
        assertTrue("Silence $where (RMS $rms).", rms > 0.005)
    }

    @Test
    fun youTubeMusicPlaysSeeksAndMovesOn() = runBlocking {
        val tracks = YouTubeMusic.searchSongs("Daft Punk Get Lucky").take(2)
        assertEquals(2, tracks.size)
        main { Player.play(tracks, 0) }
        waitFor(40, "The first song did not start.") { Player.engine.isPlaying }
        assertSound("at the start")
        val duration = main { Player.duration }
        assertTrue("The duration is wrong: $duration s.", duration in 60.0..1200.0)
        // A seek far into the song: the position follows and there is sound there.
        main { Player.seek(duration / 2) }
        waitFor(20, "The seek did not finish.") { Player.engine.isPlaying && Player.position >= duration / 2 - 1 }
        assertSound("after a seek")
        assertTrue("The position did not follow the seek.", main { Player.position } in (duration / 2 - 1)..(duration / 2 + 10))
        // The end of the song: the next one starts by itself, with sound.
        main { Player.seek(duration - 3) }
        waitFor(40, "The next song did not start.") { Player.index == 1 && Player.engine.isPlaying }
        assertSound("after the transition")
    }

    @Test
    fun soundCloudPlaysAndSeeks() = runBlocking {
        val tracks = SoundCloud.searchTracks("odesza", 10).filter { it.durationMs > 120_000 }.take(1)
        assertEquals(1, tracks.size)
        main { Player.play(tracks, 0) }
        waitFor(40, "The SoundCloud song did not start.") { Player.engine.isPlaying }
        assertSound("at the start")
        main { Player.seek(60.0) }
        waitFor(20, "The seek did not finish.") { Player.engine.isPlaying && Player.position >= 59 }
        assertSound("after a seek")
    }

    @Test
    fun spotifyTrackPlaysThroughItsMatch() = runBlocking {
        val song = Music(id = "spotify:track:test-blinding-lights", title = "Blinding Lights",
            subtitle = "The Weeknd", kind = MusicKind.track, durationMs = 200_040, album = "After Hours")
        TrackMatcher.forget(song.id)
        main { Player.play(listOf(song), 0) }
        waitFor(40, "The Spotify track's match did not start.") { Player.current == song && Player.engine.isPlaying }
        val match = TrackMatcher.known(song.id)
        assertNotNull("No YouTube Music match was found.", match)
        assertEquals(match, main { Player.videoID })
        assertSound("while playing the Spotify track's match")
    }

    @Test
    fun crossfadeOverlapsTheSongs() = runBlocking {
        Prefs.setDouble(Preferences.CROSSFADE, 5.0)
        val tracks = YouTubeMusic.searchSongs("Daft Punk Instant Crush").take(2)
        main { Player.play(tracks, 0) }
        waitFor(40, "The first song did not start.") { Player.engine.isPlaying }
        val duration = main { Player.duration }
        main { Player.seek(duration - 25) }
        // The next song becomes the current one before the first has ended, and there is sound all along.
        waitFor(60, "The crossfade did not start.") { Player.index == 1 }
        assertTrue("The crossfade waited for the end.", main { Player.engineChanges } > 0)
        assertSound("during and after the crossfade")
    }

    @Test
    fun theMusicVideoFollowsTheSong() = runBlocking {
        // Rick Astley's official video: it has a picture of its own.
        val song = de.arturschwarz.unify.core.Music(id = "ytm:track:dQw4w9WgXcQ", title = "Never Gonna Give You Up", subtitle = "Rick Astley",
            kind = de.arturschwarz.unify.core.MusicKind.track)
        assertTrue("YouTube Music does not know the video.", YouTubeMusic.hasMusicVideo("dQw4w9WgXcQ"))
        val texture = android.graphics.SurfaceTexture(0).apply { setDefaultBufferSize(640, 360) }
        val surface = android.view.Surface(texture)
        try {
            main {
                de.arturschwarz.unify.playback.MusicVideo.engine.setVideoSurface(surface)
                Player.play(listOf(song), 0)
            }
            waitFor(40, "The song did not start.") { Player.engine.isPlaying }
            main { de.arturschwarz.unify.playback.MusicVideo.follow("dQw4w9WgXcQ") { true } }
            waitFor(40, "The video showed no frame.") { de.arturschwarz.unify.playback.MusicVideo.ready }
            assertTrue("The video is not wider than tall.", main { de.arturschwarz.unify.playback.MusicVideo.aspect } > 1.2)
            delay(3000)
            // The picture keeps up with the audio.
            val drift = main { de.arturschwarz.unify.playback.MusicVideo.engine.currentPosition - Player.engine.currentPosition }
            assertTrue("The picture is ${drift} ms away from the audio.", kotlin.math.abs(drift) < 1000)
            assertSound("with the video")
        } finally {
            main {
                de.arturschwarz.unify.playback.MusicVideo.follow(null) { true }
                de.arturschwarz.unify.playback.MusicVideo.engine.clearVideoSurface()
            }
            surface.release()
            texture.release()
        }
    }

    @Test
    fun aDownloadedPlaylistPlaysFromItsFiles() = runBlocking {
        val tracks = YouTubeMusic.searchSongs("Daft Punk One More Time").take(1) + SoundCloud.searchTracks("odesza", 10).take(1)
        assertEquals(2, tracks.size)
        val playlist = main { de.arturschwarz.unify.app.AppModel.createLocalPlaylist("Download Test", tracks, opening = false) }
        try {
            main { de.arturschwarz.unify.playback.Downloads.keep(playlist.music, tracks) }
            waitFor(240, "The songs were not downloaded.") { de.arturschwarz.unify.playback.Downloads.isComplete(playlist.id) }
            for (track in tracks) {
                val file = de.arturschwarz.unify.playback.Downloads.local(track.id)?.first
                assertNotNull("${track.title} has no file.", file)
                file!!
                assertTrue("${file.name} is empty.", file.length() > 100_000)
            }
            // Played from the file: it starts, seeks and sounds.
            main { Player.play(tracks, 0) }
            waitFor(20, "The downloaded song did not start.") { Player.engine.isPlaying }
            assertTrue("The song did not play from its file.", main { Player.engine.currentMediaItem?.localConfiguration?.uri?.scheme } == "file")
            assertSound("from the file")
            main { Player.seek(60.0) }
            waitFor(20, "The seek did not finish.") { Player.engine.isPlaying && Player.position >= 59 }
            assertSound("after a seek in the file")
            main { Player.next() }
            waitFor(20, "The second downloaded song did not start.") { Player.index == 1 && Player.engine.isPlaying }
            assertSound("in the second downloaded song")
        } finally {
            main {
                Player.pause()
                de.arturschwarz.unify.app.AppModel.removeLocalPlaylist(playlist.id)
            }
            waitFor(10, "The files were not removed.") { tracks.all { de.arturschwarz.unify.playback.Downloads.local(it.id) == null } }
        }
    }

    @Test
    fun anAudioFileOnThePhonePlays() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        // Ten seconds of a 440 Hz tone, as a WAV file.
        val file = java.io.File(context.cacheDir, "tone.wav")
        val rate = 44_100
        val samples = rate * 10
        val data = java.nio.ByteBuffer.allocate(44 + samples * 2).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        data.put("RIFF".toByteArray()).putInt(36 + samples * 2).put("WAVE".toByteArray()).put("fmt ".toByteArray()).putInt(16)
            .putShort(1).putShort(1).putInt(rate).putInt(rate * 2).putShort(2).putShort(16).put("data".toByteArray()).putInt(samples * 2)
        for (index in 0 until samples) data.putShort((kotlin.math.sin(2 * Math.PI * 440 * index / rate) * 12_000).toInt().toShort())
        file.writeBytes(data.array())
        val added = de.arturschwarz.unify.library.LocalFiles.addFiles(listOf(android.net.Uri.fromFile(file)))
        assertEquals(1, added.tracks.size)
        val track = added.tracks[0]
        assertEquals(10_000.0, track.durationMs.toDouble(), 100.0)
        try {
            main { Player.play(listOf(track), 0) }
            waitFor(20, "The file did not start.") { Player.engine.isPlaying }
            val rms = signal()
            // A sine of amplitude 12000/32768 has an RMS of about 0.26.
            assertTrue("The tone is not what was rendered (RMS $rms).", rms in 0.2..0.32)
        } finally {
            main {
                Player.pause()
                de.arturschwarz.unify.app.AppModel.removeLocalFiles(listOf(track))
            }
        }
    }

    @Test
    fun theEqualizerShapesTheSound() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        // A 60 Hz tone: Bass Boost raises it, Bass Reducer lowers it.
        val file = java.io.File(context.cacheDir, "bass.wav")
        val rate = 44_100
        val samples = rate * 20
        val data = java.nio.ByteBuffer.allocate(44 + samples * 2).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        data.put("RIFF".toByteArray()).putInt(36 + samples * 2).put("WAVE".toByteArray()).put("fmt ".toByteArray()).putInt(16)
            .putShort(1).putShort(1).putInt(rate).putInt(rate * 2).putShort(2).putShort(16).put("data".toByteArray()).putInt(samples * 2)
        for (index in 0 until samples) data.putShort((kotlin.math.sin(2 * Math.PI * 60 * index / rate) * 6_000).toInt().toShort())
        file.writeBytes(data.array())
        val track = de.arturschwarz.unify.library.LocalFiles.addFiles(listOf(android.net.Uri.fromFile(file))).tracks.single()
        val equalizer = de.arturschwarz.unify.playback.Equalizer
        try {
            main {
                equalizer.turn(false)
                Player.play(listOf(track), 0)
            }
            waitFor(20, "The file did not start.") { Player.engine.isPlaying }
            delay(500)
            val flat = signal()
            main {
                equalizer.apply(de.arturschwarz.unify.playback.EqualizerPreset.all.first { it.name == "Bass Reducer" })
                equalizer.turn(true)
            }
            delay(500)
            val reduced = signal()
            assertTrue("Bass Reducer did not lower the bass ($flat → $reduced).", reduced < flat * 0.7)
        } finally {
            main {
                equalizer.apply(de.arturschwarz.unify.playback.EqualizerPreset.flat)
                equalizer.turn(false)
                Player.pause()
                de.arturschwarz.unify.app.AppModel.removeLocalFiles(listOf(track))
            }
        }
    }

    @Test
    fun carSearchPlaysTheRequestedSong() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val token = SessionToken(context, android.content.ComponentName(context, PlaybackService::class.java))
        val browser = withContext(Dispatchers.Main) { MediaBrowser.Builder(context, token).buildAsync().await() }
        try {
            val request = MediaItem.RequestMetadata.Builder().setSearchQuery("Daft Punk Get Lucky").build()
            main {
                browser.setMediaItem(MediaItem.Builder().setRequestMetadata(request).build())
                browser.prepare()
                browser.play()
            }
            waitFor(60, "The car search did not start Get Lucky.") {
                Player.current?.title?.contains("Get Lucky", ignoreCase = true) == true && Player.engine.isPlaying
            }
            assertSound("after the car requested a song")
        } finally {
            main { browser.release() }
        }
    }

    @Test
    fun theCarBrowsesHomeAndTheLibrary() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val token = SessionToken(context, android.content.ComponentName(context, PlaybackService::class.java))
        val browser = withContext(Dispatchers.Main) { MediaBrowser.Builder(context, token).buildAsync().await() }
        try {
            val root = withContext(Dispatchers.Main) { browser.getLibraryRoot(null).await() }.value
            assertNotNull(root)
            val tabs = withContext(Dispatchers.Main) { browser.getChildren(root!!.mediaId, 0, 10, null).await() }.value
            assertEquals(listOf("home", "library"), tabs?.map(MediaItem::mediaId))
            val library = withContext(Dispatchers.Main) { browser.getChildren("library", 0, 100, null).await() }.value
            assertNotNull(library)
            val home = withContext(Dispatchers.Main) { browser.getChildren("home", 0, 100, null).await() }.value
            assertNotNull(home)
        } finally {
            withContext(Dispatchers.Main) { browser.release() }
        }
    }
}
