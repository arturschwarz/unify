package de.arturschwarz.unify.ui

import android.text.format.Formatter
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.VerticalSlider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import coil.compose.SubcomposeAsyncImage
import de.arturschwarz.unify.BuildConfig
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.app.Page
import de.arturschwarz.unify.app.Updater
import de.arturschwarz.unify.app.release
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.Preferences
import de.arturschwarz.unify.playback.Downloads
import de.arturschwarz.unify.playback.Equalizer
import de.arturschwarz.unify.playback.EqualizerPreset
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsPage(title: String, onBack: () -> Unit, content: LazyListScope.() -> Unit) {
    Scaffold(
        contentWindowInsets = PageInsets,
        topBar = {
            TopAppBar(title = { Text(title) }, navigationIcon = { IconButton(onClick = onBack) { Icon(Symbols.ArrowBack, "Back") } })
        },
    ) { padding -> LazyColumn(Modifier.padding(padding).fillMaxSize(), contentPadding = PaddingValues(bottom = bottomSpace()), content = content) }
}

fun LazyListScope.section(title: String?, footer: String? = null, content: @Composable () -> Unit) {
    item {
        Column(Modifier.fillMaxWidth().padding(top = 16.dp)) {
            if (title != null) Text(title, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary,
                modifier = Modifier.padding(start = 28.dp, end = 16.dp, bottom = 8.dp))
            Surface(shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainer,
                modifier = Modifier.padding(horizontal = 12.dp).fillMaxWidth()) { Column { content() } }
            if (footer != null) Text(footer, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(start = 28.dp, end = 16.dp, top = 8.dp))
        }
    }
}

@Composable
fun SettingRow(title: String, value: String? = null, detail: String? = null, onClick: (() -> Unit)? = null, trailing: (@Composable () -> Unit)? = null) {
    ListItem(
        headlineContent = { Text(title) },
        supportingContent = detail?.let { { Text(it) } },
        trailingContent = if (value == null && trailing == null && onClick == null) null else {
            {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (value != null) Text(value, style = MaterialTheme.typography.bodyLarge)
                    trailing?.invoke()
                    if (onClick != null && trailing == null) Icon(Symbols.ChevronRight, null)
                }
            }
        },
        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
        modifier = Modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier),
    )
}

@Composable
fun ToggleRow(title: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    SettingRow(title, onClick = { onChange(!checked) }) {
        Switch(checked, onChange)
    }
}

