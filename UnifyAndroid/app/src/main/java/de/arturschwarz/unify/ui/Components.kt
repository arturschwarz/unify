package de.arturschwarz.unify.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.SubcomposeAsyncImage
import de.arturschwarz.unify.R
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.app.Page
import de.arturschwarz.unify.app.PlaylistAddition
import de.arturschwarz.unify.app.Updater
import de.arturschwarz.unify.app.release
import de.arturschwarz.unify.core.LocalFileIDs
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.MusicSource
import de.arturschwarz.unify.playback.Downloads
import de.arturschwarz.unify.playback.Player

fun cornerRadius(size: Dp): Dp = when {
    size >= 200.dp -> 12.dp
    size >= 100.dp -> 8.dp
    size >= 48.dp -> 6.dp
    else -> 4.dp
}

/** A cover, or a music note standing in for one. */
@Composable
fun Artwork(url: String?, size: Dp, modifier: Modifier = Modifier, radius: Dp = cornerRadius(size)) {
    val palette = Theme.palette
    Box(modifier.size(size).clip(RoundedCornerShape(radius)).background(palette.card), contentAlignment = Alignment.Center) {
        if (url != null) {
            SubcomposeAsyncImage(model = url, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize(),
                error = { Placeholder(size) }, loading = { Placeholder(size) })
        } else {
            Placeholder(size)
        }
    }
}

@Composable
private fun Placeholder(size: Dp) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Icon(Symbols.MusicNote, null, tint = Theme.palette.secondary, modifier = Modifier.size(size * 0.4f))
    }
}

/** A playlist's cover: one picture, or four in a grid as Spotify draws a playlist without its own. */
@Composable
fun CoverArt(urls: List<String>, size: Dp, modifier: Modifier = Modifier) {
    if (urls.size < 4) {
        Artwork(urls.firstOrNull(), size, modifier)
        return
    }
    val half = size / 2
    Column(modifier.size(size).clip(RoundedCornerShape(cornerRadius(size)))) {
        Row {
            Artwork(urls[0], half, radius = 0.dp)
            Artwork(urls[1], half, radius = 0.dp)
        }
        Row {
            Artwork(urls[2], half, radius = 0.dp)
            Artwork(urls[3], half, radius = 0.dp)
        }
    }
}

fun sourceLogo(source: MusicSource): Int? = when (source) {
    MusicSource.spotify -> R.drawable.logo_spotify
    MusicSource.youtubeMusic -> R.drawable.logo_youtube_music
    MusicSource.soundCloud -> R.drawable.logo_soundcloud
    else -> null
}

fun sourceColor(source: MusicSource): Color = when (source) {
    MusicSource.spotify -> Color(0xFF1DB954)
    MusicSource.youtubeMusic -> Color(0xFFFF0033)
    MusicSource.soundCloud -> Color(0xFFFF5500)
    else -> Color.Gray
}

/** The service's logo in the corner of a cover, so a mixed list shows where each song comes from. */
@Composable
fun SourceBadge(source: MusicSource?, artwork: Dp, content: @Composable () -> Unit) {
    Box {
        content()
        val logo = source?.let(::sourceLogo)
        if (logo != null) {
            val badge = (artwork * 0.3f).coerceIn(12.dp, 30.dp)
            Box(
                Modifier.align(Alignment.BottomEnd).padding(artwork * 0.04f).size(badge).clip(CircleShape).background(sourceColor(source)),
                contentAlignment = Alignment.Center,
            ) {
                Image(painterResource(logo), null, colorFilter = ColorFilter.tint(Color.White), modifier = Modifier.size(badge * 0.62f))
            }
        }
    }
}

/** A tile standing in for a list's cover: a symbol on a gradient. */
@Composable
fun SymbolTile(icon: ImageVector, colors: List<Color>, size: Dp) {
    Box(Modifier.size(size).clip(RoundedCornerShape(cornerRadius(size))).background(Brush.linearGradient(colors)), contentAlignment = Alignment.Center) {
        Icon(icon, null, tint = Color.White, modifier = Modifier.size(size * 0.42f))
    }
}

/** A list's picture: its cover, or a tile standing in for one. */
@Composable
fun PageArt(page: Page, size: Dp, fallback: List<String> = emptyList()) {
    when (page) {
        Page.SpotifyLiked -> SymbolTile(Symbols.Favorite, listOf(Color(0xFF7B2FF7), Color(0xFF2F80ED)), size)
        Page.SoundCloudLikes -> SymbolTile(Symbols.Favorite, listOf(Color(0xFFFF8800), Color(0xFFE53935)), size)
        is Page.LocalFolder -> if (page.id == LocalFileIDs.ADDED_FILES) SymbolTile(Symbols.MusicNote, listOf(Color(0xFF8E8E93), Color(0xFF48484A)), size)
        else SymbolTile(Symbols.Folder, listOf(Color(0xFF64B5F6), Color(0xFF1E88E5)), size)
        is Page.Playlist -> {
            val cover = AppModel.cover(page.playlist)
            CoverArt(cover.ifEmpty { fallback }, size)
        }
        else -> Artwork(null, size)
    }
}

