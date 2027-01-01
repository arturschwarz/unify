package de.arturschwarz.unify

import de.arturschwarz.unify.app.ArtistReleases
import de.arturschwarz.unify.app.NewMusicPicks
import de.arturschwarz.unify.app.UnifyRelease
import de.arturschwarz.unify.app.UpdateRules
import de.arturschwarz.unify.core.ListeningHistory
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.MusicSource
import de.arturschwarz.unify.core.PlaylistCsv
import de.arturschwarz.unify.core.Proto
import de.arturschwarz.unify.core.SidebarSection
import de.arturschwarz.unify.core.TrackColumn
import de.arturschwarz.unify.core.TrackList
import de.arturschwarz.unify.core.TrackOrder
import de.arturschwarz.unify.core.TrackSearch
import de.arturschwarz.unify.core.formatDuration
import de.arturschwarz.unify.core.playlistCover
import de.arturschwarz.unify.core.proto
import de.arturschwarz.unify.core.JsonFormat
import de.arturschwarz.unify.playback.DownloadManifest
import de.arturschwarz.unify.playback.DownloadedCollection
import de.arturschwarz.unify.playback.HlsMediaPlaylist
import de.arturschwarz.unify.playback.QueueShuffle
import de.arturschwarz.unify.playback.RepeatMode
import de.arturschwarz.unify.playback.VideoSync
import de.arturschwarz.unify.soundcloud.SoundCloudParsing
import de.arturschwarz.unify.spotify.Hashcash
import de.arturschwarz.unify.spotify.SpotifyDecoding
import de.arturschwarz.unify.spotify.SpotifyGoogle
import de.arturschwarz.unify.spotify.SpotifyIDs
import de.arturschwarz.unify.spotify.SpotifyPlaylistChanges
import de.arturschwarz.unify.youtube.MatchQuery
import de.arturschwarz.unify.youtube.PoTokenFailure
import de.arturschwarz.unify.youtube.PoTokenPage
import de.arturschwarz.unify.youtube.ScrambledAddress
import de.arturschwarz.unify.youtube.TrackMatcher
import de.arturschwarz.unify.youtube.YouTubeFailure
import de.arturschwarz.unify.youtube.YouTubeFormat
import de.arturschwarz.unify.youtube.YouTubeParsing
import de.arturschwarz.unify.youtube.YouTubeSolver
import de.arturschwarz.unify.youtube.delegatedPageID
import de.arturschwarz.unify.youtube.mergeCookies
import de.arturschwarz.unify.youtube.playbackCookie
import de.arturschwarz.unify.youtube.sapisidHash
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private fun track(id: String, title: String = id, artist: String = "Artist", album: String = "", ms: Int = 200_000, image: String? = null) =
    Music(id = id, title = title, subtitle = artist, kind = MusicKind.track, durationMs = ms, album = album, imageURL = image)

class CoreTest {
    @Test
    fun sourcesComeFromTheIds() {
        assertEquals(MusicSource.spotify, track("spotify:track:x").source)
        assertEquals(MusicSource.youtubeMusic, track("ytm:track:x").source)
        assertEquals(MusicSource.soundCloud, track("sc:track:1").source)
        assertEquals(MusicSource.local, track("local:playlist:x").source)
        assertEquals(MusicSource.file, track("file:track:x").source)
    }

    @Test
    fun spotifyCreditsSplitIntoArtists() {
        assertEquals(listOf("A", "B"), track("spotify:track:x", artist = "A, B").artistNames)
        assertEquals(listOf("A, B"), track("ytm:track:x", artist = "A, B").artistNames)
    }

    @Test
    fun durationsReadAsTheyDo() {
        assertEquals("3:05", formatDuration(185_000))
        assertEquals("1:01:01", formatDuration(3_661_000))
        assertEquals("", formatDuration(0))
    }

    @Test
    fun aCoverIsFourPicturesOrOne() {
        val four = (1..5).map { track("t$it", image = "https://i/$it") }
        assertEquals(4, playlistCover(four).size)
        assertEquals(listOf("https://i/1"), playlistCover(four.take(3)))
    }