@Composable
fun SettingsScreen(onBack: () -> Unit) {
    val model = AppModel
    val palette = Theme.palette
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var resume by remember { mutableStateOf(Prefs.bool(Preferences.RESUME_AT_LAUNCH)) }
    var crossfade by remember { mutableDoubleStateOf(Prefs.double(Preferences.CROSSFADE)) }
    var video by remember { mutableStateOf(Prefs.bool(Preferences.VIDEO_BY_DEFAULT)) }
    var updates by remember { mutableStateOf(Prefs.bool(Preferences.DOWNLOADS_UPDATES)) }
    var clearingHistory by remember { mutableStateOf(false) }
    var removingDownloads by remember { mutableStateOf(false) }
    val manifest = Downloads.manifest
    SettingsPage("Settings", onBack) {
        // Only while there is one: an empty row at the top counts as scrolled past, and an update that comes
        // later would be above what is seen.
        if (Updater.state.release != null) item { UpdateBanner() }
        section(null) {
            Row(Modifier.fillMaxWidth().clickable { model.open(Page.Accounts) }.padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(40.dp), contentAlignment = Alignment.Center) { AccountAvatar(40.dp) }
                Column(Modifier.weight(1f).padding(start = 12.dp)) {
                    Text("Accounts")
                    val connected = listOfNotNull(model.spotifyUser?.let { "Spotify" }, model.youtubeAccount?.let { "YouTube Music" },
                        model.soundCloudAccount?.let { "SoundCloud" })
                    Text(if (connected.isEmpty()) "Sign in to Spotify, YouTube Music or SoundCloud" else connected.joinToString(", "),
                        style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                }
                Icon(Symbols.ChevronRight, null, tint = palette.secondary)
            }
        }
        section("Appearance") {
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(12.dp)) {
                AppearanceMode.entries.forEachIndexed { index, mode ->
                    SegmentedButton(selected = AppearanceMode.current == mode, onClick = { AppearanceMode.set(mode) },
                        shape = SegmentedButtonDefaults.itemShape(index, AppearanceMode.entries.size)) { Text(mode.label) }
                }
            }
        }
        section("Playback", "Overlapping fades each song out as the next one fades in, when a song ends by itself. A YouTube Music track with a music video loads it while playing, which uses much more data.") {
            ToggleRow("Resume the last song when Unify opens", resume) {
                resume = it
                Prefs.setBool(Preferences.RESUME_AT_LAUNCH, it)
            }
            HorizontalDivider(color = palette.separator)
            Column(Modifier.padding(horizontal = 16.dp, vertical = 10.dp)) {
                Row {
                    Text("Overlap songs", Modifier.weight(1f))
                    Text(if (crossfade == 0.0) "Off" else "${crossfade.roundToInt()} s", color = palette.secondary)
                }
                Slider(crossfade.toFloat(), onValueChange = {
                    crossfade = it.roundToInt().toDouble()
                    Prefs.setDouble(Preferences.CROSSFADE, crossfade)
                }, valueRange = 0f..12f, steps = 11)
            }
            HorizontalDivider(color = palette.separator)
            ToggleRow("Show video by default for YouTube Music", video) {
                video = it
                Prefs.setBool(Preferences.VIDEO_BY_DEFAULT, it)
            }
        }
        section(null) {
            SettingRow("Equalizer", if (Equalizer.enabled) Equalizer.preset?.name ?: "Custom" else "Off", onClick = { model.open(Page.Equalizer) })
        }
        section("Downloads", "Downloaded playlists play without a connection, and follow their playlist while you are online. Each playlist's page has a download button.") {
            SettingRow("Songs on this phone", if (manifest.tracks.isEmpty()) "None"
                else "${manifest.tracks.size} · ${Formatter.formatShortFileSize(context, manifest.bytes)}")
            Downloads.paused?.let { paused ->
                HorizontalDivider(color = palette.separator)
                SettingRow("Go On", detail = paused, onClick = Downloads::retry)
            }
            HorizontalDivider(color = palette.separator)
            Text("Remove All Downloads…", color = if (manifest.collections.isEmpty()) palette.secondary else MaterialTheme.colorScheme.error,
                modifier = Modifier.fillMaxWidth().clickable(enabled = manifest.collections.isNotEmpty()) { removingDownloads = true }.padding(16.dp))
        }
        section("Library", "On your Android phone running Melo, or on another device running Unify, export a playlist as CSV, move the file to this phone and import it here.") {
            SettingRow("Import Playlist from CSV…", onClick = { model.importingPlaylist = true })
            HorizontalDivider(color = palette.separator)
            SettingRow(if (model.loadingLibraries) "Refreshing Playlists…" else "Refresh Playlists", onClick = {
                if (!model.loadingLibraries) scope.launch { model.refreshLibraries() }
            })
        }
        section("Library Sections", "Drag a section by its handle in the Library to move it, or touch and hold its title for a menu.") {
            val arranged = model.sidebarSections != de.arturschwarz.unify.core.SidebarSection.entries.toList()
            SettingRow("Order of the sections", if (arranged) "Your order" else "Default")
            HorizontalDivider(color = palette.separator)
            Text("Reset Order", color = if (arranged) MaterialTheme.colorScheme.primary else palette.secondary,
                modifier = Modifier.fillMaxWidth().clickable(enabled = arranged) { model.resetSidebarSections() }.padding(16.dp))
        }
        section("Listening History", "Kept on this phone only, to show what you played lately and most.") {
            SettingRow("Songs played", "${model.history.plays.size}")
            HorizontalDivider(color = palette.separator)
            Text("Clear History…", color = if (model.history.plays.isEmpty()) palette.secondary else MaterialTheme.colorScheme.error,
                modifier = Modifier.fillMaxWidth().clickable(enabled = model.history.plays.isNotEmpty()) { clearingHistory = true }.padding(16.dp))
        }
        section("Updates", "A new version is then downloaded in the background while Unify is open, except over mobile data. To install it, tap Restart at the top of this page.") {
            ToggleRow("Download new versions automatically", updates) {
                updates = it
                Prefs.setBool(Preferences.DOWNLOADS_UPDATES, it)
                if (it) Updater.checkSoon()
            }
        }
        section("About") {
            SettingRow("Version", BuildConfig.VERSION_NAME)
            HorizontalDivider(color = palette.separator)
            SettingRow("Show Introduction", onClick = { model.showOnboarding() })
        }
    }
    if (clearingHistory) Confirmation("Clear your listening history?", "Home forgets what you played. This cannot be undone.", "Clear History",
        onDismiss = { clearingHistory = false }) {
        clearingHistory = false
        model.history.clear()
    }
    if (removingDownloads) Confirmation("Remove all downloads?", "Every downloaded song is deleted from this phone. The playlists themselves stay.",
        "Remove All Downloads", onDismiss = { removingDownloads = false }) {
        removingDownloads = false
        Downloads.removeAll()
    }
}

