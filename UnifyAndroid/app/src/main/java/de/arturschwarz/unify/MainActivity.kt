package de.arturschwarz.unify

import android.Manifest
import android.app.SearchManager
import android.content.Intent
import android.provider.MediaStore
import android.content.ComponentName
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import de.arturschwarz.unify.app.CarContent
import de.arturschwarz.unify.app.UpdateNotice
import de.arturschwarz.unify.app.Updater
import kotlinx.coroutines.launch
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.playback.PlaybackService
import de.arturschwarz.unify.ui.RootScreen
import de.arturschwarz.unify.ui.UnifyTheme

class MainActivity : ComponentActivity() {
    private var controller: ListenableFuture<MediaController>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(statusBarStyle = SystemBarStyle.auto(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT))
        AppModel.start()
        Updater.start(this)
        if (savedInstanceState == null) playSearch(intent)
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            // The playing song's controls live in a notification.
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        }
        setContent {
            UnifyTheme { RootScreen() }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        playSearch(intent)
    }

    private fun playSearch(intent: Intent) {
        if (intent.action == MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH) {
            val query = intent.getStringExtra(SearchManager.QUERY).orEmpty()
            AppModel.scope.launch { CarContent.playSearch(query) }
        }
    }

    override fun onStart() {
        super.onStart()
        visible = true
        // Coming to the front: a release may have come out, and the notice of an update just installed is done.
        Updater.checkSoon()
        UpdateNotice.dismiss(this)
        // Connected to the session, the service keeps the music going once the app is left.
        controller = MediaController.Builder(this, SessionToken(this, ComponentName(this, PlaybackService::class.java))).buildAsync()
    }

    override fun onStop() {
        visible = false
        controller?.let(MediaController::releaseFuture)
        controller = null
        super.onStop()
    }

    companion object {
        /** Whether the app's screen can be seen: unseen, the music video is paused. */
        var visible by mutableStateOf(false)
            private set
    }
}
