package de.arturschwarz.unify.ui

import android.view.HapticFeedbackConstants
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.app.Page
import de.arturschwarz.unify.core.LocalFileIDs
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicSource
import de.arturschwarz.unify.core.SidebarSection
import de.arturschwarz.unify.core.formatSongCount
import de.arturschwarz.unify.library.LocalFiles
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt

/** How many playlists a section lists before its "Show More" row. */
private const val COLLAPSED_PLAYLISTS = 4

/**
 * The library: the playlists of each account signed in, the local playlists and the audio files on
 * this phone, in sections that can be put in any order. A section's handle drags it (as does a long
 * press on its title followed by a drag); a long press on the title alone opens a menu that moves it.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryScreen() {
    val model = AppModel
    val scope = rememberCoroutineScope()
    val view = LocalView.current
    var refreshing by remember { mutableStateOf(false) }
    var menuShown by remember { mutableStateOf(false) }
    // The sections showing all their playlists; the others show the first few.
    var expanded by rememberSaveable { mutableStateOf(listOf<String>()) }
    var reorder by remember { mutableStateOf<SectionReorder?>(null) }
    var listBounds by remember { mutableStateOf(Rect.Zero) }
    val listState = rememberLazyListState()
    val density = LocalDensity.current
    val files = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) model.addLocalFiles(uris)
    }
    val folder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri -> uri?.let(model::addLocalFolder) }
    val shown = model.sidebarSections.filter { it in model.shownSidebarSections }

    val dragging = object : SectionDragging {
        override fun start(section: SidebarSection, pointer: Float) {
            view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            val y = pointer - listBounds.top
            val pitch = with(density) { (CardHeight + CardSpacing).toPx() }
            val margin = with(density) { 8.dp.toPx() }
            // The cards start where the first section's title is, so the sections above stay in view; never above the
            // list, and all of them on the page.
            val firstTitle = if (listState.firstVisibleItemIndex == 0) -listState.firstVisibleItemScrollOffset.toFloat() else 0f
            val top = firstTitle.coerceIn(margin, (listBounds.height - shown.size * pitch).coerceAtLeast(margin))
            reorder = SectionReorder(shown, section, top, y, pitch)
        }

        override fun move(by: Float) {
            val current = reorder ?: return
            val moved = current.copy(pointer = current.pointer + by)
            val order = moved.ordered(moved.slot())
            if (order != current.sections) view.performHapticFeedback(HapticFeedbackConstants.SEGMENT_TICK)
            reorder = moved.copy(sections = order)
        }

        override fun finish() {
            val current = reorder ?: return
            reorder = null
            if (current.sections != shown) {
                view.performHapticFeedback(HapticFeedbackConstants.GESTURE_END)
                model.placeSidebarSections(current.sections)
                show(current.dragged)
            }
        }

        override fun show(section: SidebarSection) {
            // The list would keep the row that was on top in view; it shows the section moved instead.
            val order = model.sidebarSections.filter { it in model.shownSidebarSections }
            val index = entries(order, expanded).indexOfFirst { it is Entry.Header && it.section == section }
            if (index >= 0) listState.requestScrollToItem(index)
        }
    }

    Scaffold(
        contentWindowInsets = PageInsets,
        topBar = {
            TopAppBar(
                title = { Text("Library", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold) },
                actions = {
                    Box {
                        IconButton(onClick = { menuShown = true }) { Icon(Symbols.Add, "Add") }
                        DropdownMenu(menuShown, { menuShown = false }) {
                            DropdownMenuItem(text = { Text("New Playlist") }, leadingIcon = { Icon(Symbols.PlaylistAdd, null) },
                                onClick = { menuShown = false; model.creatingPlaylist = true })
                            DropdownMenuItem(text = { Text("Import Playlist from CSV…") }, leadingIcon = { Icon(Symbols.Description, null) },
                                onClick = { menuShown = false; model.importingPlaylist = true })
                            DropdownMenuItem(text = { Text("Add Songs from Files…") }, leadingIcon = { Icon(Symbols.LibraryAdd, null) },
                                onClick = { menuShown = false; files.launch(arrayOf("audio/*")) })
                            DropdownMenuItem(text = { Text("Add a Folder…") }, leadingIcon = { Icon(Symbols.CreateNewFolder, null) },
                                onClick = { menuShown = false; folder.launch(null) })
                        }
                    }
                    IconButton(onClick = { model.open(Page.Settings) }) { Icon(Symbols.Settings, "Settings") }
                },
            )
        },
    ) { padding ->
        Box(Modifier.padding(padding).fillMaxSize().onGloballyPositioned { listBounds = it.boundsInRoot() }) {
            androidx.compose.material3.pulltorefresh.PullToRefreshBox(isRefreshing = refreshing, onRefresh = {
                scope.launch {
                    refreshing = true
                    model.refreshLibraries()
                    refreshing = false
                }
            }, modifier = Modifier.fillMaxSize()) {
                LazyColumn(Modifier.fillMaxSize(), state = listState, contentPadding = PaddingValues(bottom = bottomSpace()),
                    userScrollEnabled = reorder == null) {
                    items(entries(shown, expanded), key = { it.key }) { entry ->
                        when (entry) {
                            is Entry.Header -> SectionHeader(entry.section, shown, dragging)
                            is Entry.Error -> Text(entry.message, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall,
                                modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
                            is Entry.List -> LibraryRow(entry.page, entry.detail)
                            is Entry.More -> MoreRow(entry) {
                                val name = entry.section.name
                                expanded = if (name in expanded) expanded - name else expanded + name
                            }
                            is Entry.Action -> ActionRow(entry.title) {
                                when (entry.action) {
                                    LibraryAction.newPlaylist -> model.creatingPlaylist = true
                                    LibraryAction.addFiles -> files.launch(arrayOf("audio/*"))
                                    LibraryAction.addFolder -> folder.launch(null)
                                }
                            }
                        }
                    }
                }
                if (model.loadingLibraries && model.hasAccount && model.spotifyPlaylists.isEmpty() && model.youtubePlaylists.isEmpty() &&
                    model.soundCloudPlaylists.isEmpty()) {
                    CircularProgressIndicator(Modifier.align(Alignment.Center))
                }
            }
            reorder?.let { SectionReorderLayer(it) }
        }
    }
}

/** What a section's title tells the library while it is dragged, in the root's coordinates. */
private interface SectionDragging {
    fun start(section: SidebarSection, pointer: Float)
    fun move(by: Float)
    fun finish()