    @Test
    fun protobufRoundTrips() {
        val data = proto {
            int(1, 150)
            int(2, -1)
            string(3, "hello")
            message(4) { int(1, 7) }
            string(5, "a")
            string(5, "b")
        }
        val message = Proto(data)
        assertEquals(150L, message.number(1))
        assertEquals(-1L, message.number(2))
        assertEquals("hello", message.text(3))
        assertEquals(7L, message.message(4)?.number(1))
        assertEquals(listOf("a", "b"), message.texts(5))
    }

    @Test
    fun listsSortByColumnsAndDates() {
        val list = TrackList(listOf(track("a", "Zebra", ms = 0), track("b", "apple", ms = 100), track("c", "Mango", ms = 50)),
            listOf(1L, 3L, 2L))
        assertEquals(listOf("b", "c", "a"), list.ordered(TrackOrder.Column(TrackColumn.title, true)).map { it.id })
        assertEquals(listOf("a", "c", "b"), list.ordered(TrackOrder.Column(TrackColumn.title, false)).map { it.id })
        // Songs without a length go last either way.
        assertEquals(listOf("c", "b", "a"), list.ordered(TrackOrder.Column(TrackColumn.duration, true)).map { it.id })
        assertEquals(listOf("b", "c", "a"), list.ordered(TrackOrder.RecentlyAdded).map { it.id })
        assertEquals(listOf("c", "b", "a"), list.ordered(TrackOrder.Reversed).map { it.id })
        assertEquals(TrackOrder.Column(TrackColumn.album, false), TrackOrder.from("album-descending"))
    }

    @Test
    fun searchingAListIgnoresCaseAndAccents() {
        val tracks = listOf(track("a", "Café del Mar", "Energy 52"), track("b", "Other"))
        assertEquals(listOf(0), TrackSearch.places(tracks, "cafe energy"))
        assertEquals(listOf(0, 1), TrackSearch.places(tracks, " "))
    }

    @Test
    fun csvRoundTripsTheWayMeloWritesIt() {
        val tracks = listOf(track("spotify:track:abc", "Song, with comma", "A \"B\""), track("ytm:track:xyz", "Two"), track("sc:track:12", "Three"))
        val text = PlaylistCsv.write("Mix", tracks)
        assertTrue(text.startsWith("playlist,source,id,title,artists,album,duration_ms,image_url,url\r\n"))
        val read = PlaylistCsv.read(text, "Fallback")
        assertEquals("Mix", read.name)
        assertEquals(tracks.map { it.id }, read.tracks.map { it.id })
        assertEquals("Song, with comma", read.tracks[0].title)
        assertEquals("A \"B\"", read.tracks[0].subtitle)
    }

    @Test
    fun theHistoryRanksArtistsAndSkipsRepeats() {
        val history = ListeningHistory(null)
        val now = 1_000_000_000L
        history.record(track("1", artist = "A & B"), null, now)
        history.record(track("1", artist = "A & B"), null, now + 5_000)
        history.record(track("2", artist = "A"), null, now + 400_000)
        assertEquals(2, history.plays.size)
        // "A & B" counts for A, who is also credited alone.
        assertEquals("A", history.topArtists(5).first().name)
        assertEquals("C", ListeningHistory.firstCredit("C feat. D, E"))
    }

    @Test
    fun sectionsMovePastHiddenOnes() {
        val order = SidebarSection.entries.toList()
        val moved = SidebarSection.moving(SidebarSection.local, SidebarSection.Direction.up, order, setOf(SidebarSection.spotify, SidebarSection.local))
        assertEquals(SidebarSection.local, moved.first())
        assertEquals(order.toSet(), SidebarSection.arranged(listOf("files", "nothing")).toSet())
        assertEquals(SidebarSection.files, SidebarSection.arranged(listOf("files")).first())
    }

