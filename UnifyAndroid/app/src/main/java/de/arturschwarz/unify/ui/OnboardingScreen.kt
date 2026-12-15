package de.arturschwarz.unify.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.R
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.core.MusicSource
import kotlinx.coroutines.launch

private val features = listOf(
    Triple(R.drawable.sym_search, "One search", "Find songs on every service and on your phone at once."),
    Triple(R.drawable.sym_auto_awesome, "A Home that knows you", "Your top artists, what's on repeat and new music from the artists you love."),
    Triple(R.drawable.sym_download_for_offline_filled, "Listen offline", "Download any playlist and take it with you."),
    Triple(R.drawable.sym_tune, "Sound your way", "A ten-band equalizer and smooth transitions between songs."),
    Triple(R.drawable.sym_smart_display, "Music videos", "Switch a song to its music video with one tap."),
    Triple(R.drawable.sym_lock, "Private by design", "Your history and playlists stay on this phone."),
)

/** The introduction at the first launch: what Unify is, what it does, and signing in to the services. */
@Composable
fun OnboardingScreen() {
    val palette = Theme.palette
    val pager = rememberPagerState { 3 }
    val scope = rememberCoroutineScope()
    var signIn by remember { mutableStateOf<WebSignIn?>(null) }
    var spotifyChoices by remember { mutableStateOf(false) }
    BackHandler { if (pager.currentPage > 0) scope.launch { pager.animateScrollToPage(pager.currentPage - 1) } else AppModel.finishOnboarding() }
    Column(Modifier.fillMaxSize().background(palette.background).clickable(enabled = false) {}.windowInsetsPadding(WindowInsets.safeDrawing)) {
        HorizontalPager(pager, Modifier.weight(1f)) { page ->
            when (page) {
                0 -> Welcome()
                1 -> Features()
                else -> Accounts(onSpotify = { spotifyChoices = true }, onWeb = { signIn = it })
            }
        }
        Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.Center) {
            repeat(3) { index ->
                Box(Modifier.padding(4.dp).size(8.dp).clip(CircleShape).background(if (index == pager.currentPage) palette.ink else palette.separator))
            }
        }
        Button(
            onClick = { if (pager.currentPage < 2) scope.launch { pager.animateScrollToPage(pager.currentPage + 1) } else AppModel.finishOnboarding() },
            modifier = Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 12.dp).height(52.dp),
        ) {
            Text(if (pager.currentPage < 2) "Continue" else if (AppModel.hasAccount) "Start Listening" else "Not Now", fontWeight = FontWeight.SemiBold)
        }
    }
    signIn?.let { SignInSheet(it) { signIn = null } }
    if (spotifyChoices) {
        // Signed in meanwhile: the choices close by themselves.
        LaunchedEffect(AppModel.spotifyUser) { if (AppModel.spotifyUser != null) spotifyChoices = false }
        AlertDialog(
            onDismissRequest = { spotifyChoices = false },
            title = { Text("Sign in to Spotify") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    Text("Choose how you sign in. Unify never sees your Google password.", color = palette.secondary)
                    SpotifySignInRows {
                        spotifyChoices = false
                        signIn = it
                    }
                }
            },
            confirmButton = { TextButton(onClick = { spotifyChoices = false }) { Text("Close") } },
        )
    }
}

@Composable
private fun Welcome() {
    val palette = Theme.palette
    Column(Modifier.fillMaxSize().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Image(painterResource(R.drawable.unify_logo), null, modifier = Modifier.size(140.dp).clip(RoundedCornerShape(32.dp)))
        Spacer(Modifier.height(28.dp))
        Text("Welcome to Unify", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
        Text("All your music. One app.", style = MaterialTheme.typography.titleMedium, color = palette.ink, modifier = Modifier.padding(top = 8.dp))
        Text("Your playlists and likes from Spotify, YouTube Music and SoundCloud, side by side with the music on your phone.",
            textAlign = TextAlign.Center, color = palette.secondary, modifier = Modifier.padding(top = 16.dp))
    }
}

@Composable
private fun Features() {
    val palette = Theme.palette
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 28.dp), verticalArrangement = Arrangement.spacedBy(22.dp)) {
        Text("Made for listening", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 24.dp))
        for ((icon, title, text) in features) {
            Row(verticalAlignment = Alignment.Top) {
                Icon(painterResource(icon), null, tint = palette.ink, modifier = Modifier.size(30.dp))
                Column(Modifier.padding(start = 16.dp)) {
                    Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text(text, color = palette.secondary)
                }
            }
        }
    }
}

@Composable
private fun Accounts(onSpotify: () -> Unit, onWeb: (WebSignIn) -> Unit) {
    val model = AppModel
    val palette = Theme.palette
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text("Bring your music along", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 24.dp))
        Text("Sign in to see your playlists and likes. It's optional: YouTube Music and SoundCloud search and play without an account, and you can sign in any time in Settings.",
            color = palette.secondary)
        Card(MusicSource.spotify, "Your playlists, Liked Songs and mixes made for you.",
            model.spotifyUser?.let { model.spotifyProfile?.displayName ?: it }, onSpotify)
        Card(MusicSource.youtubeMusic, "Your library, Liked Music and suggestions picked for you.", model.youtubeAccount?.name) { onWeb(WebSignIn.google) }
        Card(MusicSource.soundCloud, "Your likes, playlists and full Go+ streams.", model.soundCloudAccount?.name) { onWeb(WebSignIn.soundCloud) }
    }
}

@Composable
private fun Card(source: MusicSource, text: String, signedInAs: String?, connect: () -> Unit) {
    val palette = Theme.palette
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(palette.card).padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(40.dp).clip(CircleShape).background(sourceColor(source)), contentAlignment = Alignment.Center) {
            sourceLogo(source)?.let { Image(painterResource(it), null, colorFilter = ColorFilter.tint(Color.White), modifier = Modifier.size(24.dp)) }
        }
        Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
            Text(source.label, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(signedInAs?.let { "Signed in as $it" } ?: text, color = palette.secondary, style = MaterialTheme.typography.bodySmall)
        }
        if (signedInAs != null) Icon(Symbols.CheckCircle, "Connected", tint = palette.ink)
        else OutlinedButton(onClick = connect) { Text("Sign In", color = palette.ink) }
    }
}
