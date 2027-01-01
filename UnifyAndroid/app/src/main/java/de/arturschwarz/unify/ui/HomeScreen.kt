package de.arturschwarz.unify.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.Scaffold
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.app.HomePicks
import de.arturschwarz.unify.app.Page
import de.arturschwarz.unify.app.Updater
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import kotlinx.coroutines.launch

/** The start page: lists to get back to, what was played most, new releases and suggestions. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen() {
    val model = AppModel
    val palette = Theme.palette
    val scope = rememberCoroutineScope()
    var refreshing by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { model.home.refresh() }
    // The header stays at the top while the page scrolls under it, as the Library's does.
    Scaffold(
        contentWindowInsets = PageInsets,
        topBar = {
            TopAppBar(
                title = { Text("Home", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold) },
                actions = {
                    IconButton(onClick = { model.open(Page.Search) }) { Icon(Symbols.Search, "Search") }
                    IconButton(onClick = { model.open(Page.Settings) }) { AccountAvatar(30.dp, showsUpdate = true) }
                },
            )
        },
    ) { padding ->
        PullToRefreshBox(isRefreshing = refreshing, onRefresh = {
            scope.launch {
                refreshing = true
                Updater.checkSoon()
                model.home.refresh(force = true)
                refreshing = false
            }
        }, modifier = Modifier.padding(padding).fillMaxSize()) {
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = bottomSpace())) {
                if (!model.hasAccount) item { Box(Modifier.padding(top = 4.dp)) { ConnectCard() } }
                item { Shortcuts() }
                item { Shelf("Recently Played", model.history.recentTracks(18)) }
                item { Shelf("Made for You", model.spotifyPlaylists.filter(HomePicks::isSpotifyMix)) }
                item {
                    Shelf("Your Top Artists", model.history.topArtists(18).map { artist ->
                        Music(id = "history:artist:${artist.id}", title = artist.name, subtitle = if (artist.plays == 1) "1 play" else "${artist.plays} plays",
                            kind = MusicKind.artist, imageURL = artist.imageURL)
                    })
                }
                item { Shelf("Your Most Played Playlists", model.history.topPlaylists(18).filter(model::canOpen)) }
                item {
                    val repeated = model.history.topTracks(18, System.currentTimeMillis() - 30L * 86_400_000, 2)
                    if (repeated.size >= 3) Shelf("On Repeat", repeated)
                }
                if (model.home.releases.isNotEmpty()) {
                    item { SectionTitle(if (model.home.releasesArePersonal) "New Music for You" else "New Music") }
                    for (shelf in model.home.releases) item(key = "release." + shelf.id) { Shelf(shelf.title, shelf.items) }
                }
                if (model.home.suggestions.isNotEmpty()) {
                    item { SectionTitle(if (model.youtubeAccount == null) "Suggestions" else "Suggested for You") }
                    for (shelf in model.home.suggestions) item(key = "suggestion." + shelf.id) { Shelf(shelf.title, shelf.items) }
                }
                item {
                    val error = model.home.error
                    if (model.home.loading && model.home.suggestions.isEmpty() && model.home.releases.isEmpty()) {
                        Column(Modifier.fillMaxWidth().padding(top = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                            CircularProgressIndicator(color = palette.ink)
                            Text("Loading suggestions…", color = palette.secondary, modifier = Modifier.padding(top = 8.dp))
                        }
                    } else if (error != null) {
                        Column(Modifier.padding(horizontal = 16.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Icon(Symbols.Warning, null, tint = palette.secondary)
                                Text(error, color = palette.secondary, modifier = Modifier.padding(start = 8.dp))
                            }
                            TextButton(onClick = { scope.launch { model.home.refresh(force = true) } }) { Text("Try Again", color = palette.ink) }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SectionTitle(title: String) {
    Text(title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 28.dp))
}

@Composable
private fun ConnectCard() {
    val palette = Theme.palette
    Column(Modifier.padding(horizontal = 16.dp).fillMaxWidth().clip(MaterialTheme.shapes.large).background(palette.card).padding(16.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Symbols.PersonAdd, null, tint = palette.ink)
            Text("Bring your library along", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold, modifier = Modifier.padding(start = 8.dp))
        }
        Text("Sign in to Spotify, YouTube Music or SoundCloud to see your playlists and likes here.", color = palette.secondary,
            modifier = Modifier.padding(vertical = 8.dp))
        Button(onClick = { AppModel.open(Page.Accounts) }) { Text("Sign In") }
    }
}

/** Jump back in: the likes and the playlists played lately, two to a row. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Shortcuts() {
    val pages = AppModel.shortcutPages()
    if (pages.isEmpty()) return
    val palette = Theme.palette
    Column(Modifier.padding(start = 16.dp, end = 16.dp, top = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (row in pages.chunked(2)) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (page in row) {
                    var menuShown by remember { mutableStateOf(false) }
                    Box(Modifier.weight(1f)) {
                        Row(
                            Modifier.fillMaxWidth().clip(MaterialTheme.shapes.small).background(palette.card)
                                .combinedClickable(onClick = { AppModel.open(page) }, onLongClick = { menuShown = true }),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            PageArt(page, 52.dp)
                            Text(AppModel.title(page), style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold, maxLines = 2,
                                overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(horizontal = 10.dp))
                            if (AppModel.startingPlayback == page) CircularProgressIndicator(Modifier.padding(end = 8.dp).size(16.dp), strokeWidth = 2.dp)
                        }
                        DropdownMenu(menuShown, { menuShown = false }) {
                            DropdownMenuItem(text = { Text("Play") }, leadingIcon = { Icon(Symbols.PlayArrow, null) }, onClick = {
                                menuShown = false
                                AppModel.play(page)
                            })
                            DropdownMenuItem(text = { Text("Shuffle") }, leadingIcon = { Icon(Symbols.Shuffle, null) }, onClick = {
                                menuShown = false
                                AppModel.play(page, shuffled = true)
                            })
                        }
                    }
                }
                if (row.size == 1) Spacer(Modifier.weight(1f))
            }
        }
    }
}