    @Test
    fun sidebarSectionsMoveToAnEdgeAndToAPlace() {
        val order = SidebarSection.entries.toList()
        assertEquals(SidebarSection.files, SidebarSection.moving(SidebarSection.files, SidebarSection.Direction.up, order).first())
        assertEquals(SidebarSection.spotify, SidebarSection.moving(SidebarSection.spotify, SidebarSection.Direction.down, order).last())
        // YouTube Music is hidden: SoundCloud dragged to the top goes before Spotify, YouTube Music stays between.
        val shown = setOf(SidebarSection.spotify, SidebarSection.soundCloud, SidebarSection.local, SidebarSection.files)
        assertEquals(listOf(SidebarSection.soundCloud, SidebarSection.spotify, SidebarSection.youtubeMusic, SidebarSection.local, SidebarSection.files),
            SidebarSection.placing(SidebarSection.soundCloud, 0, order, shown))
        assertEquals(listOf(SidebarSection.youtubeMusic, SidebarSection.soundCloud, SidebarSection.local, SidebarSection.files, SidebarSection.spotify),
            SidebarSection.placing(SidebarSection.spotify, 3, order, shown))
        val dragged = listOf(SidebarSection.files, SidebarSection.local, SidebarSection.spotify, SidebarSection.soundCloud)
        assertEquals(dragged, SidebarSection.arranging(dragged, order, shown).filter { it in shown })
        assertEquals(order.size, SidebarSection.arranging(dragged, order, shown).toSet().size)
    }
}

class SpotifyTest {
    @Test
    fun gidsBecomeBase62Ids() {
        val gid = ByteArray(16) { if (it == 15) 1 else 0 }
        assertEquals("spotify:track:0000000000000000000001", SpotifyIDs.uri("track", gid))
        assertNull(SpotifyIDs.uri("track", ByteArray(3)))
    }

    @Test
    fun urisAreCanonical() {
        assertEquals("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M", SpotifyIDs.canonical("spotify:user:spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"))
        assertNull(SpotifyIDs.canonical("spotify:episode:37i9dQZF1DXcBWIGoYBM5M"))
        assertNull(SpotifyIDs.canonical("spotify:track:short"))
    }

    @Test
    fun imagesAreAskedLargest() {
        assertEquals("https://i.scdn.co/image/ab67616d0000b273" + "0".repeat(24),
            SpotifyIDs.largestImage("https://i.scdn.co/image/ab67616d00001e02" + "0".repeat(24)))
        assertNull(SpotifyIDs.artwork("https://evil.example/image.png"))
    }

    @Test
    fun hashcashFindsAndChecksSolutions() = runBlocking {
        val prefix = byteArrayOf(1, 2, 3, 4)
        val suffix = Hashcash.solve(byteArrayOf(9), prefix, 10)
        assertEquals(16, suffix.size)
        assertTrue(Hashcash.isSolution(prefix, suffix, 10))
    }

    @Test
    fun googlesRedirectCarriesTheSignIn() {
        val redirect = SpotifyGoogle.redirect("https://accounts.spotify.com/login/google/redirect#code=abc&id_token=xyz&state=s")
        assertEquals("abc", redirect?.code)
        assertEquals("xyz", redirect?.idToken)
        assertNull(SpotifyGoogle.redirect("https://example.com/login/google/redirect#code=abc"))
        assertEquals("access_denied", SpotifyGoogle.redirect("https://accounts.spotify.com/login/google/redirect?error=access_denied")?.error)
    }

    @Test
    fun searchFindsPublicPlaylists() {
        val albums = "abcd".map { it.toString().repeat(40) }
        val found = SpotifyDecoding.search(proto {
            message(1) {
                string(1, "spotify:playlist:37i9dQZF1DXbTxeAdrVG2l")
                string(2, "90s Party")
                string(3, "spotify:mosaic:" + albums.joinToString(":"))
                message(7) { int(3, 150) }
            }
        }).single()
        assertEquals(MusicKind.playlist, found.kind)
        assertEquals("150 songs", found.subtitle)
        assertEquals("https://mosaic.scdn.co/640/" + albums.joinToString(""), found.imageURL)
    }

