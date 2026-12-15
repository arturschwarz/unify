package de.arturschwarz.unify.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.playback.Downloads
import kotlin.math.roundToInt

/**
 * A list's download. While it runs: how many songs are here, the songs being read now and how far each
 * has got, with pause, resume and cancel. Once finished (every song downloaded, skipped or failed): the
 * songs that could not be downloaded and why, a way to try them again, and removing the download. It
 * follows the download live, and closes once the download is removed.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DownloadSheet(key: String, title: String, onClose: () -> Unit) {
    val palette = Theme.palette
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var confirmingRemoval by remember { mutableStateOf(false) }
    val kept = Downloads.isKept(key)
    // Removed elsewhere (Settings, the playlist deleted): nothing is left to show.
    LaunchedEffect(kept) { if (!kept) onClose() }
    if (!kept) return

    val progress = Downloads.progress(key) ?: (0 to 0)
    val finished = Downloads.isFinished(key)
    val problems = Downloads.problems(key)
    // Every song of the list, those with nothing to download included.
    val songs = progress.second + Downloads.skipped(key)
    val fraction = if (finished) progress.first.toDouble() / maxOf(songs, 1) else Downloads.fraction(key)
    val pausedByHand = Downloads.isPaused(key)
    val stopped = Downloads.paused
    val status = when {
        finished && problems.isEmpty() -> "Downloaded: plays without a connection."
        finished -> (if (problems.size == 1) "Finished. 1 song could not be downloaded" else "Finished. ${problems.size} songs could not be downloaded") +
            "; the others play without a connection."
        pausedByHand -> "Paused. The songs downloaded so far stay on this phone."
        stopped != null -> stopped
        Downloads.isDownloading(key) -> "Downloading…"
        else -> "Waiting for other downloads to finish…"
    }

    ModalBottomSheet(onDismissRequest = onClose, sheetState = sheet, containerColor = palette.background) {
        Column(Modifier.fillMaxWidth().padding(bottom = 24.dp)) {
            Column(
                Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).padding(bottom = 20.dp),
                verticalArrangement = Arrangement.spacedBy(20.dp),
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(status, style = MaterialTheme.typography.bodyMedium, color = palette.secondary)
                }

                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    LinearProgressIndicator(
                        progress = { fraction.toFloat() }, modifier = Modifier.fillMaxWidth().height(6.dp),
                        color = palette.ink, trackColor = palette.card, strokeCap = StrokeCap.Round, gapSize = 0.dp, drawStopIndicator = {},
                    )
                    Row {
                        Text("${progress.first} of $songs songs downloaded", style = MaterialTheme.typography.labelMedium, color = palette.secondary,
                            modifier = Modifier.weight(1f))
                        Text("${(fraction * 100).roundToInt()}%", style = MaterialTheme.typography.labelMedium, color = palette.secondary)
                    }
                }

                val reading = Downloads.reading(key)
                if (reading.isNotEmpty()) {
                    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        for ((music, share) in reading) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                CircularProgressIndicator(
                                    progress = { share.toFloat() }, modifier = Modifier.size(20.dp), color = palette.ink,
                                    trackColor = palette.card, strokeWidth = 2.5.dp, strokeCap = StrokeCap.Round,
                                )
                                SongLabel(music.title, music.subtitle, Modifier.weight(1f))
                            }
                        }
                    }
                }

                if (problems.isNotEmpty()) {
                    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text("Not Downloaded", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        for (problem in problems) {
                            Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                Icon(if (problem.skipped) Symbols.RemoveCircle else Symbols.Warning, null,
                                    tint = if (problem.skipped) palette.secondary else MaterialTheme.colorScheme.error,
                                    modifier = Modifier.padding(top = 2.dp).size(20.dp))
                                Column(Modifier.weight(1f)) {
                                    SongLabel(problem.music.title, problem.music.subtitle)
                                    Text(problem.reason, style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                                }
                            }
                        }
                    }
                }
            }

            Column(Modifier.padding(horizontal = 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (!finished) {
                    if (pausedByHand || stopped != null) {
                        SheetAction(Symbols.PlayArrow, "Resume") { Downloads.resume(key) }
                    } else {
                        SheetAction(Symbols.Pause, "Pause") { Downloads.pause(key) }
                    }
                }
                if (problems.isNotEmpty()) {
                    SheetAction(Symbols.Refresh, if (problems.size == 1) "Try the Song Again" else "Try ${problems.size} Songs Again") {
                        Downloads.retry(key)
                    }
                }
                SheetAction(if (finished) Symbols.Delete else Symbols.Close, if (finished) "Remove Download" else "Cancel Download",
                    tint = MaterialTheme.colorScheme.error) { confirmingRemoval = true }
            }
        }
    }

    if (confirmingRemoval) {
        AlertDialog(
            onDismissRequest = { confirmingRemoval = false },
            title = { Text(if (finished) "Remove the download of “$title”?" else "Cancel the download of “$title”?") },
            text = {
                Text(if (finished) "The songs stay in the playlist; only their copies on this phone are deleted."
                    else "The songs downloaded so far are deleted from this phone. They stay in the playlist.")
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmingRemoval = false
                    Downloads.remove(key)
                }) { Text(if (finished) "Remove Download" else "Cancel Download", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmingRemoval = false }) { Text(if (finished) "Keep" else "Keep Downloading") } },
        )
    }
}

/** A song's title and artists, one line each. */
@Composable
private fun SongLabel(title: String, subtitle: String, modifier: Modifier = Modifier) {
    Column(modifier) {
        Text(title, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (subtitle.isNotEmpty()) {
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = Theme.palette.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** A row of the download sheet: a symbol and what it does, on a card. */
@Composable
private fun SheetAction(icon: ImageVector, label: String, tint: Color = Theme.palette.text, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Theme.palette.card).clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Icon(icon, null, tint = tint, modifier = Modifier.size(22.dp))
        Text(label, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium, color = tint)
        Spacer(Modifier.weight(1f))
    }
}
