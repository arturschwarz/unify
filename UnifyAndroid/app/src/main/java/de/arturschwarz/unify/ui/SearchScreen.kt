package de.arturschwarz.unify.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.app.Page
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicSource
import kotlinx.coroutines.delay

/** Where a search looks: every source, or one of them. */
enum class SearchScope(val label: String, val sources: Set<MusicSource>) {
    all("All", setOf(MusicSource.file, MusicSource.spotify, MusicSource.youtubeMusic, MusicSource.soundCloud)),
    spotify("Spotify", setOf(MusicSource.spotify)),
    youtube("YouTube", setOf(MusicSource.youtubeMusic)),
    soundCloud("SoundCloud", setOf(MusicSource.soundCloud)),
    files("Files", setOf(MusicSource.file)),
}

private data class Outcome(val query: String, val tracks: List<Music>, val artists: List<Music>, val errors: List<String>) {
    val isEmpty: Boolean get() = tracks.isEmpty() && artists.isEmpty()
}

/**
 * Searches the files on this phone and the chosen services as the query is typed. It opens from the
 * search button in Home's header, with the field ready for typing while it is empty.
 */
@Composable
fun SearchScreen(onBack: () -> Unit) {
    val model = AppModel
    val palette = Theme.palette
    var scope by rememberSaveable { mutableStateOf(SearchScope.all) }
    var outcome by remember { mutableStateOf<Outcome?>(null) }
    var searching by remember { mutableStateOf(false) }
    var handledSubmissions by remember { mutableIntStateOf(model.searchSubmissions) }
    var searchedScope by remember { mutableStateOf(scope) }
    val spotifyUnavailable = scope == SearchScope.spotify && model.spotifyUser == null
    val text = model.searchQuery.trim()

    // Changing any part starts a new search and cancels the one under way.
    LaunchedEffect(text, scope, model.searchSubmissions) {
        if (text.isEmpty() || spotifyUnavailable) {
            outcome = null
            searching = false
            return@LaunchedEffect
        }
        // Typing waits for a pause; Search on the keyboard or a new scope searches at once.
        val typed = model.searchSubmissions == handledSubmissions && scope == searchedScope
        if (typed) delay(400)
        handledSubmissions = model.searchSubmissions
        searchedScope = scope
        searching = true
        val found = model.search(text, scope.sources)
        outcome = Outcome(text, interleave(found.tracks), found.artists, found.errors)
        searching = false
    }

    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { if (model.searchQuery.isEmpty()) runCatching { focus.requestFocus() } }

    Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.statusBars)) {
        // A Material 3 search bar: a full pill on the highest container, the way back at its start.
        TextField(
            value = model.searchQuery, onValueChange = { model.searchQuery = it },
            placeholder = { Text("Songs, artists or albums") },
            leadingIcon = { IconButton(onClick = onBack) { Icon(Symbols.ArrowBack, "Back") } },
            trailingIcon = {
                if (model.searchQuery.isNotEmpty()) IconButton(onClick = { model.searchQuery = "" }) { Icon(Symbols.Close, "Clear") }
                else Icon(Symbols.Search, null)
            },
            singleLine = true, shape = CircleShape,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { model.searchSubmissions++ }),
            colors = TextFieldDefaults.colors(
                focusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh, unfocusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent, disabledIndicatorColor = Color.Transparent),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).height(56.dp).focusRequester(focus),
        )
        LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            items(SearchScope.entries) { option ->
                FilterChip(selected = scope == option, onClick = { scope = option }, label = { Text(option.label) },
                    leadingIcon = if (scope == option) { { Icon(Symbols.Check, null, Modifier.size(FilterChipDefaults.IconSize)) } } else null)
            }
        }
        Box(Modifier.fillMaxSize()) {
            val current = outcome
            when {
                spotifyUnavailable -> EmptyState(Symbols.ManageAccounts, "Spotify Is Not Connected",
                    "Sign in to Spotify to search its catalogue. Its tracks play through their YouTube Music match.") {
                    TextButton(onClick = { model.open(Page.Accounts) }) { Text("Sign In", color = palette.ink) }
                }
                current != null && !current.isEmpty -> {
                    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = bottomSpace())) {
                        items(current.errors) { error ->
                            Row(Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) {
                                Icon(Symbols.Warning, null, tint = palette.secondary)
                                Text(error, style = MaterialTheme.typography.bodySmall, color = palette.secondary, modifier = Modifier.padding(start = 8.dp))
                            }
                        }
                        if (current.artists.isNotEmpty()) {
                            // The artists found, whose pages open from here.
                            item(key = "artists") { Shelf("Artists", current.artists, size = 104.dp) }
                            if (current.tracks.isNotEmpty()) item(key = "songs") {
                                Text("Songs", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold,
                                    modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 4.dp))
                            }
                        }
                        itemsIndexed(current.tracks, key = { index, music -> "$index:${music.id}" }) { index, music ->
                            SwipeableTrack(music) { TrackRow(music, onClick = { de.arturschwarz.unify.playback.Player.play(current.tracks, index) }) }
                        }
                    }
                    if (searching) LinearProgressIndicator(Modifier.fillMaxWidth())
                }
                searching -> Column(Modifier.fillMaxWidth().padding(top = 48.dp), horizontalAlignment = androidx.compose.ui.Alignment.CenterHorizontally) {
                    CircularProgressIndicator()
                    Text("Searching…", color = palette.secondary, modifier = Modifier.padding(top = 8.dp))
                }
                current != null && current.errors.isNotEmpty() -> EmptyState(Symbols.Warning, "Search Failed", current.errors.joinToString("\n")) {
                    Button(onClick = { model.searchSubmissions++ }) {
                        Text("Try Again")
                    }
                }
                current != null -> EmptyState(Symbols.SearchOff, "No Results for “${current.query}”", "Check the spelling or try a new search.")
                else -> EmptyState(Symbols.Search, "Search Your Music",
                    if (model.spotifyUser == null) "Find songs in your files, on YouTube Music and on SoundCloud. Sign in to Spotify to search it too."
                    else "Find songs in your files, on Spotify, YouTube Music and SoundCloud. Spotify tracks play through their YouTube Music match.")
            }
        }
    }
}

/** Songs on this phone first; then the services' results alternate, so each one's best matches come first. */
private fun interleave(tracks: List<Music>): List<Music> {
    val groups = listOf(MusicSource.youtubeMusic, MusicSource.spotify, MusicSource.soundCloud).map { source -> tracks.filter { it.source == source } }
    val merged = tracks.filter { it.isLocalFile }.toMutableList()
    for (rank in 0 until (groups.maxOfOrNull { it.size } ?: 0)) for (group in groups) group.getOrNull(rank)?.let(merged::add)
    return merged
}