    @Test
    fun searchSkipsVideosAndDuplicates() {
        fun hit(uri: String, title: String, type: Int? = null) = proto {
            string(1, uri)
            string(2, title)
            if (type != null) message(5) { int(14, type) }
        }
        val data = proto {
            bytes(1, hit("spotify:track:0000000000000000000001", "Song"))
            bytes(1, hit("spotify:track:0000000000000000000002", "Video", 3))
            bytes(1, hit("spotify:track:0000000000000000000001", "Song again"))
            bytes(1, hit("spotify:artist:0000000000000000000003", "Artist"))
        }
        assertEquals(listOf("Song", "Artist"), SpotifyDecoding.search(data).map { it.title })
    }

    @Test
    fun playlistChangesAppendInOrder() {
        val op = Proto(SpotifyPlaylistChanges.add(listOf("spotify:track:a", "spotify:track:b"), 5))
        assertEquals(2L, op.number(1))
        val add = op.message(2)!!
        assertEquals(listOf("spotify:track:a", "spotify:track:b"), add.messages(2).map { it.text(1) })
        assertEquals(1L, add.number(4))
    }

    @Test
    fun releasesAreNewestFirst() {
        val albums = listOf(Music("a", "A", "", MusicKind.album, note = "2019"), Music("b", "B", "", MusicKind.album, note = ""),
            Music("c", "C", "", MusicKind.album, note = "2023"))
        assertEquals(listOf("c", "a", "b"), SpotifyDecoding.newestFirst(albums).map { it.id })
    }
}

class YouTubeTest {
    @Test
    fun theTokenPageGetsItsArgumentsAsQuotedValues() {
        // BotGuard's interpreter starts with a comment, and its global name looks like a variable: both must stay strings.
        val arguments = JSONObject().put("interpreter", "//# sourceMappingURL=x\nvar a = \"b\";").put("globalName", "TtYJZtQMZqKlne3GR7G5")
            .put("token", org.json.JSONArray(listOf(1, 2)))
        val script = PoTokenPage.script(7, "return globalName;", arguments)
        val declaration = script.lines().map { it.trim() }.first { it.startsWith("const ") }
        assertTrue(declaration.startsWith("const { "))
        val literal = JSONObject(declaration.substringAfter("} = ").removeSuffix(";"))
        assertEquals("//# sourceMappingURL=x\nvar a = \"b\";", literal.getString("interpreter"))
        assertEquals("TtYJZtQMZqKlne3GR7G5", literal.getString("globalName"))
        assertEquals(2, literal.getJSONArray("token").length())
        assertFalse("nothing of the interpreter is written as code", script.lines().any { it.trim().startsWith("var a") })
        assertTrue(script.contains("UnifyBridge.done(7,"))
    }

    @Test
    fun aFailedStreamNamesWhyTheAccountCouldNotHelp() {
        val anonymous = YouTubeFailure("YouTube gave no audio address without a proof-of-origin token.", "OK")
        val token = YouTubeFailure.explained(anonymous, PoTokenFailure("The token page did not answer."))
        assertEquals("YouTube gives this song’s audio only with a proof-of-origin token, and Unify could not make one: The token page did not answer.", token.message)
        assertEquals("OK", token.status)
        val other = YouTubeFailure.explained(anonymous, YouTubeFailure("Video unavailable."))
        assertEquals("YouTube gave no audio address without a proof-of-origin token. Your YouTube account could not open it either: Video unavailable.", other.message)
    }

    @Test
    fun theBestMatchIsTheOriginal() {
        val query = MatchQuery("k", "Blinding Lights", "The Weeknd", 200_000)
        val original = track("ytm:track:1", "Blinding Lights", "The Weeknd", ms = 201_000)
        val remix = track("ytm:track:2", "Blinding Lights (Remix)", "The Weeknd", ms = 260_000)
        val cover = track("ytm:track:3", "Blinding Lights", "Someone Else", ms = 199_000)
        assertEquals("ytm:track:1", TrackMatcher.bestMatch(query, listOf(remix, cover, original), emptyList())?.first?.id)
        assertTrue(TrackMatcher.score(query, remix) < TrackMatcher.score(query, original))
        assertEquals("Song", TrackMatcher.coreTitle("Song - Remastered 2011"))
        assertEquals("Song", TrackMatcher.coreTitle("Song (feat. X)"))
    }

