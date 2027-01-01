package de.arturschwarz.unify

import android.app.Application
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import androidx.compose.runtime.snapshots.Snapshot
import coil.ImageLoader
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import coil.ImageLoaderFactory
import coil.disk.DiskCache
import coil.memory.MemoryCache
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.core.Unify
import de.arturschwarz.unify.playback.DownloadNotification
import de.arturschwarz.unify.playback.Player
import de.arturschwarz.unify.playback.Sonos

class UnifyApplication : Application(), ImageLoaderFactory {
    override fun onCreate() {
        super.onCreate()
        Unify.start(this)
        startSnapshotNotifications()
        Player.start()
        AppModel.load()
        DownloadNotification.start(this)
        // The phone may end the app without notice once it is in the background: the song is kept on the way there.
        ProcessLifecycleOwner.get().lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) = Sonos.look()

            override fun onStop(owner: LifecycleOwner) {
                Player.saveResume()
                Sonos.rest()
            }
        })
    }

    /**
     * State changes reach whoever follows them (the car's lists) also while no screen is shown: Compose
     * sends these notifications only while its interface runs.
     */
    private fun startSnapshotNotifications() {
        val changes = Channel<Unit>(Channel.CONFLATED)
        Snapshot.registerGlobalWriteObserver { changes.trySend(Unit) }
        MainScope().launch { for (change in changes) Snapshot.sendApplyNotifications() }
    }

    /** Covers are kept on disk, so lists show them at once and downloaded playlists show them offline. */
    override fun newImageLoader(): ImageLoader = ImageLoader.Builder(this)
        .memoryCache { MemoryCache.Builder(this).maxSizePercent(0.2).build() }
        .diskCache { DiskCache.Builder().directory(cacheDir.resolve("artwork")).maxSizeBytes(400L * 1024 * 1024).build() }
        .crossfade(true)
        .respectCacheHeaders(false)
        .build()
}
