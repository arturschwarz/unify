package de.arturschwarz.unify.ui

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.core.firstMatch
import de.arturschwarz.unify.core.parseJSONObject
import de.arturschwarz.unify.core.str
import de.arturschwarz.unify.spotify.SpotifyGoogle
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.net.URLEncoder
import java.util.UUID

/**
 * A service's own sign-in, in a browser inside Unify with an address bar, back, forward and reload.
 * Unify never sees the password: for Google and SoundCloud it reads the session the page leaves in its
 * own cookies; for Spotify it captures the code and ID token Google returns and sends them to Login5.
 * The browser has a profile of its own, emptied before and after, so no other session is reused.
 */
enum class WebSignIn(val title: String) {
    spotifyGoogle("Sign in to Spotify"), google("Sign in to YouTube Music"), soundCloud("Sign in to SoundCloud");

    val start: String
        get() = when (this) {
            spotifyGoogle -> SpotifyGoogle.authorizationURL(UUID.randomUUID().toString(), UUID.randomUUID().toString())
            google -> "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true" +
                "&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F"
            soundCloud -> "https://soundcloud.com/signin"
        }
}

private const val PROFILE = "unify.signin"
private const val MUSIC_HOST = "music.youtube.com"
private val youtubeHomes = setOf("www.youtube.com", "m.youtube.com", "youtube.com")
private const val CONFIG_READY = "(function(){try{return !!ytcfg.get('VISITOR_DATA')}catch(e){return false}})()"
private const val READ_CONFIG = "(function(){try{return JSON.stringify({v:ytcfg.get('VISITOR_DATA')||'',d:ytcfg.get('DATASYNC_ID')||''})}catch(e){return '{}'}})()"
/** The YouTube page is only there to sign in: its own player stays silent and hidden. */
private const val HIDE_PLAYER = "(function(){try{document.querySelectorAll('video,audio').forEach(function(m){m.pause()});" +
    "if(!document.getElementById('unify-hide')){var s=document.createElement('style');s.id='unify-hide';" +
    "s.textContent='ytmusic-player-bar,ytmusic-player-page,#player-bar-background{display:none!important}';document.head.appendChild(s)}}catch(e){}})()"

private fun cookies(view: WebView?): CookieManager =
    if (view != null && WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) WebViewCompat.getProfile(view).cookieManager
    else CookieManager.getInstance()