    @Test
    fun theSameTitleByAnotherArtistIsRefused() {
        val gravity = MatchQuery("k", "Gravity", "Alexander, LAUTRE.", 192_111)
        val other = track("ytm:track:1", "Gravity", "Alex Alexander", ms = 201_000)
        assertEquals(null, TrackMatcher.bestMatch(gravity, listOf(other), emptyList()))
        for ((title, artist) in listOf("Gravity" to "Alexander & LAUTRE.", "Gravity" to "Alexander und LAUTRE.",
            "Alexander & LAUTRE. - Gravity" to "Tribal Trap", "Alexander | Gravity" to "Uploads")) {
            val match = TrackMatcher.bestMatch(gravity, listOf(other), listOf(track("ytm:track:2", title, artist, ms = 193_000)))
            assertEquals(title, "ytm:track:2", match?.first?.id)
            assertTrue(title, TrackMatcher.isCertain(gravity, match))
        }
        assertEquals(listOf("Gravity Alexander LAUTRE.", "Gravity Alexander"), TrackMatcher.searchTexts(gravity))
        // The song's own title, repeated, is no proof of the artist.
        assertEquals(null, TrackMatcher.bestMatch(gravity, emptyList(), listOf(track("ytm:track:3", "Gravity | Gravity", "Someone", ms = 193_000))))
    }

    @Test
    fun theRemixAskedForIsFound() {
        val query = MatchQuery("k", "Singularity - Altare Remix", "REMNANT.exe, Altare", 236_000)
        val original = track("ytm:track:1", "Singularity", "REMNANT.exe", ms = 236_000)
        val otherRemix = track("ytm:track:2", "Singularity (Someone Remix)", "REMNANT.exe", ms = 236_000)
        val remix = track("ytm:track:3", "REMNANT.exe - Singularity (Altare Remix)", "REMNANT.exe", ms = 237_000)
        assertEquals("ytm:track:3", TrackMatcher.bestMatch(query, listOf(original, otherRemix), listOf(remix))?.first?.id)
        assertEquals("Singularity - Altare Remix REMNANT.exe Altare", TrackMatcher.searchTexts(query).first())
    }

    @Test
    fun audioFormatsPreferKnownLengthsAndBitrate() {
        val formats = listOf(
            YouTubeFormat(1, "u", null, "audio/mp4", 128, -1),
            YouTubeFormat(2, "u", null, "audio/mp4", 64, 1000),
            YouTubeFormat(3, "u", null, "audio/mp4", 256, 2000),
        )
        assertEquals(listOf(3, 2, 1), YouTubeParsing.preferredOrder(formats).map { it.itag })
        val video = listOf(YouTubeFormat(1, "u", null, "video/mp4", 1, 1, 2160), YouTubeFormat(2, "u", null, "video/mp4", 1, 1, 720),
            YouTubeFormat(3, "u", null, "video/mp4", 1, 1, 1080))
        assertEquals(listOf(3, 2, 1), YouTubeParsing.preferredVideo(video, 1080).map { it.itag })
    }

    @Test
    fun scrambledAddressesAreSolved() {
        val format = YouTubeFormat(1, null, "s=ABC&sp=sig&url=https%3A%2F%2Fr1.googlevideo.com%2Fplay%3Fn%3Dxyz%26a%3D1", "audio/mp4", 1, 1)
        val scrambled = ScrambledAddress.from(format)!!
        assertEquals("ABC", scrambled.signature)
        assertEquals("xyz", scrambled.n)
        val solved = scrambled.solved(YouTubeSolver.Solutions(mapOf("xyz" to "NNN"), mapOf("ABC" to "S/G")))
        assertEquals("https://r1.googlevideo.com/play?n=NNN&a=1&sig=S%2FG", solved)
        assertNull(scrambled.solved(YouTubeSolver.Solutions()))
    }

