package de.arturschwarz.unify

import de.arturschwarz.unify.app.MusicSearch
import de.arturschwarz.unify.app.SearchResults
import de.arturschwarz.unify.app.SearchScope
import de.arturschwarz.unify.app.UpdateRules
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.ui.coverStep
import de.arturschwarz.unify.core.YouTubeIDs
import de.arturschwarz.unify.youtube.YouTubeParsing
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Searching for playlists, the kept results, and the rules of the swipe and of updates by themselves. The services are doubles. */
class SearchTest {
    private val asked = mutableListOf<String>()
    private var answer = SearchResults(playlists = listOf(playlist("spotify:playlist:90s")))

    private fun playlist(id: String) = Music(id = id, title = id, subtitle = "", kind = MusicKind.playlist)

    private suspend fun MusicSearch.ask(text: String, scope: SearchScope = SearchScope.all, submissions: Int = 0, spotify: Boolean = true) =
        run(MusicSearch.Request(text, scope, submissions, spotify)) { words, _ ->
            asked += words
            answer
        }

    @Test
    fun comingBackToTheResultsDoesNotSearchAgain() = runTest {
        val search = MusicSearch()
        search.ask("90s")
        search.ask("90s")
        assertEquals(listOf("90s"), asked)
        assertNotNull(search.outcome)
        search.ask("90s", submissions = 1)
        search.ask("90s", SearchScope.youtube, submissions = 1)
        search.ask("80s", SearchScope.youtube, submissions = 1)
        search.ask("80s", SearchScope.youtube, submissions = 1, spotify = false)
        assertEquals(listOf("90s", "90s", "90s", "80s", "80s"), asked)
    }

    @Test
    fun anEmptyFieldForgetsTheResultsAndAFailedSearchIsTriedAgain() = runTest {
        val search = MusicSearch()
        search.ask("90s")
        search.ask("")
        assertNull(search.outcome)
        answer = SearchResults(errors = listOf("Spotify: offline"))
        search.ask("90s")
        search.ask("90s")
        assertEquals(3, asked.size)
        assertFalse(search.searching)
    }

    @Test
    fun resultsOfTheServicesAlternate() {
        val mixed = SearchResults.interleave(listOf("spotify:playlist:a", "spotify:playlist:b", "ytm:playlist:c").map(::playlist))
        assertEquals(listOf("ytm:playlist:c", "spotify:playlist:a", "spotify:playlist:b"), mixed.map { it.id })
    }

    @Test
    fun playlistsAreReadFromASearch() {
        fun row(id: String, title: String) = """{"musicResponsiveListItemRenderer": {
            "flexColumns": [{"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "$title"}]}}},
                {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Redlist"}, {"text": " • "}, {"text": "354M views"}]}}}],
            "thumbnail": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://yt3.example/cover=s192"}]}}},
            "navigationEndpoint": {"browseEndpoint": {"browseId": "$id"}}}}"""
        val rows = YouTubeParsing.playlistRows(JSONObject("""{"contents": [${row("VLPL90s", "90's Hits")}, ${row("VLPL90s", "90's Hits")},
            ${row("VLSE", "Episodes")}, ${row("UCartist", "An artist")}]}"""))
        assertEquals(listOf(YouTubeIDs.PLAYLIST + "PL90s"), rows.map { it.id })
        assertEquals("90's Hits", rows[0].title)
        assertEquals("Redlist • 354M views", rows[0].subtitle)
        assertEquals(MusicKind.playlist, rows[0].kind)
        assertNotNull(rows[0].imageURL)
    }

    @Test
    fun aSwipeCountsWhenFarOrQuick() {
        fun step(distance: Float, velocity: Float = 0f) = coverStep(distance, velocity, 400f, 500f)
        assertEquals(1, step(-150f))
        assertEquals(-1, step(150f))
        assertEquals(0, step(-80f))
        assertEquals(1, step(-40f, -900f))
        assertEquals(0, step(-150f, 900f))
    }

    @Test
    fun aFailedDownloadIsNotTriedByItselfWithEverySong() {
        val now = 10_000_000L
        assertTrue(UpdateRules.triesByItself("1.3.0", null, now))
        assertFalse(UpdateRules.triesByItself("1.3.0", "1.3.0" to now - 60_000, now))
        assertTrue(UpdateRules.triesByItself("1.3.0", "1.3.0" to now - 3_600_000, now))
        assertTrue(UpdateRules.triesByItself("1.4.0", "1.3.0" to now, now))
    }
}
