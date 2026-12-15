package de.arturschwarz.unify.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.app.ArtistRef
import de.arturschwarz.unify.app.Page
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.playback.Player
import de.arturschwarz.unify.spotify.SpotifyArtistPage
import de.arturschwarz.unify.spotify.SpotifyCatalog
import java.text.NumberFormat

/**
 * An artist's page: from Spotify where it knows them (picture, monthly listeners, popular songs and
 * releases), then the songs heard by them. Without Spotify, the songs heard by them alone.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ArtistScreen(artist: ArtistRef, onBack: () -> Unit) {
    val model = AppModel
    val palette = Theme.palette
    var page by remember { mutableStateOf<SpotifyArtistPage?>(null) }
    var loading by remember { mutableStateOf(true) }
    var showsAllPopular by remember { mutableStateOf(false) }
    val played = model.history.tracks(artist.name)

    LaunchedEffect(artist) {
        try {
            if (model.spotifyUser != null) {
                val uri = artist.spotifyID ?: SpotifyCatalog.artistURI(artist.name, artist.track)
                if (uri != null) page = SpotifyCatalog.artistPage(uri)
            }
        } catch (error: Exception) {
            // The songs heard by them still show.
        } finally {
            loading = false
        }
    }

    Scaffold(
        contentWindowInsets = PageInsets,
        topBar = {
            TopAppBar(
                title = { Text(page?.artist?.title ?: artist.name, maxLines = 1) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Symbols.ArrowBack, "Back") } },
                actions = {
                    IconButton(onClick = {
                        model.searchQuery = artist.name
                        model.open(Page.Search)
                    }) { Icon(Symbols.Search, "Find More") }
                },
            )
        },
    ) { padding ->
        Box(Modifier.padding(padding).fillMaxSize()) {
            LazyColumn(Modifier.fillMaxSize(), contentPadding = androidx.compose.foundation.layout.PaddingValues(bottom = bottomSpace())) {
                item {
                    val current = page
                    val songs = current?.popular?.ifEmpty { played } ?: played
                    Column(Modifier.fillMaxWidth().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Box(Modifier.shadow(16.dp, CircleShape)) { Artwork(current?.artist?.imageURL ?: played.firstOrNull()?.imageURL, 180.dp, radius = 90.dp) }
                        Text(current?.artist?.title ?: artist.name, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold,
                            textAlign = TextAlign.Center)
                        current?.monthlyListeners?.let {
                            Text("${NumberFormat.getIntegerInstance().format(it)} monthly listeners", color = palette.secondary)
                        }
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                            Spacer(Modifier.weight(1f))
                            CircleIconButton(Symbols.Shuffle, "Shuffle", enabled = songs.isNotEmpty()) { Player.play(songs, 0, shuffled = true) }
                            AccentCircleButton(Symbols.PlayArrow, "Play", enabled = songs.isNotEmpty()) { Player.play(songs, 0) }
                        }
                    }
                }
                page?.let { current ->
                    if (current.popular.isNotEmpty()) {
                        item { SectionHeader("Popular") }
                        songs(current.popular, if (showsAllPopular) current.popular.size else 5)
                        if (current.popular.size > 5) item {
                            TextButton(onClick = { showsAllPopular = !showsAllPopular }, modifier = Modifier.padding(horizontal = 8.dp)) {
                                Text(if (showsAllPopular) "Show Less" else "Show More")
                            }
                        }
                    }
                    item { Shelf("Popular Releases", current.popularReleases) }
                    item { Shelf("Albums", current.albums) }
                    item { Shelf("Singles and EPs", current.singles) }
                }
                if (played.isNotEmpty()) {
                    item { SectionHeader("Songs You’ve Played") }
                    songs(played, played.size)
                }
                if (page == null && played.isEmpty() && !loading) {
                    item { EmptyState(Symbols.Artist, "No Songs Yet", "Songs you play by ${artist.name} show up here.") }
                }
            }
            if (loading && page == null && model.spotifyUser != null) CircularProgressIndicator(Modifier.align(Alignment.Center))
        }
    }
}

@Composable
private fun SectionHeader(title: String) {
    Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, modifier = Modifier.padding(start = 16.dp, top = 12.dp, bottom = 4.dp))
}

private fun androidx.compose.foundation.lazy.LazyListScope.songs(list: List<Music>, shown: Int) {
    itemsIndexed(list.take(shown), key = { index, music -> "song.$index.${music.id}" }) { index, music ->
        SwipeableTrack(music) { TrackRow(music, onClick = { Player.play(list, index) }) }
    }
}