    @Test
    fun cookiesFollowGoogle() {
        assertEquals("A=1; B=3; C=4", mergeCookies("A=1; B=2; D=5", listOf("B=3; Path=/", "C=4", "D=; Max-Age=0")))
        assertEquals("A=1; PREF=f6=8&hl=de&gl=DE", playbackCookie("A=1; PREF=f6=8&hl=en", "de", "DE"))
        assertEquals("page", delegatedPageID("page||account"))
        assertNull(delegatedPageID("account||"))
        assertTrue(sapisidHash("sid", "https://music.youtube.com", 1).startsWith("SAPISIDHASH 1_"))
    }

    @Test
    fun trackRowsReadTheirColumns() {
        val row = JSONObject("""
            {"musicResponsiveListItemRenderer": {
              "flexColumns": [
                {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                  {"text": "Song", "navigationEndpoint": {"watchEndpoint": {"videoId": "VID"}}}]}}},
                {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                  {"text": "Song"}, {"text": " • "}, {"text": "Artist"}, {"text": " • "},
                  {"text": "Album", "navigationEndpoint": {"browseEndpoint": {"browseEndpointContextSupportedConfigs":
                    {"browseEndpointContextMusicConfig": {"pageType": "MUSIC_PAGE_TYPE_ALBUM"}}}}},
                  {"text": " • "}, {"text": "3:21"}]}}}
              ]}}
        """.trimIndent())
        val music = YouTubeParsing.trackRows(row).single()
        assertEquals("ytm:track:VID", music.id)
        assertEquals("Artist", music.subtitle)
        assertEquals("Album", music.album)
        assertEquals(201_000, music.durationMs)
    }

    @Test
    fun releaseYearsAreRead() {
        assertEquals(2025, YouTubeParsing.releaseYear("Single • 2025"))
        assertNull(YouTubeParsing.releaseYear("Album • Artist"))
    }
}

class PlaybackTest {
    @Test
    fun repeatDecidesWhatFollows() {
        assertEquals(1, RepeatMode.off.following(0, 3, true))
        assertNull(RepeatMode.off.following(2, 3, true))
        assertEquals(0, RepeatMode.all.following(2, 3, false))
        assertEquals(2, RepeatMode.one.following(2, 3, true))
        // Next still moves on with Repeat One.
        assertNull(RepeatMode.one.following(2, 3, false))
        assertEquals(RepeatMode.all, RepeatMode.off.cycled)
    }

    @Test
    fun shuffleKeepsTheCurrentSongAndTheQueuedOnes() {
        val order = QueueShuffle.order(10, 4, listOf(5, 6))
        assertEquals(listOf(4, 5, 6), order.take(3))
        assertTrue(QueueShuffle.isValid(order, 10))
        val items = (0 until 10).toList()
        val shuffled = QueueShuffle.apply(order, items)!!
        assertEquals(items, QueueShuffle.unshuffle(shuffled, order))
        assertFalse(QueueShuffle.isValid(listOf(0, 0), 2))
    }

    @Test
    fun queuedSongsCountDown() {
        assertEquals(2, QueueShuffle.queued(3, 4, 5))
        assertEquals(3, QueueShuffle.queued(3, 4, 4))
        assertEquals(0, QueueShuffle.queued(3, 4, 9))
    }

    @Test
    fun thePictureCatchesUpWithTheSound() {
        assertEquals(VideoSync.Correction.Jump, VideoSync.correction(2.0, true))
        assertEquals(VideoSync.Correction.Run(1f), VideoSync.correction(0.01, true))
        val behind = VideoSync.correction(-0.2, true) as VideoSync.Correction.Run
        assertTrue(behind.speed > 1)
        assertEquals(VideoSync.Correction.Hold, VideoSync.correction(0.1, false))
    }

