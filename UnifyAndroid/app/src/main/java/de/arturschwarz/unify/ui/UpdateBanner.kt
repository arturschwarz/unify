package de.arturschwarz.unify.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.background
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.app.UpdateRules
import de.arturschwarz.unify.app.UpdateState
import de.arturschwarz.unify.app.Updater
import de.arturschwarz.unify.app.release
import kotlin.math.roundToInt

/**
 * The top of Settings while a newer Unify is out: what it is and what is new in it, with a button that
 * downloads it and, once it is downloaded and checked, restarts Unify with it. Nothing while Unify is up
 * to date.
 */
@Composable
fun UpdateBanner() {
    val state = Updater.state
    val release = state.release ?: return
    val context = LocalContext.current
    val scheme = MaterialTheme.colorScheme
    Surface(shape = MaterialTheme.shapes.large, color = scheme.primaryContainer, contentColor = scheme.onPrimaryContainer,
        modifier = Modifier.padding(start = 12.dp, end = 12.dp, top = 8.dp).fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(36.dp).background(scheme.primary, CircleShape), contentAlignment = Alignment.Center) {
                    Icon(if (state is UpdateState.Ready || state is UpdateState.Installing) Symbols.Reset else Symbols.ArrowDownward,
                        null, tint = scheme.onPrimary, modifier = Modifier.size(22.dp))
                }
                Column(Modifier.weight(1f).padding(start = 12.dp)) {
                    Text(when (state) {
                        is UpdateState.Ready, is UpdateState.Installing -> "Unify ${release.version} is ready"
                        else -> "Unify ${release.version} is available"
                    }, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text(when (state) {
                        is UpdateState.Downloading -> "Downloading… ${(state.fraction * 100).roundToInt()} %"
                        is UpdateState.Ready, is UpdateState.Installing -> "Restart Unify to install it."
                        else -> "You have ${Updater.currentVersion}."
                    }, style = MaterialTheme.typography.bodyMedium)
                }
            }
            UpdateRules.whatsNew(release.notes, release.version)?.let { notes ->
                Text(plain(notes), style = MaterialTheme.typography.bodyMedium, maxLines = 6, overflow = TextOverflow.Ellipsis)
            }
            val problem = when (state) {
                is UpdateState.Failed -> state.message
                is UpdateState.Ready -> state.problem
                else -> null
            }
            if (problem != null) Text(problem, style = MaterialTheme.typography.bodyMedium, color = scheme.error)
            when (state) {
                is UpdateState.Available -> BannerButton("Download", Symbols.Download, onClick = { Updater.download() })
                is UpdateState.Downloading -> LinearProgressIndicator(progress = { state.fraction },
                    modifier = Modifier.fillMaxWidth().padding(vertical = 8.dp), color = scheme.primary, trackColor = scheme.surfaceContainerHighest)
                is UpdateState.Ready -> BannerButton("Restart", Symbols.Reset) { Updater.installAndRestart(context) }
                is UpdateState.Installing -> BannerButton("Installing…", null, busy = true, onClick = {})
                is UpdateState.Failed -> BannerButton("Try Again", Symbols.Refresh, onClick = { Updater.download() })
                UpdateState.None -> {}
            }
        }
    }
}

@Composable
private fun BannerButton(label: String, icon: ImageVector?, busy: Boolean = false, onClick: () -> Unit) {
    Button(onClick = onClick, enabled = !busy, modifier = Modifier.fillMaxWidth()) {
        if (busy) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
        else if (icon != null) Icon(icon, null, Modifier.size(18.dp))
        Text(label, Modifier.padding(start = 8.dp))
    }
}

/** Release notes without their Markdown: list items as bullets, no emphasis or code marks. */
private fun plain(markdown: String): String = markdown.lines().joinToString("\n") { line ->
    line.trimEnd().replace(Regex("^\\s*[-*] "), "• ").replace("**", "").replace("`", "")
}
