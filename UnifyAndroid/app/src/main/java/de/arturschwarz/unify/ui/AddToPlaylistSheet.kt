package de.arturschwarz.unify.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.app.Page
import de.arturschwarz.unify.app.PlaylistAddition
import de.arturschwarz.unify.core.DEVICE_NAME
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicSource
import de.arturschwarz.unify.core.formatSongCount
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Chooses the playlist that songs go to, or makes a new one on this phone with them. Songs of one
 * service can also go to the listener's own playlists there: Spotify, YouTube Music or SoundCloud.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AddToPlaylistSheet(addition: PlaylistAddition, onClose: () -> Unit) {
    val model = AppModel
    val palette = Theme.palette
    val scope = rememberCoroutineScope()
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = false)
    val tracks = addition.tracks
    var addedTo by remember { mutableStateOf<String?>(null) }
    var sending by remember { mutableStateOf<String?>(null) }
    var failure by remember { mutableStateOf<String?>(null) }
    var creating by remember { mutableStateOf(false) }
    var newName by remember { mutableStateOf("") }
    var youtubeChoices by remember { mutableStateOf<List<Pair<Music, Boolean>>?>(null) }
    var youtubeError by remember { mutableStateOf<String?>(null) }
    /** The service whose playlists can take the songs: the one they all come from, when it is signed in. */
    val service = when {
        model.canAddToSpotify(tracks) -> MusicSource.spotify
        model.canAddToYouTube(tracks) -> MusicSource.youtubeMusic
        model.canAddToSoundCloud(tracks) -> MusicSource.soundCloud
        else -> null
    }
    LaunchedEffect(service) {
        if (service == MusicSource.youtubeMusic) {
            try {
                youtubeChoices = model.youtubePlaylistChoices(tracks)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                youtubeError = error.message
            }
        }
    }

    /** Ticks the playlist, then closes the sheet. */
    fun finish(id: String) {
        addedTo = id
        scope.launch {
            delay(600)
            onClose()
        }
    }

    fun send(playlist: Music, add: suspend (List<Music>, Music) -> Unit) {
        if (sending != null) return
        sending = playlist.id
        failure = null
        scope.launch {
            try {
                add(tracks, playlist)
                finish(playlist.id)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                failure = error.message
            } finally {
                sending = null
            }
        }
    }

    val subject = if (tracks.size == 1) listOf(tracks[0].title, tracks[0].subtitle).filter { it.isNotEmpty() }.joinToString(" · ") else formatSongCount(tracks.size)
    ModalBottomSheet(onDismissRequest = onClose, sheetState = sheet) {
        LazyColumn(Modifier.fillMaxWidth().padding(bottom = 24.dp)) {
            item {
                Column(Modifier.padding(horizontal = 20.dp)) {
                    Text("Add to Playlist", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                    Text(subject, color = palette.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    failure?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(top = 6.dp)) }
                }
            }
            if (service != null) item { SheetTitle("On This Phone") }
            item {
                if (creating) {
                    Row(Modifier.padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        OutlinedTextField(newName, { newName = it }, label = { Text("Playlist Name") }, singleLine = true, modifier = Modifier.weight(1f))
                        TextButton(onClick = {
                            val playlist = model.createLocalPlaylist(newName, tracks, opening = false)
                            finish(playlist.id)
                        }) { Text("Create", color = palette.ink) }
                    }
                } else {
                    ChoiceRow(null, "New Playlist…", null, icon = { Icon(Symbols.Add, null, tint = palette.ink) }) { creating = true }
                }
            }
            if (model.local.all.isEmpty()) item { Note("No playlists on this $DEVICE_NAME yet.") }
            items(model.local.all, key = { it.id }) { playlist ->
                val alreadyIn = tracks.all(playlist::contains)
                ChoiceRow(playlist.music, playlist.name, if (alreadyIn && addedTo != playlist.id) "Already added" else formatSongCount(playlist.tracks.size),
                    done = addedTo == playlist.id, enabled = !alreadyIn || addedTo == playlist.id) {
                    model.local.add(tracks, playlist.id)
                    finish(playlist.id)
                }
            }
            when (service) {
                MusicSource.spotify -> {
                    item { SheetTitle(service.label) }
                    if (model.editableSpotifyPlaylists.isEmpty()) item { Note("You have no Spotify playlists of your own.") }
                    items(model.editableSpotifyPlaylists, key = { "s." + it.id }) { playlist ->
                        ChoiceRow(playlist, playlist.title, playlist.subtitle, done = addedTo == playlist.id, busy = sending == playlist.id) {
                            send(playlist, model::addToSpotifyPlaylist)
                        }
                    }
                }
                MusicSource.youtubeMusic -> {
                    item { SheetTitle(service.label) }
                    val choices = youtubeChoices
                    when {
                        youtubeError != null -> item { Note(youtubeError ?: "") }
                        choices == null -> item { CircularProgressIndicator(Modifier.padding(20.dp).size(22.dp), strokeWidth = 2.dp, color = palette.ink) }
                        choices.isEmpty() -> item { Note("You have no YouTube Music playlists of your own.") }
                        else -> items(choices, key = { "y." + it.first.id }) { (playlist, containsAll) ->
                            ChoiceRow(playlist, playlist.title, if (containsAll && addedTo != playlist.id) "Already added" else playlist.subtitle,
                                done = addedTo == playlist.id, busy = sending == playlist.id, enabled = !containsAll || addedTo == playlist.id) {
                                send(playlist, model::addToYouTubePlaylist)
                            }
                        }
                    }
                }
                MusicSource.soundCloud -> {
                    item { SheetTitle(service.label) }
                    if (model.editableSoundCloudPlaylists.isEmpty()) item { Note("You have no SoundCloud playlists of your own.") }
                    items(model.editableSoundCloudPlaylists, key = { "c." + it.id }) { playlist ->
                        ChoiceRow(playlist, playlist.title, playlist.note.ifEmpty { playlist.subtitle }, done = addedTo == playlist.id,
                            busy = sending == playlist.id) { send(playlist, model::addToSoundCloudPlaylist) }
                    }
                }
                else -> {}
            }
            item { Spacer(Modifier.height(12.dp)) }
        }
    }
}

@Composable
private fun SheetTitle(title: String) {
    Text(title.uppercase(), style = MaterialTheme.typography.labelMedium, color = Theme.palette.secondary,
        modifier = Modifier.padding(start = 20.dp, top = 18.dp, bottom = 6.dp))
}

@Composable
private fun Note(text: String) {
    Text(text, color = Theme.palette.secondary, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp))
}

@Composable
private fun ChoiceRow(playlist: Music?, title: String, detail: String?, done: Boolean = false, busy: Boolean = false, enabled: Boolean = true,
                      icon: (@Composable () -> Unit)? = null, onClick: () -> Unit) {
    val palette = Theme.palette
    Row(Modifier.fillMaxWidth().clickable(enabled = enabled && !done, onClick = onClick).padding(horizontal = 20.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        if (playlist != null) PageArt(Page.Playlist(playlist), 44.dp) else icon?.invoke()
        Column(Modifier.weight(1f)) {
            Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis, color = if (enabled) palette.text else palette.secondary)
            if (!detail.isNullOrEmpty()) Text(detail, style = MaterialTheme.typography.bodySmall, color = palette.secondary, maxLines = 1)
        }
        if (busy) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = palette.ink)
        if (done) Icon(Symbols.CheckCircle, "Added", tint = palette.ink)
    }
}