    @Test
    fun hlsPlaylistsListTheirParts() {
        val text = """
            #EXTM3U
            #EXT-X-MAP:URI="init.mp4",BYTERANGE="100@0"
            #EXT-X-BYTERANGE:200@100
            seg.mp4
            #EXT-X-BYTERANGE:300
            seg.mp4
        """.trimIndent()
        val playlist = HlsMediaPlaylist.parse(text, "https://cdn.example/a/list.m3u8")
        assertEquals("https://cdn.example/a/init.mp4", playlist.initialization?.url)
        assertEquals(0L..99L, playlist.initialization?.range)
        assertEquals(listOf(100L..299L, 300L..599L), playlist.segments.map { it.range })
    }

    @Test
    fun aPausedListWaitsUnlessAnotherListHoldsTheSong() {
        val a = Music("spotify:playlist:a", "A", "", MusicKind.playlist)
        val b = Music("spotify:playlist:b", "B", "", MusicKind.playlist)
        val manifest = DownloadManifest(
            collections = listOf(
                DownloadedCollection(a, listOf(track("ytm:track:1"), track("ytm:track:2"))),
                DownloadedCollection(b, listOf(track("ytm:track:2"), track("ytm:track:3"))),
            ),
            pausedLists = setOf(a.id),
        )
        assertEquals(listOf("ytm:track:2", "ytm:track:3"), manifest.missing.map { it.id })
        // Its songs on disk are still wanted: pausing deletes nothing.
        assertEquals(listOf("ytm:track:1", "ytm:track:2", "ytm:track:3"), manifest.wanted.map { it.id })
        assertEquals(0 to 2, manifest.progress(a.id))
    }

    @Test
    fun aManifestKeptBeforePausingReadsWithNoListPaused() {
        val manifest = JsonFormat.decodeFromString(DownloadManifest.serializer(), """{"tracks":{},"collections":[]}""")
        assertTrue(manifest.pausedLists.isEmpty())
    }
}

class SoundCloudTest {
    @Test
    fun plainMp3ComesFirstAndPreviewsNever() {
        fun transcoding(protocol: String, mime: String, snipped: Boolean = false) =
            JSONObject().put("url", "https://api/$protocol/$mime").put("snipped", snipped).put("format", JSONObject().put("protocol", protocol).put("mime_type", mime))
        val chosen = SoundCloudParsing.preferredTranscodings(listOf(
            transcoding("hls", "audio/mpeg"), transcoding("progressive", "audio/mpeg", snipped = true), transcoding("hls", "audio/mp4"),
            transcoding("ctr-encrypted-hls", "audio/mpeg"), transcoding("progressive", "audio/mpeg"), transcoding("hls", "audio/ogg; codecs=\"opus\""),
        ))
        assertEquals(listOf("https://api/progressive/audio/mpeg", "https://api/hls/audio/mp4", "https://api/hls/audio/mpeg"), chosen.map { it.getString("url") })
    }

    @Test
    fun picturesAreAskedLarge() {
        assertEquals("https://i1.sndcdn.com/a-t500x500.jpg", SoundCloudParsing.largestImage("https://i1.sndcdn.com/a-large.jpg"))
        assertNull(SoundCloudParsing.largestImage("http://insecure/a-large.jpg"))
    }

    @Test
    fun theClientIdIsFoundInScripts() {
        assertEquals("a".repeat(32), SoundCloudParsing.clientID("x={client_id:\"${"a".repeat(32)}\",y:1}"))
    }
}

class NewMusicTest {
    @Test
    fun newReleasesComeFromTheListenersArtists() {
        fun release(id: String, subtitle: String) = Music(id, id, subtitle, MusicKind.album)
        val own = listOf(ArtistReleases("Me", 3.0, listOf(release("new", "Single • 2026"), release("old", "Album • 2019"))))
        val everyone = listOf(release("theirs", "Single • Stranger • 2026"), release("mine", "Single • Me • 2026"))
        val shelves = NewMusicPicks.shelves(own, emptyList(), everyone, 2026)
        assertEquals(listOf("New from Your Artists", "New for Your Taste"), shelves.map { it.title })
        assertEquals(listOf("new"), shelves[0].items.map { it.id })
        assertEquals(listOf("mine"), shelves[1].items.map { it.id })
        assertEquals(listOf("a", "b", "c"), NewMusicPicks.credits("Single • A, B & C • 2025"))
    }