/** A list in the library and on Home: its picture, name and a line under it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun PageRow(page: Page, detail: String?, onClick: () -> Unit, menu: (@Composable (close: () -> Unit) -> Unit)? = null) {
    var menuShown by remember { mutableStateOf(false) }
    Box {
        ListItem(
            headlineContent = { Text(AppModel.title(page), maxLines = 1, overflow = TextOverflow.Ellipsis) },
            supportingContent = if (detail.isNullOrEmpty()) null else {
                { Text(detail, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            },
            leadingContent = { PageArt(page, 52.dp) },
            trailingContent = {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    AppModel.cacheKey(page)?.let { DownloadMark(it) }
                    if (AppModel.startingPlayback == page) CircularProgressIndicator(Modifier.padding(start = 8.dp).size(18.dp), strokeWidth = 2.dp)
                }
            },
            colors = ListItemDefaults.colors(containerColor = Color.Transparent),
            modifier = Modifier.fillMaxWidth().combinedClickable(onClick = onClick, onLongClick = { if (menu != null) menuShown = true }),
        )
        if (menu != null) DropdownMenu(menuShown, { menuShown = false }) { menu { menuShown = false } }
    }
}

/** The small mark by a downloaded list: filled once all its songs are on this phone. */
@Composable
fun DownloadMark(key: String) {
    if (!Downloads.isKept(key)) return
    val complete = Downloads.isComplete(key)
    Icon(if (complete) Symbols.DownloadForOffline else Symbols.Download, if (complete) "Downloaded" else "Downloading",
        tint = Theme.palette.ink, modifier = Modifier.padding(start = 8.dp).size(18.dp))
}

/** A song in a list: its cover and where it comes from, its title and artists, and a menu of what can be done with it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun TrackRow(music: Music, onClick: () -> Unit, extra: (@Composable (close: () -> Unit) -> Unit)? = null) {
    val palette = Theme.palette
    val current = Player.current == music
    var menuShown by remember { mutableStateOf(false) }
    ListItem(
        headlineContent = {
            Text(music.title, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = if (current) FontWeight.SemiBold else FontWeight.Normal,
                color = if (current) palette.ink else palette.text)
        },
        supportingContent = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (music.id in Downloads.manifest.tracks) {
                    Icon(Symbols.DownloadForOffline, "Downloaded", tint = palette.ink, modifier = Modifier.padding(end = 4.dp).size(14.dp))
                }
                Text(music.subtitle.ifEmpty { music.source.label }, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        },
        leadingContent = {
            Box {
                SourceBadge(music.source, 48.dp) { Artwork(music.imageURL, 48.dp) }
                if (current) {
                    Box(Modifier.size(48.dp).clip(RoundedCornerShape(cornerRadius(48.dp))).background(Color.Black.copy(alpha = 0.45f)),
                        contentAlignment = Alignment.Center) {
                        Icon(Symbols.GraphicEq, null, tint = DarkPalette.ink, modifier = Modifier.size(22.dp))
                    }
                }
            }
        },
        trailingContent = {
            Box {
                IconButton(onClick = { menuShown = true }) { Icon(Symbols.MoreVert, "More") }
                DropdownMenu(menuShown, { menuShown = false }) {
                    TrackMenuItems(music) { menuShown = false }
                    if (extra != null) {
                        HorizontalDivider()
                        extra { menuShown = false }
                    }
                }
            }
        },
        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
        modifier = Modifier.fillMaxWidth().combinedClickable(onClick = onClick, onLongClick = { menuShown = true }),
    )
}

/** What can be done with a song wherever it is listed. */
@Composable
fun TrackMenuItems(music: Music, close: () -> Unit) {
    DropdownMenuItem(text = { Text("Add to Queue") }, leadingIcon = { Icon(Symbols.QueueMusic, null) }, onClick = {
        Player.addToQueue(listOf(music))
        close()
    })
    DropdownMenuItem(text = { Text("Add to Playlist…") }, leadingIcon = { Icon(Symbols.PlaylistAdd, null) }, onClick = {
        AppModel.addingToPlaylist = PlaylistAddition(listOf(music))
        close()
    })
    if (AppModel.canLike(music)) {
        val liked = AppModel.isLiked(music)
        val list = AppModel.likesListName(music.source)
        DropdownMenuItem(text = { Text(if (liked) "Remove from $list" else "Add to $list") },
            leadingIcon = { Icon(if (liked) Symbols.HeartBroken else Symbols.FavoriteBorder, null) },
            onClick = {
                AppModel.toggleLike(music)
                close()
            })
    }
    for (name in music.artistNames) {
        DropdownMenuItem(text = { Text("Go to $name") }, leadingIcon = { Icon(Symbols.Artist, null) }, onClick = {
            close()
            AppModel.openArtist(name, music)
        })
    }
}

