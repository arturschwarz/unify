package de.arturschwarz.unify

import de.arturschwarz.unify.core.HttpFailure
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.playback.SonosAudio
import de.arturschwarz.unify.playback.SonosCommand
import de.arturschwarz.unify.playback.SonosHost
import de.arturschwarz.unify.playback.SonosItem
import de.arturschwarz.unify.playback.SonosPlayback
import de.arturschwarz.unify.playback.SonosRoom
import de.arturschwarz.unify.playback.SonosServer
import de.arturschwarz.unify.playback.SonosState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What plays in a Sonos room, against a made-up server. */
@OptIn(ExperimentalCoroutinesApi::class)
class SonosTest {
    /** A server whose speaker does what it is told at once. */
    private class Host : SonosHost {
        var state = SonosState(volume = 20)
        var items = emptyList<SonosItem>()
        val told = ArrayList<String>()
        var failure: HttpFailure? = null

        override suspend fun state(room: String): SonosState {
            delay(10)
            failure?.let { throw it }
            return state
        }

        override suspend fun tell(command: String, room: String, body: SonosCommand): SonosState {
            delay(10)
            failure?.let { throw it }
            told.add(command)
            when (command) {
                "play" -> {
                    items = body.items!!
                    state = SonosState(state.volume, body.session, items[0].id, "playing", body.position, 100.0)
                }
                "upcoming" -> items = items.take(1) + body.items!!
                "seek" -> state = state.copy(position = body.position)
                "pause" -> state = state.copy(state = "paused")
                "resume" -> state = state.copy(state = "playing")
                "volume" -> state = state.copy(volume = body.volume!!)
            }
            return state
        }
    }

    private fun song(number: Int) = Music(id = "youtube:track:$number", title = "Song $number", subtitle = "Artist", kind = MusicKind.track, durationMs = 90_000)

    private fun TestScope.playback(host: Host, handOver: suspend (Music) -> String = { it.title }) =
        SonosPlayback(SonosRoom("RINCON_A", "Kitchen"), host,
            CoroutineScope(backgroundScope.coroutineContext + SupervisorJob(backgroundScope.coroutineContext[Job])), { currentTime }, handOver)

    @Test
    fun theSongsThatFollowAreLinedUpAndGoneOnTo() = runTest {
        val host = Host()
        val playback = playback(host)
        assertEquals("playing", playback.play(song(1), 0, 30.0) { true }?.state)
        assertEquals(30.0, host.state.position!!, 0.0)
        playback.lineUp((2..6).map { it - 1 to song(it) })
        advanceTimeBy(200)
        assertEquals(listOf("Song 1", "Song 2", "Song 3", "Song 4"), host.items.map { it.title })
        // Going two songs on at once, as after a while asleep.
        val entry = playback.advance(host.items[2].id)!!
        assertEquals(2, entry.index)
        assertEquals(entry, playback.current)
        assertNull(playback.advance(host.items[1].id))
        // The queue changed: other songs follow, and none at last.
        playback.lineUp(listOf(0 to song(9)))
        advanceTimeBy(100)
        assertEquals(listOf("Song 1", "Song 9"), host.items.map { it.title })
        playback.lineUp(emptyList())
        advanceTimeBy(100)
        assertEquals(1, host.items.size)
    }

    @Test
    fun aSongThatCannotBeHadEndsTheLineAndOneIsHandedOverOnce() = runTest {
        val host = Host()
        val handed = ArrayList<String>()
        val playback = playback(host) { music ->
            handed.add(music.title)
            delay(500)
            if (music.title == "Song 3") throw HttpFailure("No recording.")
            music.title
        }
        playback.play(song(1), 0, 0.0) { true }
        playback.lineUp(listOf(1 to song(2), 2 to song(3), 3 to song(4)))
        advanceTimeBy(100)
        playback.lineUp(listOf(1 to song(2), 2 to song(3), 3 to song(4)))
        advanceTimeBy(2000)
        assertEquals(listOf("Song 1", "Song 2"), host.items.map { it.title })
        assertEquals(listOf("Song 1", "Song 2", "Song 3"), handed)
    }

    @Test
    fun aSongNoLongerWantedIsNotPutOn() = runTest {
        val host = Host()
        val playback = playback(host) { delay(300); it.title }
        var wanted = true
        launch { assertNull(playback.play(song(1), 0, 0.0) { wanted }) }
        advanceTimeBy(100)
        wanted = false
        advanceTimeBy(1000)
        assertEquals(emptyList<String>(), host.told)
        assertFalse(playback.loaded)
    }

    @Test
    fun theRoomIsFollowedWithItsVolumeAndItsTroubles() = runTest {
        val host = Host()
        val playback = playback(host)
        val seen = ArrayList<Pair<String?, Float?>>()
        val troubles = ArrayList<String?>()
        playback.onState = { state, volume -> seen.add(state.state to volume) }
        playback.onTrouble = { troubles.add(it) }
        playback.start()
        advanceTimeBy(50)
        assertEquals(null to 0.2f, seen.last())
        playback.play(song(1), 0, 0.0) { true }
        // While the volume is set here, the room's own is not taken for a change from elsewhere.
        playback.setVolume(0.5f)
        playback.setVolume(0.6f)
        advanceTimeBy(1500)
        assertEquals(listOf("play", "volume"), host.told)
        assertEquals(60, host.state.volume)
        assertTrue(seen.drop(1).none { it.second == 0.5f })
        host.state = host.state.copy(volume = 35)
        advanceTimeBy(5000)
        assertEquals("playing" to 0.35f, seen.last())

        host.failure = HttpFailure("The Sonos server does not answer.")
        advanceTimeBy(3000)
        assertEquals(emptyList<String?>(), troubles)
        advanceTimeBy(3000)
        assertEquals(listOf<String?>("The Sonos server does not answer."), troubles)
        host.failure = null
        advanceTimeBy(1500)
        assertNull(troubles.last())

        host.failure = HttpFailure("Something else plays in this room now.", 409)
        playback.pause()
        runCurrent()
        advanceTimeBy(20)
        assertEquals("released", seen.last().first)
    }

    @Test
    fun addressesAndNames() {
        assertEquals("http://192.168.1.20:8674/", SonosServer.parse(" 192.168.1.20 ").toString())
        assertEquals("http://pi.local:9000/", SonosServer.parse("pi.local:9000/x?y").toString())
        assertEquals("http://pi.local/", SonosServer.parse("http://pi.local:80").toString())
        assertEquals("https://music.example/", SonosServer.parse("https://music.example").toString())
        assertEquals("http://192.168.1.20:8674/", SonosServer.announced("192.168.1.20:8674").toString())
        for (elsewhere in listOf("8.8.8.8:80", "evil.example:80", "192.168.1.20", "192.168.1.20:80/x", "")) assertNull(SonosServer.announced(elsewhere))
        assertNull(SonosServer.parse(""))
        assertNull(SonosServer.parse("not an address"))
        val name = SonosAudio.name("file:Ä b.mp3", 5, 1)
        assertTrue(Regex("file-[0-9a-f]{32}").matches(name))
        assertNotEquals(name, SonosAudio.name("file:Ä b.mp3", 6, 1))
    }
}