    @Test
    fun tasteWeighsPlaysAboveKeptSongs() {
        val taste = NewMusicPicks.taste(emptyList(), listOf(track("1", artist = "Kept"), track("2", artist = "Kept"), track("3", artist = "Once")))
        assertEquals("Kept", taste.first().name)
        assertNotNull(taste.firstOrNull { it.name == "Once" })
    }
}

class UpdateRulesTest {
    private val sha = "4C7481216EE599A24804F8F7A33BB63AE7001A8BCB432A3EFA4A6CE4E354B849"
    private val notes = """
        ### What's new in 2.1.0
        - Unify updates itself on **Android** too.

        ---
        SHA-256 of `Unify-2.1.0.dmg`: `${"0".repeat(64)}`
        SHA-256 of `Unify-2.1.0.apk`: `$sha`
    """.trimIndent()

    private fun json(tag: String = "v2.1.0", draft: Boolean = false, prerelease: Boolean = false, assets: List<String> = listOf("Unify-2.1.0.dmg", "Unify-2.1.0.apk")) =
        JSONObject().put("tag_name", tag).put("draft", draft).put("prerelease", prerelease).put("body", notes)
            .put("assets", org.json.JSONArray(assets.map { JSONObject().put("name", it).put("browser_download_url", "https://github.com/arturschwarz/unify/releases/download/$tag/$it") }))

    @Test
    fun versionsCompareNumberByNumber() {
        assertTrue(UpdateRules.isNewer("1.10.0", "1.9.2"))
        assertTrue(UpdateRules.isNewer("v2.0.1", "2.0.0"))
        assertTrue(UpdateRules.isNewer("2.1", "2.0.9"))
        assertFalse(UpdateRules.isNewer("2.0.0", "2.0"))
        assertFalse(UpdateRules.isNewer("1.9.9", "2.0.0"))
    }

    @Test
    fun theReleaseGivesItsApkAndItsChecksum() {
        val release = UpdateRules.release(json())!!
        assertEquals("2.1.0", release.version)
        assertEquals("Unify-2.1.0.apk", release.apkName)
        assertTrue(release.apkURL.endsWith("/v2.1.0/Unify-2.1.0.apk"))
        assertEquals(sha.lowercase(), release.sha256)
        assertEquals("- Unify updates itself on **Android** too.", UpdateRules.whatsNew(release.notes, "2.1.0"))
    }

    @Test
    fun anUpdateNotInstalledYetIsStillReadyAtTheNextLaunch() {
        val apk = java.io.File.createTempFile("unify", ".apk").apply { writeText("the update") }
        try {
            val release = UpdateRules.release(json())!!.copy(sha256 = UpdateRules.sha256(apk.inputStream()))
            val text = JsonFormat.encodeToString(UnifyRelease.serializer(), release)
            assertEquals(release, JsonFormat.decodeFromString(UnifyRelease.serializer(), text))
            assertTrue(UpdateRules.isKept(release, apk, "2.0.0"))
            assertFalse("installed by now", UpdateRules.isKept(release, apk, "2.1.0"))
            apk.writeText("the upd")
            assertFalse("not whole", UpdateRules.isKept(release, apk, "2.0.0"))
            apk.delete()
            assertFalse("gone", UpdateRules.isKept(release, apk, "2.0.0"))
        } finally {
            apk.delete()
        }
    }

    @Test
    fun draftsPreReleasesAndReleasesWithoutAnApkAreNoUpdate() {
        assertNull(UpdateRules.release(json(draft = true)))
        assertNull(UpdateRules.release(json(prerelease = true)))
        assertNull(UpdateRules.release(json(assets = listOf("Unify-2.1.0.dmg"))))
    }

    @Test
    fun anApkTheNotesDoNotNameHasNoChecksum() {
        assertNull(UpdateRules.sha256(notes, "Unify-2.0.0.apk"))
        assertNull(UpdateRules.whatsNew(notes, "2.0.0"))
    }
}