/** The equalizer: on or off, a preset, and a slider for each band. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EqualizerScreen(onBack: () -> Unit) {
    val palette = Theme.palette
    var presetsShown by remember { mutableStateOf(false) }
    SettingsPage("Equalizer", onBack) {
        section(null) {
            ToggleRow("Equalizer", Equalizer.enabled) { Equalizer.turn(it) }
            HorizontalDivider(color = palette.separator)
            SettingRow("Preset", Equalizer.preset?.name ?: "Custom", onClick = { presetsShown = true })
        }
        section(null, "Shapes everything Unify plays: songs on this phone, downloads, and YouTube Music and SoundCloud streams.") {
            Row(Modifier.fillMaxWidth().height(260.dp).padding(vertical = 12.dp).alpha(if (Equalizer.enabled) 1f else 0.45f),
                horizontalArrangement = Arrangement.SpaceEvenly) {
                Equalizer.frequencies.forEachIndexed { band, frequency ->
                    Column(Modifier.weight(1f).fillMaxHeight(), horizontalAlignment = Alignment.CenterHorizontally) {
                        val gain = Equalizer.gains[band]
                        Text(gainLabel(gain), style = MaterialTheme.typography.labelSmall, color = palette.secondary, maxLines = 1)
                        val state = remember { androidx.compose.material3.SliderState(gain.toFloat(), 0, -12f..12f) }
                        LaunchedEffect(gain) { if (state.value != gain.toFloat()) state.value = gain.toFloat() }
                        // Positional: this release's parameter names are not those of its documentation.
                        VerticalSlider(state, { Equalizer.setGain(it.toDouble(), band) }, Modifier.weight(1f).width(32.dp), Equalizer.enabled, null, true,
                            SliderDefaults.colors())
                        Text(frequencyLabel(frequency), style = MaterialTheme.typography.labelSmall, color = palette.secondary, maxLines = 1)
                    }
                }
            }
            HorizontalDivider(color = palette.separator)
            Text("Set Every Band to 0 dB", color = if (Equalizer.preset == EqualizerPreset.flat) palette.secondary else palette.ink,
                modifier = Modifier.fillMaxWidth().clickable { Equalizer.apply(EqualizerPreset.flat) }.padding(16.dp))
        }
    }
    if (presetsShown) {
        AlertDialog(onDismissRequest = { presetsShown = false }, title = { Text("Preset") }, text = {
            LazyColumn {
                for (preset in EqualizerPreset.all) item {
                    Row(Modifier.fillMaxWidth().clickable {
                        Equalizer.apply(preset)
                        presetsShown = false
                    }.padding(vertical = 12.dp)) {
                        Text(preset.name, Modifier.weight(1f), color = if (Equalizer.preset == preset) palette.ink else palette.text)
                    }
                }
            }
        }, confirmButton = { TextButton(onClick = { presetsShown = false }) { Text("Done") } })
    }
}

private fun gainLabel(gain: Double): String = if (gain == 0.0) "0" else (if (gain > 0) "+" else "") + (if (gain % 1.0 == 0.0) "${gain.toInt()}" else "$gain")

private fun frequencyLabel(frequency: Double): String = if (frequency >= 1000) "${(frequency / 1000).toInt()}k" else "${frequency.toInt()}"

/** Signing in and out of each service. */
@Composable
fun AccountsScreen(onBack: () -> Unit) {
    val model = AppModel
    var signIn by remember { mutableStateOf<WebSignIn?>(null) }
    SettingsPage("Accounts", onBack) {
        section("Spotify", "Your library, playlists and search. Every track plays through its YouTube Music match.") {
            SpotifySignInRows { signIn = it }
        }
        section("YouTube Music", "Search and playback work without an account. Signing in adds your library playlists, and Unify uses your account to play the tracks YouTube refuses to play anonymously.") {
            val account = model.youtubeAccount
            if (account != null) SignedIn(account.name, account.handle, account.photoURL) { model.signOutYouTube() }
            else SettingRow("Sign in with Google…", onClick = { signIn = WebSignIn.google })
        }
        section("SoundCloud", "Search and playback work without an account. Signing in adds your likes, playlists and full Go+ streams.") {
            val account = model.soundCloudAccount
            if (account != null) SignedIn(account.name, account.permalink, account.photoURL) { model.signOutSoundCloud() }
            else SettingRow("Sign in to SoundCloud…", onClick = { signIn = WebSignIn.soundCloud })
        }
    }
    signIn?.let { kind -> SignInSheet(kind) { signIn = null } }
}