/** The heart for the song playing, where its service's likes are known. */
@Composable
fun LikeButton(music: Music, size: Dp = 24.dp) {
    if (!AppModel.canLike(music)) return
    val liked = AppModel.isLiked(music)
    IconButton(onClick = { AppModel.toggleLike(music) }) {
        Icon(if (liked) Symbols.Favorite else Symbols.FavoriteBorder,
            if (liked) "Remove from ${AppModel.likesListName(music.source)}" else "Add to ${AppModel.likesListName(music.source)}",
            tint = if (liked) Theme.palette.ink else Theme.palette.text, modifier = Modifier.size(size))
    }
}

/**
 * A titled row of covers that scrolls sideways. A song plays, with the shelf's other songs after it;
 * anything else opens its page.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun Shelf(title: String, items: List<Music>, size: Dp = 140.dp) {
    if (items.isEmpty()) return
    Column(Modifier.fillMaxWidth().padding(top = 16.dp)) {
        Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, maxLines = 1,
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
        LazyRow(contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            items(items, key = { it.id }) { item -> ShelfCard(item, items, size) }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ShelfCard(item: Music, items: List<Music>, size: Dp) {
    val round = item.kind == MusicKind.artist
    var menuShown by remember { mutableStateOf(false) }
    fun play() {
        when {
            item.kind == MusicKind.track -> {
                val tracks = items.filter { it.kind == MusicKind.track }
                Player.play(tracks, tracks.indexOf(item).coerceAtLeast(0))
            }
            // Their page has the songs to play: the history may have none of theirs.
            item.kind == MusicKind.artist && item.source == MusicSource.youtubeMusic -> AppModel.open(AppModel.page(item))
            else -> AppModel.play(AppModel.page(item))
        }
    }
    Box {
        Column(
            Modifier.width(size).combinedClickable(onClick = { if (item.kind == MusicKind.track) play() else AppModel.open(AppModel.page(item)) },
                onLongClick = { menuShown = true }),
            horizontalAlignment = if (round) Alignment.CenterHorizontally else Alignment.Start,
        ) {
            if (round) {
                Artwork(item.imageURL, size, radius = size / 2)
            } else {
                // Songs, albums and playlists show where they come from; artists do not.
                SourceBadge(item.source, size) { CoverArt(AppModel.cover(item), size) }
            }
            Spacer(Modifier.height(5.dp))
            Text(item.title, fontSize = 13.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(item.subtitle, fontSize = 12.sp, color = Theme.palette.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        DropdownMenu(menuShown, { menuShown = false }) {
            DropdownMenuItem(text = { Text("Play") }, leadingIcon = { Icon(Symbols.PlayArrow, null) }, onClick = {
                menuShown = false
                play()
            })
            if (item.kind == MusicKind.track) {
                TrackMenuItems(item) { menuShown = false }
            } else {
                DropdownMenuItem(text = { Text("Shuffle") }, leadingIcon = { Icon(Symbols.Shuffle, null) }, onClick = {
                    menuShown = false
                    AppModel.play(AppModel.page(item), shuffled = true)
                })
            }
        }
    }
}

/**
 * The signed-in profile's picture, or a gear. With [showsUpdate], while a newer Unify is out, it has a
 * lime ring and a download arrow at its lower right, which lead to the update at the top of Settings.
 */
