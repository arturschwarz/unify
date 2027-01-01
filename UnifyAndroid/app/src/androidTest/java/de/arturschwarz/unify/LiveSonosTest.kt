package de.arturschwarz.unify

import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import de.arturschwarz.unify.playback.Player
import de.arturschwarz.unify.playback.RepeatMode
import de.arturschwarz.unify.playback.Sonos
import de.arturschwarz.unify.playback.SonosServer
import de.arturschwarz.unify.playback.YouTubeMediaReader
import de.arturschwarz.unify.youtube.YouTubeMusic
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Songs found and read from YouTube Music without an account, played by a real speaker: the arguments `sonos`
 * (the server's address) and `sonosRoom` (the exact name of the only room this may play in) turn it on.
 */
@RunWith(AndroidJUnit4::class)
class LiveSonosTest {
    private suspend fun <T> main(block: () -> T): T = withContext(Dispatchers.Main) { block() }

    private suspend fun waitFor(seconds: Int, what: String, condition: () -> Boolean) {
        val end = System.currentTimeMillis() + seconds * 1000
        while (!main(condition)) {
            if (System.currentTimeMillis() > end) throw AssertionError("$what (at ${Player.position} of song ${Player.index}, playing ${Player.isPlaying}, ${Player.message})")
            delay(200)
        }
    }

    /** The file read over several connections is the one read in order. */
    @Test
    fun aQuickDownloadIsTheSameFile() = runBlocking {
        assumeTrue("Live tests run with live=1.", InstrumentationRegistry.getArguments().getString("live") == "1")
        val folder = InstrumentationRegistry.getInstrumentation().targetContext.cacheDir
        val quick = File(folder, "quick")
        val plain = File(folder, "plain")
        try {
            val began = System.currentTimeMillis()
            YouTubeMediaReader("fa5IWHDbftI").downloadQuickly(quick, patience = 0)
            val between = System.currentTimeMillis()
            withContext(Dispatchers.IO) { YouTubeMediaReader("fa5IWHDbftI").download(plain) {} }
            Log.i("UnifySonos", "quick: ${between - began} ms, plain: ${System.currentTimeMillis() - between} ms")
            assertTrue(quick.length() > 1_000_000)
            assertTrue(quick.readBytes().contentEquals(plain.readBytes()))
        } finally {
            quick.delete()
            plain.delete()
        }
    }

    @Test
    fun theQueuePlaysInARealRoom() = runBlocking {
        val arguments = InstrumentationRegistry.getArguments()
        val address = arguments.getString("sonos")
        val name = arguments.getString("sonosRoom")
        assumeTrue("Runs with sonos and sonosRoom.", address != null && name != null)
        try {
            main {
                Player.setRepeat(RepeatMode.off)
                Sonos.server = SonosServer.parse(address!!)
                Sonos.look()
            }
            waitFor(15, "The rooms were not found.") { Sonos.rooms.isNotEmpty() }
            val room = Sonos.rooms.firstOrNull { it.name == name } ?: throw AssertionError("$name is not a room of its own now: ${Sonos.rooms}")
            val tracks = YouTubeMusic.searchSongs("Daft Punk Get Lucky").take(3)
            main {
                Player.playOn(room)
                Player.play(tracks, 0)
            }
            waitFor(60, "The first song did not start.") { Player.isPlaying && Player.position > 2 }
            assertNull(main { Player.engine.currentMediaItem })
            delay(10_000)
            main { Player.seek(Player.duration - 6) }
            waitFor(40, "The next song did not start.") { Player.index == 1 && Player.isPlaying && Player.position > 2 }
            main { Player.pause() }
            delay(2000)
            assertFalse(main { Player.isPlaying })
            val paused = main { Player.position }
            main { Player.play() }
            waitFor(10, "It did not go on.") { Player.isPlaying && Player.position > paused + 1 }
            main { Player.next() }
            waitFor(60, "The third song did not start.") { Player.index == 2 && Player.isPlaying && Player.position > 2 }
            assertEquals(room, main { Player.sonosRoom })
            main { Player.playOn(null) }
            waitFor(40, "The song did not come back to the phone.") { Player.engine.isPlaying }
            assertTrue(main { Player.position } > 1)
        } finally {
            main {
                Player.playOn(null)
                Player.pause()
            }
        }
    }
}