@Composable
private fun SignedIn(name: String, detail: String, photo: String?, signOut: () -> Unit) {
    Row(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        SubcomposeAsyncImage(photo, null, contentScale = ContentScale.Crop, modifier = Modifier.size(36.dp).clip(CircleShape),
            error = { Icon(Symbols.Person, null) })
        Column(Modifier.padding(start = 12.dp)) {
            Text(name)
            if (detail.isNotEmpty()) Text(detail, style = MaterialTheme.typography.bodySmall, color = Theme.palette.secondary)
        }
    }
    HorizontalDivider(color = Theme.palette.separator)
    Text("Sign Out", color = MaterialTheme.colorScheme.error, modifier = Modifier.fillMaxWidth().clickable(onClick = signOut).padding(16.dp))
}

/** Spotify's sign-in: through Google in a browser, or with an email code or password. */
@Composable
fun SpotifySignInRows(onWeb: (WebSignIn) -> Unit) {
    val model = AppModel
    val palette = Theme.palette
    var showManual by remember { mutableStateOf(false) }
    var usePassword by remember { mutableStateOf(false) }
    var email by remember { mutableStateOf("") }
    var username by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    val user = model.spotifyUser
    if (user != null) {
        val profile = model.spotifyProfile?.takeIf { it.username == user }
        SignedIn(profile?.displayName ?: user, "", profile?.imageURL) { model.signOutSpotify() }
        return
    }
    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        when (val state = model.spotifySignIn) {
            is AppModel.SpotifySignIn.AwaitingCode -> {
                Text("Spotify sent a ${state.length}-digit code to your email address.")
                OutlinedTextField(code, { code = it }, label = { Text("Code") }, singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.fillMaxWidth())
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = {
                        model.submitSpotifyCode(code)
                        code = ""
                    }, enabled = code.isNotBlank()) {
                        Text("Continue")
                    }
                    TextButton(onClick = { model.cancelSpotifySignIn() }) { Text("Cancel") }
                }
            }
            AppModel.SpotifySignIn.Working -> Row(verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                Text("Signing in…", modifier = Modifier.padding(start = 10.dp))
            }
            else -> {
                (state as? AppModel.SpotifySignIn.Failed)?.let { Text(it.message, color = MaterialTheme.colorScheme.error) }
                Button(onClick = { onWeb(WebSignIn.spotifyGoogle) }, modifier = Modifier.fillMaxWidth()) { Text("Continue with Google…") }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Use an email code or password instead", Modifier.weight(1f))
                    Switch(showManual, { showManual = it })
                }
                if (showManual) {
                    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                        SegmentedButton(!usePassword, { usePassword = false }, SegmentedButtonDefaults.itemShape(0, 2)) { Text("Email code") }
                        SegmentedButton(usePassword, { usePassword = true }, SegmentedButtonDefaults.itemShape(1, 2)) { Text("Password") }
                    }
                    if (usePassword) {
                        OutlinedTextField(username, { username = it }, label = { Text("Email or username") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                        OutlinedTextField(password, { password = it }, label = { Text("Password") }, singleLine = true,
                            visualTransformation = PasswordVisualTransformation(), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                            modifier = Modifier.fillMaxWidth())
                        OutlinedButton(onClick = {
                            model.signInSpotify(username.trim(), password)
                            password = ""
                        }, enabled = username.isNotBlank() && password.isNotEmpty()) { Text("Sign In") }
                    } else {
                        OutlinedTextField(email, { email = it }, label = { Text("Email address") }, singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email), modifier = Modifier.fillMaxWidth())
                        OutlinedButton(onClick = {
                            code = ""
                            model.signInSpotify(email.trim())
                        }, enabled = email.contains("@")) { Text("Send Code") }
                    }
                }
            }
        }
    }
}
