package de.arturschwarz.unify.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.app.Page
import de.arturschwarz.unify.app.PlaylistAddition
import de.arturschwarz.unify.core.LocalFileIDs
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicSource
import de.arturschwarz.unify.core.TrackColumn
import de.arturschwarz.unify.core.TrackList
import de.arturschwarz.unify.core.TrackOrder
import de.arturschwarz.unify.core.TrackSearch
import de.arturschwarz.unify.core.formatSongCount
import de.arturschwarz.unify.core.playlistCover
import de.arturschwarz.unify.playback.Player
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/**
 * A playlist, a list of likes or a folder of audio files: its cover and buttons, then its songs in the
 * chosen order. A tap on a song plays the list from there.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CollectionScreen(page: Page, onBack: () -> Unit) {
    val model = AppModel
    val palette = Theme.palette
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var loaded by remember { mutableStateOf(TrackList()) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var query by rememberSaveable { mutableStateOf("") }
    var searching by rememberSaveable { mutableStateOf(false) }
    var menuShown by remember { mutableStateOf(false) }
    var refreshing by remember { mutableStateOf(false) }
    val local = (page as? Page.Playlist)?.playlist?.takeIf { it.source == MusicSource.local }
    val folder = (page as? Page.LocalFolder)?.id
    /** A folder added to Unify (not Added Files): its songs are what is in it on disk. */
    val diskFolder = folder?.takeIf { it != LocalFileIDs.ADDED_FILES }

    suspend fun load(reload: Boolean) {
        if (!reload) model.cachedList(page)?.let {
            loaded = it
            error = null
            return
        }
        loading = true
        error = null
        try {
            loaded = model.trackList(page, reload)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            error = failure.message
        } finally {
            loading = false
        }
    }

    LaunchedEffect(page) {
        // An added folder is searched again each time its page opens.
        if (diskFolder != null) {
            loading = true
            model.rescanLocalFolder(diskFolder)
            loading = false
        }
        load(false)
    }
    // A playlist deleted (here or in the Library) leaves its page.
    if (local != null && model.local.playlist(local.id) == null) LaunchedEffect(Unit) { onBack() }

    val list = model.cachedList(page) ?: loaded
    val order = model.order(page)
    val ordered = list.ordered(order)
    val places = TrackSearch.places(ordered, query)
    val tracks = places.map { ordered[it] }
    val filtering = places.size != ordered.size || query.isNotBlank()
    val playContext = model.context(page)

    Scaffold(
        contentWindowInsets = PageInsets,
        topBar = {
            TopAppBar(
                title = {
                    if (searching) {
                        TextField(query, { query = it }, placeholder = { Text("Search in List") }, singleLine = true,
                            colors = TextFieldDefaults.colors(focusedContainerColor = Color.Transparent, unfocusedContainerColor = Color.Transparent),
                            modifier = Modifier.fillMaxWidth())
                    } else {
                        Text(model.title(page), maxLines = 1, style = MaterialTheme.typography.titleMedium)
                    }
                },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Symbols.ArrowBack, "Back") } },
                actions = {
                    IconButton(onClick = {
                        searching = !searching
                        if (!searching) query = ""
                    }) { Icon(if (searching) Symbols.Close else Symbols.Search, if (searching) "Close Search" else "Search in List") }
                    Box {
                        IconButton(onClick = { menuShown = true }) { Icon(Symbols.MoreVert, "More") }
                        DropdownMenu(menuShown, { menuShown = false }) {
                            val orders = TrackOrder.listOrders + TrackColumn.entries.map { TrackOrder.Column(it, true) }
                            for (option in orders) {
                                val label = if (option is TrackOrder.Column) "${option.column.label} (A to Z)" else option.label
                                DropdownMenuItem(text = { Text(label) }, trailingIcon = { if (option == order) Icon(Symbols.Check, null) },
                                    onClick = { menuShown = false; model.setOrder(option, page) })
                            }
                            if (local != null) {
                                HorizontalDivider()
                                DropdownMenuItem(text = { Text("Rename…") }, leadingIcon = { Icon(Symbols.Edit, null) },
                                    onClick = { menuShown = false; model.playlistToRename = model.local.playlist(local.id)?.music ?: local })
                                DropdownMenuItem(text = { Text("Export as CSV…") }, leadingIcon = { Icon(Symbols.IosShare, null) },
                                    onClick = { menuShown = false; exportPlaylist(context, local.id) })
                                DropdownMenuItem(text = { Text("Delete Playlist…", color = MaterialTheme.colorScheme.error) },
                                    leadingIcon = { Icon(Symbols.Delete, null) }, onClick = { menuShown = false; model.playlistToRemove = local })
                            } else if (diskFolder != null) {
                                HorizontalDivider()
                                DropdownMenuItem(text = { Text("Remove Folder…", color = MaterialTheme.colorScheme.error) },
                                    leadingIcon = { Icon(Symbols.Delete, null) }, onClick = { menuShown = false; model.localFolderToRemove = model.context(page) })
                            }
                        }
                    }
                },
            )
        },
    ) { padding ->
        PullToRefreshBox(isRefreshing = refreshing, onRefresh = {
            scope.launch {
                refreshing = true
                when {
                    diskFolder != null -> model.rescanLocalFolder(diskFolder)
                    folder == null && local == null -> load(true)
                }
                refreshing = false
            }
        }, modifier = Modifier.padding(padding).fillMaxSize()) {
            LazyColumn(Modifier.fillMaxSize(), contentPadding = androidx.compose.foundation.layout.PaddingValues(bottom = bottomSpace())) {
                item {
                    Header(page, list, if (filtering) "${tracks.size} of ${formatSongCount(ordered.size)}" else formatSongCount(ordered.size),
                        loading && list.tracks.isEmpty(), tracks, playContext)
                }
                error?.let { item { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(16.dp)) } }
                if (folder != null && ordered.isEmpty() && !loading) {
                    item {
                        EmptyState(if (diskFolder != null) Symbols.Folder else Symbols.MusicNote,
                            if (diskFolder != null) "No Audio Files" else "No Added Files",
                            if (diskFolder != null) "This folder holds no songs that can play on this phone."
                            else "Add songs or folders in the Library: they play without a connection.")
                    }
                } else if (filtering && tracks.isEmpty()) {
                    item { EmptyState(Symbols.SearchOff, "No Results", "No songs in this list match “${query.trim()}”.") }
                }
                itemsIndexed(tracks, key = { index, music -> "$index:${music.id}" }) { index, music ->
                    SwipeableTrack(music) {
                        TrackRow(music, onClick = { Player.play(tracks, index, playContext) }) { close ->
                            if (local != null) {
                                DropdownMenuItem(text = { Text("Remove from Playlist", color = MaterialTheme.colorScheme.error) },
                                    leadingIcon = { Icon(Symbols.RemoveCircle, null) },
                                    onClick = { close(); model.removeRows(setOf(places[index]), local.id) })
                            } else if (folder != null && music.isLocalFile) {
                                DropdownMenuItem(text = { Text("Remove from Unify…", color = MaterialTheme.colorScheme.error) },
                                    leadingIcon = { Icon(Symbols.Delete, null) }, onClick = { close(); model.localFilesToRemove = listOf(music) })
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun Header(page: Page, list: TrackList, count: String, loading: Boolean, tracks: List<Music>, context: Music?) {
    val model = AppModel
    val palette = Theme.palette
    Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 12.dp), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.shadow(16.dp, RoundedCornerShape(12.dp))) {
            SourceBadge(context?.source, 220.dp) { PageArt(page, 220.dp, playlistCover(list.tracks)) }
        }
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(model.title(page), style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
            val subtitle = model.subtitle(page)
            if (subtitle.isNotEmpty()) Text(subtitle, color = palette.secondary, style = MaterialTheme.typography.bodyMedium)
            Text(if (loading) "Loading…" else count, color = palette.secondary, style = MaterialTheme.typography.bodySmall)
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(18.dp)) {
            if (model.canDownload(page)) DownloadButton(page) else Spacer(Modifier.size(48.dp))
            Spacer(Modifier.weight(1f))
            CircleIconButton(Symbols.Shuffle, "Shuffle", enabled = tracks.isNotEmpty()) { Player.play(tracks, 0, context, shuffled = true) }
            AccentCircleButton(Symbols.PlayArrow, "Play", enabled = tracks.isNotEmpty()) { Player.play(tracks, 0, context) }
        }
    }
}

/** A swipe to the right adds the song to the queue; one to the left likes it, or adds it to a playlist. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SwipeableTrack(music: Music, content: @Composable () -> Unit) {
    val palette = Theme.palette
    val likes = AppModel.canLike(music)
    val state = rememberSwipeToDismissBoxState(confirmValueChange = { value ->
        when (value) {
            SwipeToDismissBoxValue.StartToEnd -> Player.addToQueue(listOf(music))
            SwipeToDismissBoxValue.EndToStart -> if (likes) AppModel.toggleLike(music) else AppModel.addingToPlaylist = PlaylistAddition(listOf(music))
            SwipeToDismissBoxValue.Settled -> {}
        }
        false
    }, positionalThreshold = { it * 0.3f })
    SwipeToDismissBox(state, backgroundContent = {
        val toQueue = state.dismissDirection == SwipeToDismissBoxValue.StartToEnd
        Box(Modifier.fillMaxSize().background(if (toQueue) palette.accentDeep else if (likes) Color(0xFFE91E63) else Color(0xFF5C6BC0))
            .padding(horizontal = 24.dp), contentAlignment = if (toQueue) Alignment.CenterStart else Alignment.CenterEnd) {
            Icon(if (toQueue) Symbols.QueueMusic else if (likes) Symbols.Favorite else Symbols.PlaylistAdd,
                null, tint = if (toQueue) palette.onAccentDeep else Color.White)
        }
    }) {
        Box(Modifier.background(palette.background).clip(RoundedCornerShape(0.dp))) { content() }
    }
}
