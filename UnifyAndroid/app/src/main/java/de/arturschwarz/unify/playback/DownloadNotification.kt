package de.arturschwarz.unify.playback

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.compose.runtime.snapshotFlow
import de.arturschwarz.unify.MainActivity
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/**
 * The notification while songs download: which playlist, how many of its songs are here and a bar of
 * how far it has got. It follows the downloads (at most about once a second, as Android drops faster
 * updates) and goes away once no song is being read: done, paused or cancelled.
 */
object DownloadNotification {
    private const val CHANNEL = "downloads"
    private const val ID = 7302

    /** What the notification shows; none while nothing downloads. */
    data class Status(val title: String, val done: Int, val total: Int, val percent: Int)

    /** The downloads as the notification tells them: the lists that have songs being read now, together. */
    fun status(): Status? {
        val lists = Downloads.collections.filter { Downloads.isDownloading(it.id) }
        if (lists.isEmpty()) return null
        val counts = lists.mapNotNull { Downloads.progress(it.id) }
        val total = counts.sumOf { it.second }
        val done = counts.sumOf { it.first }
        val weighted = lists.sumOf { Downloads.fraction(it.id) * (Downloads.progress(it.id)?.second ?: 0) }
        val title = if (lists.size == 1) "Downloading “${lists[0].item.title}”" else "Downloading ${lists.size} playlists"
        return Status(title, done, total, if (total > 0) (weighted / total * 100).roundToInt().coerceIn(0, 100) else 0)
    }

    fun start(context: Context) {
        val app = context.applicationContext
        MainScope().launch {
            snapshotFlow { status() }.distinctUntilChanged().conflate().collect { status ->
                show(app, status)
                if (status != null) delay(1_000)
            }
        }
    }

    private fun show(context: Context, status: Status?) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (status == null) {
            manager.cancel(ID)
            return
        }
        if (!manager.areNotificationsEnabled()) return
        // Quiet: it changes all the time and needs nothing from the listener.
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Downloads", NotificationManager.IMPORTANCE_LOW))
        val open = Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val tap = PendingIntent.getActivity(context, ID, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = Notification.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(status.title)
            .setContentText("${status.done} of ${status.total} songs · ${status.percent}%")
            .setProgress(100, status.percent, false)
            .setContentIntent(tap)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            // Each update starts this again: if the app is ended mid-download, the notification does not stay behind.
            .setTimeoutAfter(120_000)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .build()
        runCatching { manager.notify(ID, notification) }
    }
}