    /** Brings a section moved into view. */
    fun show(section: SidebarSection)
}

/** A section's title with its handle. */
@Composable
private fun SectionHeader(section: SidebarSection, shown: List<SidebarSection>, dragging: SectionDragging) {
    val model = AppModel
    var top by remember { mutableFloatStateOf(0f) }
    var handleTop by remember { mutableFloatStateOf(0f) }
    var menuShown by remember { mutableStateOf(false) }
    val slop = with(LocalDensity.current) { 8.dp.toPx() }
    Box(Modifier.fillMaxWidth().onGloballyPositioned { top = it.boundsInRoot().top }) {
        Row(
            Modifier.fillMaxWidth()
                // A long press followed by a drag moves the section; a long press alone opens its menu.
                .pointerInput(section, shown) {
                    var travelled = 0f
                    detectDragGesturesAfterLongPress(
                        onDragStart = { offset ->
                            travelled = 0f
                            dragging.start(section, top + offset.y)
                        },
                        onDrag = { change, amount ->
                            change.consume()
                            travelled += abs(amount.y)
                            dragging.move(amount.y)
                        },
                        onDragEnd = {
                            dragging.finish()
                            if (travelled < slop) menuShown = true
                        },
                        onDragCancel = { dragging.finish() },
                    )
                }
                .padding(start = 16.dp, top = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(section.title, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary,
                modifier = Modifier.weight(1f))
            // The handle drags at once.
            Box(
                Modifier.size(48.dp).onGloballyPositioned { handleTop = it.boundsInRoot().top }.pointerInput(section, shown) {
                    detectDragGestures(
                        onDragStart = { offset -> dragging.start(section, handleTop + offset.y) },
                        onDrag = { change, amount ->
                            change.consume()
                            dragging.move(amount.y)
                        },
                        onDragEnd = { dragging.finish() },
                        onDragCancel = { dragging.finish() },
                    )
                },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Symbols.DragHandle, "Move ${section.title}", tint = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        DropdownMenu(menuShown, { menuShown = false }) {
            val first = section == shown.first()
            val last = section == shown.last()
            DropdownMenuItem(text = { Text("Move Up") }, leadingIcon = { Icon(Symbols.ArrowUpward, null) }, enabled = !first,
                onClick = { menuShown = false; model.moveSidebarSection(section, SidebarSection.Direction.up, toEdge = false); dragging.show(section) })
            DropdownMenuItem(text = { Text("Move Down") }, leadingIcon = { Icon(Symbols.ArrowDownward, null) }, enabled = !last,
                onClick = { menuShown = false; model.moveSidebarSection(section, SidebarSection.Direction.down, toEdge = false); dragging.show(section) })
            HorizontalDivider()
            DropdownMenuItem(text = { Text("Move to Top") }, leadingIcon = { Icon(Symbols.MoveToTop, null) }, enabled = !first,
                onClick = { menuShown = false; model.moveSidebarSection(section, SidebarSection.Direction.up, toEdge = true); dragging.show(section) })
            DropdownMenuItem(text = { Text("Move to Bottom") }, leadingIcon = { Icon(Symbols.MoveToBottom, null) }, enabled = !last,
                onClick = { menuShown = false; model.moveSidebarSection(section, SidebarSection.Direction.down, toEdge = true); dragging.show(section) })
            // Local playlists and files belong to no account.
            if (section != SidebarSection.local && section != SidebarSection.files) {
                HorizontalDivider()
                DropdownMenuItem(text = { Text("Account Settings…") }, leadingIcon = { Icon(Symbols.ManageAccounts, null) },
                    onClick = { menuShown = false; model.open(Page.Accounts) })
            }
        }
    }
}

/**
 * A section being dragged, in the layer's coordinates: the sections shown in the order a drop would
 * leave them, where the first card starts, where the finger is, and the distance from card to card.
 */
private data class SectionReorder(val sections: List<SidebarSection>, val dragged: SidebarSection, val top: Float, val pointer: Float,
    val pitch: Float) {
    /** The place among the cards the finger is over, from the first to the last. */
    fun slot(): Int = kotlin.math.floor((pointer - top) / pitch).toInt().coerceIn(0, sections.size - 1)

    /** The cards with the dragged one at [slot]. */
    fun ordered(slot: Int): List<SidebarSection> {
        val order = sections.filter { it != dragged }.toMutableList()
        order.add(slot.coerceAtMost(order.size), dragged)
        return order
    }
}

private val CardHeight = 56.dp
private val CardSpacing = 8.dp

/**
 * The sections as cards while one is dragged, like the Mac's sidebar: a gap where it would land, the
 * others sliding to their places, and its own card under the finger.
 */
@Composable
private fun SectionReorderLayer(reorder: SectionReorder) {
    val cardHeight = with(LocalDensity.current) { CardHeight.toPx() }
    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface)) {
        reorder.sections.forEachIndexed { index, section ->
            key(section) {
                val y by animateFloatAsState(reorder.top + index * reorder.pitch, spring(stiffness = Spring.StiffnessMediumLow), label = "card")
                if (section == reorder.dragged) {
                    Surface(shape = MaterialTheme.shapes.medium, color = Color.Transparent,
                        border = BorderStroke(1.5.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.6f)),
                        modifier = Modifier.offset { IntOffset(0, y.roundToInt()) }.padding(horizontal = 12.dp).fillMaxWidth().height(CardHeight)) {}
                } else {
                    SectionCard(section, Modifier.offset { IntOffset(0, y.roundToInt()) })
                }
            }
        }
        SectionCard(reorder.dragged, Modifier.offset { IntOffset(0, (reorder.pointer - cardHeight / 2).roundToInt()) }
            .graphicsLayer { scaleX = 1.03f; scaleY = 1.03f }, lifted = true)
    }
}

