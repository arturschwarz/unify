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
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.app.MusicSearch
import de.arturschwarz.unify.app.Page
import de.arturschwarz.unify.app.SearchScope

/**
 * Searches the files on this phone and the chosen services as the query is typed. It opens from the
 * search button in Home's header, with the field ready for typing while it is empty.
 */
@Composable
fun SearchScreen(onBack: () -> Unit) {
    val model = AppModel
    val palette = Theme.palette
    val search = model.musicSearch
    val spotifyUnavailable = search.scope == SearchScope.spotify && model.spotifyUser == null
    val request = MusicSearch.Request(model.searchQuery.trim(), search.scope, model.searchSubmissions, model.spotifyUser != null)
    LaunchedEffect(request) { search.run(request, find = model::search) }

    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { if (model.searchQuery.isEmpty()) runCatching { focus.requestFocus() } }

    Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.statusBars)) {
        // A Material 3 search bar: a full pill on the highest container, the way back at its start.
        TextField(
            value = model.searchQuery, onValueChange = { model.searchQuery = it },
            placeholder = { Text("Songs, artists or playlists") },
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
                FilterChip(selected = search.scope == option, onClick = { search.scope = option }, label = { Text(option.label) },
                    leadingIcon = if (search.scope == option) { { Icon(Symbols.Check, null, Modifier.size(FilterChipDefaults.IconSize)) } } else null)
            }
        }
        Box(Modifier.fillMaxSize()) {
            val found = search.outcome
            val current = found?.results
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
                        }
                        if (current.playlists.isNotEmpty()) item(key = "playlists") { Shelf("Playlists", current.playlists, size = 128.dp) }
                        if (current.tracks.isNotEmpty() && (current.artists.isNotEmpty() || current.playlists.isNotEmpty())) item(key = "songs") {
                            Text("Songs", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold,
                                modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 4.dp))
                        }
                        itemsIndexed(current.tracks, key = { index, music -> "$index:${music.id}" }) { index, music ->
                            SwipeableTrack(music) { TrackRow(music, onClick = { de.arturschwarz.unify.playback.Player.play(current.tracks, index) }) }
                        }
                    }
                    if (search.searching) LinearProgressIndicator(Modifier.fillMaxWidth())
                }
                search.searching -> Column(Modifier.fillMaxWidth().padding(top = 48.dp), horizontalAlignment = androidx.compose.ui.Alignment.CenterHorizontally) {
                    CircularProgressIndicator()
                    Text("Searching…", color = palette.secondary, modifier = Modifier.padding(top = 8.dp))
                }
                current != null && current.errors.isNotEmpty() -> EmptyState(Symbols.Warning, "Search Failed", current.errors.joinToString("\n")) {
                    Button(onClick = { model.searchSubmissions++ }) {
                        Text("Try Again")
                    }
                }
                found != null -> EmptyState(Symbols.SearchOff, "No Results for “${found.query}”", "Check the spelling or try a new search.")
                else -> EmptyState(Symbols.Search, "Search Your Music",
                    if (model.spotifyUser == null) "Find songs in your files, on YouTube Music and on SoundCloud. Sign in to Spotify to search it too."
                    else "Find songs in your files, on Spotify, YouTube Music and SoundCloud. Spotify tracks play through their YouTube Music match.")
            }
        }
    }
}