@Composable
fun AccountAvatar(size: Dp, showsUpdate: Boolean = false) {
    val profile = AppModel.spotifyProfile?.takeIf { it.username == AppModel.spotifyUser }
    val photo = profile?.imageURL ?: AppModel.youtubeAccount?.photoURL ?: AppModel.soundCloudAccount?.photoURL
    val update = showsUpdate && Updater.state.release != null
    val label = if (update) "Settings, update available" else "Settings"
    val palette = Theme.palette
    // The brand lime on the dark ground; a deeper lime on the light one, where the brand's would hardly show.
    val lime = if (palette.dark) palette.scheme.primary else palette.scheme.inversePrimary
    val ring = 2.dp
    val inner = if (update) size - (ring + 1.5.dp) * 2 else size
    Box(Modifier.size(size), contentAlignment = Alignment.Center) {
        if (update) Box(Modifier.matchParentSize().border(ring, lime, CircleShape))
        if (photo != null) {
            SubcomposeAsyncImage(model = photo, contentDescription = label, contentScale = ContentScale.Crop,
                modifier = Modifier.size(inner).clip(CircleShape), error = { Icon(Symbols.Person, null) })
        } else {
            Icon(Symbols.Settings, label, tint = palette.ink, modifier = Modifier.size(inner * 0.8f))
        }
        if (update) {
            val badge = size * 0.46f
            Box(
                Modifier.align(Alignment.BottomEnd).offset(x = size * 0.08f, y = size * 0.08f).size(badge)
                    .background(palette.background, CircleShape).padding(1.5.dp).background(lime, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Symbols.ArrowDownward, null, tint = if (palette.dark) palette.scheme.onPrimary else palette.scheme.onPrimaryContainer,
                    modifier = Modifier.size(badge * 0.72f))
            }
        }
    }
}

/** A round filled button in the primary colour, the main action of a page. */
@Composable
fun AccentCircleButton(icon: ImageVector, label: String, size: Dp = 56.dp, enabled: Boolean = true, onClick: () -> Unit) {
    FilledIconButton(onClick = onClick, enabled = enabled, shape = CircleShape, modifier = Modifier.size(size)) {
        Icon(icon, label, modifier = Modifier.size(size * 0.5f))
    }
}

/** A round tonal button, an action beside the main one. */
@Composable
fun CircleIconButton(icon: ImageVector, label: String, size: Dp = 44.dp, enabled: Boolean = true, onClick: () -> Unit) {
    FilledTonalIconButton(onClick = onClick, enabled = enabled, shape = CircleShape, modifier = Modifier.size(size)) {
        Icon(icon, label, modifier = Modifier.size(size * 0.5f))
    }
}

/** The playlist page's download button: keeps the list on this phone, shows how far that has got with a ring. */
@Composable
fun DownloadButton(page: Page) {
    val key = AppModel.cacheKey(page) ?: return
    val palette = Theme.palette
    var confirming by remember { mutableStateOf(false) }
    if (!Downloads.isKept(key)) {
        IconButton(onClick = { AppModel.download(page) }) { Icon(Symbols.Download, "Download", tint = palette.text) }
        return
    }
    val complete = Downloads.isComplete(key)
    Box {
        IconButton(onClick = { confirming = true }) {
            if (complete) {
                Icon(Symbols.CheckCircle, "Downloaded", tint = palette.ink)
            } else {
                Box(contentAlignment = Alignment.Center) {
                    androidx.compose.material3.CircularProgressIndicator(
                        progress = { Downloads.fraction(key).toFloat() }, modifier = Modifier.size(26.dp), color = palette.ink,
                        trackColor = palette.card, strokeWidth = 3.dp, strokeCap = StrokeCap.Round,
                    )
                    Icon(Symbols.ArrowDownward, "Downloading", tint = palette.ink, modifier = Modifier.size(14.dp))
                }
            }
        }
    }
    if (confirming) {
        val progress = Downloads.progress(key)
        val failed = Downloads.failed(key)
        val skipped = Downloads.skipped(key)
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text(AppModel.title(page)) },
            text = {
                Column {
                    progress?.let { Text("${it.first} of ${it.second} songs on this phone.") }
                    if (failed > 0) Text("$failed could not be downloaded.")
                    if (skipped > 0) Text("$skipped have no recording to download.")
                    Downloads.paused?.let { Text(it) }
                    Spacer(Modifier.height(8.dp))
                    Text("Removing the download keeps the songs in the playlist; only their copies on this phone are deleted.",
                        color = Theme.palette.secondary, style = MaterialTheme.typography.bodySmall)
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    AppModel.removeDownload(page)
                    confirming = false
                }) { Text("Remove Download", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                Row {
                    if (failed > 0 || skipped > 0 || Downloads.paused != null) TextButton(onClick = {
                        Downloads.retry()
                        confirming = false
                    }) { Text("Try Failed Songs Again") }
                    TextButton(onClick = { confirming = false }) { Text("Close") }
                }
            },
        )
    }
}

/** A message in the middle of an empty page. */
@Composable
fun EmptyState(icon: ImageVector, title: String, text: String, modifier: Modifier = Modifier, action: (@Composable () -> Unit)? = null) {
    Column(modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(icon, null, tint = Theme.palette.secondary, modifier = Modifier.size(44.dp))
        Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        Text(text, style = MaterialTheme.typography.bodyMedium, color = Theme.palette.secondary, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        action?.invoke()
    }
}