@Composable
private fun SectionCard(section: SidebarSection, modifier: Modifier, lifted: Boolean = false) {
    Surface(
        shape = MaterialTheme.shapes.medium,
        color = if (lifted) MaterialTheme.colorScheme.secondaryContainer else MaterialTheme.colorScheme.surfaceContainerHigh,
        shadowElevation = if (lifted) 8.dp else 0.dp,
        modifier = modifier.padding(horizontal = 12.dp).fillMaxWidth().height(CardHeight),
    ) {
        Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Symbols.DragHandle, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(section.title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(start = 12.dp).weight(1f))
            Text(detail(section), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/** What a card says beside its title. */
private fun detail(section: SidebarSection): String {
    val model = AppModel
    val count = when (section) {
        SidebarSection.spotify -> model.spotifyPlaylists.size
        SidebarSection.youtubeMusic -> model.youtubePlaylists.size
        SidebarSection.soundCloud -> model.soundCloudPlaylists.size
        SidebarSection.local -> model.local.all.size
        SidebarSection.files -> LocalFiles.folders.size
    }
    if (section == SidebarSection.files) return if (count == 1) "1 folder" else "$count folders"
    return if (count == 1) "1 playlist" else "$count playlists"
}

private fun error(section: SidebarSection): String? = when (section) {
    SidebarSection.spotify -> AppModel.libraryErrors[MusicSource.spotify]
    SidebarSection.youtubeMusic -> AppModel.libraryErrors[MusicSource.youtubeMusic]
    SidebarSection.soundCloud -> AppModel.libraryErrors[MusicSource.soundCloud]
    else -> null
}

/** What a row does when it is not a list to open. */
private enum class LibraryAction { newPlaylist, addFiles, addFolder }

/** One row of the library. */
private sealed interface Entry {
    val key: String

    data class Header(val section: SidebarSection) : Entry {
        override val key get() = "header." + section.name
    }

    data class Error(val section: SidebarSection, val message: String) : Entry {
        override val key get() = "error." + section.name
    }

    data class List(val page: Page, val detail: String?, override val key: String) : Entry

    /** The row that shows a section's other playlists, or folds them again. */
    data class More(val section: SidebarSection, val expanded: Boolean, val hidden: Int) : Entry {
        override val key get() = "more." + section.name
    }

    data class Action(val title: String, val action: LibraryAction, override val key: String) : Entry
}

/** The library's rows: each section shown, in [order], with its title, its lists and its actions. */
private fun entries(order: kotlin.collections.List<SidebarSection>, expanded: kotlin.collections.List<String>): kotlin.collections.List<Entry> =
    buildList {
        val model = AppModel
        fun playlists(section: SidebarSection, items: kotlin.collections.List<Music>) {
            val open = section.name in expanded
            for (playlist in if (open) items else items.take(COLLAPSED_PLAYLISTS)) {
                add(Entry.List(Page.Playlist(playlist), model.listDetail(playlist), section.name + ".playlist." + playlist.id))
            }
            if (items.size > COLLAPSED_PLAYLISTS) add(Entry.More(section, open, items.size - COLLAPSED_PLAYLISTS))
        }
        for (section in order) {
            add(Entry.Header(section))
            error(section)?.let { add(Entry.Error(section, it)) }
            when (section) {
                SidebarSection.spotify -> {
                    add(Entry.List(Page.SpotifyLiked, null, "liked.spotify"))
                    playlists(section, model.spotifyPlaylists)
                }
                SidebarSection.youtubeMusic -> playlists(section, model.youtubePlaylists)
                SidebarSection.soundCloud -> {
                    add(Entry.List(Page.SoundCloudLikes, null, "liked.soundcloud"))
                    playlists(section, model.soundCloudPlaylists)
                }
                SidebarSection.local -> {
                    playlists(section, model.local.all.map { it.music })
                    add(Entry.Action("New Playlist", LibraryAction.newPlaylist, "local.new"))
                }
                SidebarSection.files -> {
                    // Added Files once it has songs, or while there is nothing else to show.
                    val added = LocalFiles.files(LocalFileIDs.ADDED_FILES)
                    if (added.isNotEmpty() || LocalFiles.folders.isEmpty()) {
                        add(Entry.List(Page.LocalFolder(LocalFileIDs.ADDED_FILES), formatSongCount(added.size), "files.added"))
                    }
                    for (folder in LocalFiles.folders) {
                        add(Entry.List(Page.LocalFolder(folder.id), formatSongCount(LocalFiles.files(folder.id).size), "files." + folder.id))
                    }
                    add(Entry.Action("Add Songs from Files…", LibraryAction.addFiles, "files.add"))
                    add(Entry.Action("Add a Folder…", LibraryAction.addFolder, "files.folder"))
                }
            }
        }
    }

@Composable
private fun MoreRow(entry: Entry.More, onToggle: () -> Unit) {
    ListItem(
        headlineContent = { Text(if (entry.expanded) "Show Less" else "Show More") },
        supportingContent = if (entry.expanded) null else {
            { Text(if (entry.hidden == 1) "1 more playlist" else "${entry.hidden} more playlists") }
        },
        leadingContent = {
            Box(Modifier.width(52.dp), contentAlignment = Alignment.Center) {
                Icon(if (entry.expanded) Symbols.ExpandLess else Symbols.ExpandMore, null)
            }
        },
        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
        modifier = Modifier.clickable(onClick = onToggle),
    )
}

@Composable
private fun ActionRow(title: String, onClick: () -> Unit) {
    ListItem(
        headlineContent = { Text(title, color = MaterialTheme.colorScheme.primary) },
        leadingContent = {
            Box(Modifier.width(52.dp), contentAlignment = Alignment.Center) { Icon(Symbols.Add, null, tint = MaterialTheme.colorScheme.primary) }
        },
        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
        modifier = Modifier.clickable(onClick = onClick),
    )
}

@Composable
private fun LibraryRow(page: Page, detail: String?) {
    val context = LocalContext.current
    PageRow(page, detail, onClick = { AppModel.open(page) }) { close ->
        DropdownMenuItem(text = { Text("Play") }, leadingIcon = { Icon(Symbols.PlayArrow, null) }, onClick = { close(); AppModel.play(page) })
        DropdownMenuItem(text = { Text("Shuffle") }, leadingIcon = { Icon(Symbols.Shuffle, null) }, onClick = { close(); AppModel.play(page, shuffled = true) })
        if (page is Page.Playlist && page.playlist.source == MusicSource.local) {
            HorizontalDivider()
            DropdownMenuItem(text = { Text("Rename…") }, leadingIcon = { Icon(Symbols.Edit, null) },
                onClick = { close(); AppModel.playlistToRename = page.playlist })
            DropdownMenuItem(text = { Text("Export as CSV…") }, leadingIcon = { Icon(Symbols.IosShare, null) },
                onClick = { close(); exportPlaylist(context, page.playlist.id) })
            DropdownMenuItem(text = { Text("Delete Playlist…", color = MaterialTheme.colorScheme.error) }, leadingIcon = { Icon(Symbols.Delete, null) },
                onClick = { close(); AppModel.playlistToRemove = page.playlist })
        }
        if (page is Page.LocalFolder && page.id != LocalFileIDs.ADDED_FILES) {
            HorizontalDivider()
            DropdownMenuItem(text = { Text("Remove Folder…", color = MaterialTheme.colorScheme.error) }, leadingIcon = { Icon(Symbols.Delete, null) },
                onClick = { close(); AppModel.localFolderToRemove = AppModel.context(page) })
        }
    }
}