@SuppressLint("SetJavaScriptEnabled")
@Composable
fun SignInSheet(kind: WebSignIn, onClose: () -> Unit) {
    val palette = Theme.palette
    val scope = rememberCoroutineScope()
    var view by remember { mutableStateOf<WebView?>(null) }
    var address by remember { mutableStateOf("") }
    var secure by remember { mutableStateOf(true) }
    var loading by remember { mutableStateOf(false) }
    var canBack by remember { mutableStateOf(false) }
    var canForward by remember { mutableStateOf(false) }
    var connecting by remember { mutableStateOf(false) }
    var finished by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    fun handle(session: suspend () -> Unit) {
        if (connecting) return
        connecting = true
        finished = true
        error = null
        scope.launch {
            try {
                session()
                onClose()
            } catch (failure: Exception) {
                error = "The account could not be opened: ${failure.message}"
                connecting = false
                finished = false
            }
        }
    }

    // The sites are single-page apps: the session can land without a page load, so it is looked for on a timer.
    LaunchedEffect(view) {
        val web = view ?: return@LaunchedEffect
        var sentToMusic = false
        var tokenSeenAt: Long? = null
        while (true) {
            delay(700)
            if (finished || kind == WebSignIn.spotifyGoogle) continue
            val host = runCatching { android.net.Uri.parse(web.url ?: "").host }.getOrNull() ?: ""
            when (kind) {
                WebSignIn.google -> {
                    if (host == MUSIC_HOST) web.evaluateJavascript(HIDE_PLAYER, null)
                    // The cookies music.youtube.com receives: those of youtube.com and of music.youtube.com itself.
                    val header = cookies(web).getCookie("https://$MUSIC_HOST") ?: continue
                    if (!header.contains("SAPISID=") && !header.contains("__Secure-3PAPISID=")) continue
                    if (host in youtubeHomes) {
                        // Google may end the sign-in on www.youtube.com: the session is there, music.youtube.com reads it.
                        if (!sentToMusic) {
                            sentToMusic = true
                            web.loadUrl("https://$MUSIC_HOST")
                        }
                        continue
                    }
                    if (host != MUSIC_HOST) continue
                    web.evaluateJavascript(CONFIG_READY) { ready ->
                        if (ready != "true" || finished) return@evaluateJavascript
                        web.evaluateJavascript(READ_CONFIG) { result ->
                            if (finished) return@evaluateJavascript
                            val text = runCatching { org.json.JSONArray("[$result]").getString(0) }.getOrNull() ?: "{}"
                            val config = runCatching { parseJSONObject(text) }.getOrNull()
                            handle { AppModel.connectYouTube(header, config?.str("v"), config?.str("d")) }
                        }
                    }
                }
                WebSignIn.soundCloud -> {
                    val jar = cookies(web)
                    val all = listOf("https://soundcloud.com", "https://secure.soundcloud.com", "https://m.soundcloud.com", "https://api-auth.soundcloud.com")
                        .mapNotNull { jar.getCookie(it) }.joinToString("; ")
                    val token = all.firstMatch("(?:^|; )oauth_token=([^;]+)")?.get(1)?.takeIf { it.isNotEmpty() } ?: continue
                    val refresh = all.firstMatch("(?:^|; )oauth_refresh_token=([^;]+)")?.get(1)?.takeIf { it.isNotEmpty() }
                    // Both come from one answer: the refresh cookie is waited for a moment once the access token is there.
                    val seen = tokenSeenAt ?: System.currentTimeMillis().also { tokenSeenAt = it }
                    if (refresh == null && System.currentTimeMillis() - seen < 3000) continue
                    handle { AppModel.connectSoundCloud(token, refresh) }
                }
                else -> {}
            }
        }
    }

    DisposableEffect(Unit) {
        onDispose {
            view?.let { web ->
                cookies(web).removeAllCookies(null)
                web.stopLoading()
                web.destroy()
            }
        }
    }

    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Column(Modifier.fillMaxSize().background(palette.background).windowInsetsPadding(WindowInsets.safeDrawing)) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = { view?.goBack() }, enabled = canBack) { Icon(Symbols.ArrowBack, "Back") }
                IconButton(onClick = { view?.goForward() }, enabled = canForward) { Icon(Symbols.ArrowForward, "Forward") }
                IconButton(onClick = { if (loading) view?.stopLoading() else view?.reload() }) {
                    Icon(if (loading) Symbols.Close else Symbols.Refresh, if (loading) "Stop" else "Reload")
                }
                Row(Modifier.weight(1f).background(palette.card, RoundedCornerShape(8.dp)).padding(horizontal = 8.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Icon(if (secure) Symbols.Lock else Symbols.Language, null, tint = palette.secondary, modifier = Modifier.size(14.dp))
                    BasicTextField(address, { address = it }, singleLine = true, textStyle = TextStyle(color = palette.text, fontSize = MaterialTheme.typography.bodySmall.fontSize),
                        cursorBrush = SolidColor(palette.ink), keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                        keyboardActions = KeyboardActions(onGo = { view?.loadUrl(addressURL(address)) }),
                        modifier = Modifier.padding(start = 6.dp).fillMaxWidth())
                }
                if (connecting) CircularProgressIndicator(Modifier.padding(start = 8.dp).size(18.dp), strokeWidth = 2.dp, color = palette.ink)
                TextButton(onClick = onClose) { Text("Cancel", color = palette.ink) }
            }
            error?.let {
                Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.error.copy(alpha = 0.08f)).padding(horizontal = 12.dp, vertical = 6.dp))
            }
            HorizontalDivider(color = palette.separator)
            Box(Modifier.weight(1f)) {
                AndroidView(factory = { context ->
                    WebView(context).apply {
                        if (WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
                            ProfileStore.getInstance().getOrCreateProfile(PROFILE)
                            WebViewCompat.setProfile(this, PROFILE)
                        }
                        // A clean start: no other account's session is reused.
                        cookies(this).removeAllCookies(null)
                        settings.javaScriptEnabled = true
                        settings.domStorageEnabled = true
                        settings.mediaPlaybackRequiresUserGesture = true
                        // Google turns embedded browsers away: the page is shown as Chrome would show it.
                        settings.userAgentString = WebSettings.getDefaultUserAgent(context).replace("; wv", "").replace(Regex("Version/[\\d.]+ "), "")
                        CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
                        webViewClient = object : WebViewClient() {
                            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                                if (kind != WebSignIn.spotifyGoogle || finished) return false
                                // Google's redirect back to Spotify carries the code and ID token: caught before it loads.
                                val redirect = SpotifyGoogle.redirect(request.url.toString()) ?: return false
                                if (redirect.code != null || redirect.idToken != null) {
                                    handle { AppModel.connectSpotifyGoogle(redirect.code, redirect.idToken) }
                                } else {
                                    error = "Google did not sign in: ${redirect.error}"
                                }
                                return true
                            }

                            override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
                                loading = true
                                sync(view, url)
                                // A redirect that loads as a page still carries the sign-in.
                                if (kind == WebSignIn.spotifyGoogle && !finished && url != null) {
                                    SpotifyGoogle.redirect(url)?.let { redirect ->
                                        view.stopLoading()
                                        if (redirect.code != null || redirect.idToken != null) handle { AppModel.connectSpotifyGoogle(redirect.code, redirect.idToken) }
                                    }
                                }
                            }

                            override fun onPageFinished(view: WebView, url: String?) {
                                loading = false
                                sync(view, url)
                            }

                            private fun sync(view: WebView, url: String?) {
                                canBack = view.canGoBack()
                                canForward = view.canGoForward()
                                if (!url.isNullOrEmpty()) {
                                    address = url
                                    secure = url.startsWith("https://")
                                }
                            }
                        }
                        loadUrl(kind.start)
                        view = this
                    }
                }, modifier = Modifier.fillMaxSize())
            }
        }
    }
}

/** What was typed in the address bar: an address, with https:// added, or plain words as a search. */
private fun addressURL(text: String): String {
    val typed = text.trim()
    if (typed.contains(" ") || !typed.contains(".")) return "https://www.google.com/search?q=" + URLEncoder.encode(typed, "UTF-8")
    return if (typed.contains("://")) typed else "https://$typed"
}
