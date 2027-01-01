package de.arturschwarz.unify.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import de.arturschwarz.unify.BuildConfig
import de.arturschwarz.unify.MainActivity
import de.arturschwarz.unify.R
import de.arturschwarz.unify.core.Http
import de.arturschwarz.unify.core.Preferences
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.objects
import de.arturschwarz.unify.core.parseJSONObject
import de.arturschwarz.unify.core.str
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

/** A release of Unify on GitHub: its version, its notes and the APK to install it from. */
@Serializable
data class UnifyRelease(
    val version: String,
    val notes: String,
    val apkURL: String,
    val apkName: String,
    /** The APK's SHA-256, as the release notes give it. */
    val sha256: String? = null,
)

/** Where an update stands: what the profile picture's badge and the banner in Settings show. */
sealed interface UpdateState {
    /** Up to date, or not known yet. */
    data object None : UpdateState
    data class Available(val release: UnifyRelease) : UpdateState
    data class Downloading(val release: UnifyRelease, val fraction: Float) : UpdateState
    /** Downloaded and checked: the APK waits for a restart. [problem] tells why the last install did not happen. */
    data class Ready(val release: UnifyRelease, val apk: File, val problem: String? = null) : UpdateState
    /** Handed to Android, which asks for a confirmation, installs it and starts Unify again. */
    data class Installing(val release: UnifyRelease, val apk: File) : UpdateState
    data class Failed(val release: UnifyRelease, val message: String) : UpdateState
}

val UpdateState.release: UnifyRelease?
    get() = when (this) {
        UpdateState.None -> null
        is UpdateState.Available -> release
        is UpdateState.Downloading -> release
        is UpdateState.Ready -> release
        is UpdateState.Installing -> release
        is UpdateState.Failed -> release
    }

class UpdateFailure(message: String) : Exception(message)

/**
 * Finding, downloading and installing new versions of Unify from its GitHub releases, as the Mac app
 * does. Nothing is installed that is not the release's own APK (its SHA-256 as the notes give it),
 * Unify at that version, signed with the same key as the app running.
 */
object Updater {
    const val REPOSITORY = "arturschwarz/unify"
    private const val CHECK_INTERVAL = 6 * 60 * 60 * 1000L
    /** The release downloaded and not installed yet, so that it is still ready after a restart. */
    private const val READY_KEY = "update.ready"

    var state: UpdateState by mutableStateOf(UpdateState.None)
        private set

    val currentVersion: String get() = BuildConfig.VERSION_NAME

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private lateinit var context: Context
    private var started = false
    /** A check under way: another is not started beside it. */
    private var checking = false
    /** The version last downloaded without being asked for, and when it was tried. */
    private var tried: Pair<String, Long>? = null
    /**
     * The latest release as GitHub last gave it, with its ETag. Asked again with it, an unchanged release
     * answers 304, which GitHub does not count against the hourly limit for requests without an account.
     */
    private var latest: Pair<JSONObject, String>? = null

    /** For the APK only: GitHub hands it on to its download host, where no credentials go. */
    private val downloads: OkHttpClient by lazy {
        OkHttpClient.Builder().connectTimeout(20, TimeUnit.SECONDS).readTimeout(30, TimeUnit.SECONDS)
            .followRedirects(true).followSslRedirects(true).build()
    }

    private val userAgent: String get() = "Unify/$currentVersion (Android)"

    /** Shows the update that waits from an earlier launch, then checks for updates now and every few hours. */
    fun start(context: Context) {
        if (started) return
        started = true
        this.context = context.applicationContext
        checking = true
        scope.launch {
            try {
                restore()
            } finally {
                checking = false
            }
            while (true) {
                check()
                delay(CHECK_INTERVAL)
            }
        }
    }

    /**
     * An update downloaded before Unify was closed is ready again, without asking GitHub. What else is left
     * of downloads is cleared away.
     */
    private suspend fun restore() {
        val release = Prefs.value(UnifyRelease.serializer(), READY_KEY)
        val kept = withContext(Dispatchers.IO) {
            // Where versions up to 3.0.1 kept them.
            File(context.cacheDir, "Updates").deleteRecursively()
            (release != null && UpdateRules.isKept(release, apk(release), currentVersion)).also { if (!it) folder().deleteRecursively() }
        }
        if (release != null && kept) state = UpdateState.Ready(release, apk(release)) else Prefs.remove(READY_KEY)
    }

    /** Checks once, without waiting for it: when Unify comes to the front, a song starts or Home is refreshed. */
    fun checkSoon() {
        if (started) scope.launch { check() }
    }

    // Checking

    /**
     * Asks GitHub for the latest release. A newer one shows the update, also in place of an older one that
     * waits for a restart; a check that fails changes nothing.
     */
    suspend fun check() {
        askForRelease()
        // By itself, if that is chosen in Settings, and not over mobile data.
        val release = (state as? UpdateState.Available)?.release ?: return
        val now = System.currentTimeMillis()
        if (!Prefs.bool(Preferences.DOWNLOADS_UPDATES) || !UpdateRules.triesByItself(release.version, tried, now)) return
        if (context.getSystemService(ConnectivityManager::class.java).isActiveNetworkMetered) return
        tried = release.version to now
        download(byItself = true)
    }

    private suspend fun askForRelease() {
        if (checking || state is UpdateState.Downloading || state is UpdateState.Installing) return
        checking = true
        try {
            val json = latestRelease() ?: return
            val release = UpdateRules.release(json) ?: return
            if (!UpdateRules.isNewer(release.version, currentVersion)) return
            when (val current = state) {
                // Started while GitHub was asked.
                is UpdateState.Downloading, is UpdateState.Installing -> return
                is UpdateState.Ready -> if (!UpdateRules.isNewer(release.version, current.release.version)) return
                is UpdateState.Failed -> if (current.release == release) return
                is UpdateState.Available, UpdateState.None -> {}
            }
            state = UpdateState.Available(release)
        } finally {
            checking = false
        }
    }

    /** The latest release, from GitHub or, when it answers that nothing changed, as last read. */
    private suspend fun latestRelease(): JSONObject? {
        val headers = mutableMapOf("Accept" to "application/vnd.github+json", "User-Agent" to userAgent, "X-GitHub-Api-Version" to "2022-11-28")
        latest?.let { headers["If-None-Match"] = it.second }
        val (status, body, response) = try {
            Http.raw(Http.request("https://api.github.com/repos/$REPOSITORY/releases/latest", headers = headers), "Update check")
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            return null
        }
        return when (status) {
            304 -> latest?.first
            200 -> runCatching { parseJSONObject(body) }.getOrNull()?.also { json ->
                response.header("ETag")?.let { latest = json to it }
            }
            else -> null
        }
    }

    // Downloading

    /**
     * Downloads the release's APK and checks it, ready for a restart. A download that Unify started
     * [byItself] fails quietly: the update is offered as before.
     */
    fun download(byItself: Boolean = false) {
        val release = when (val current = state) {
            is UpdateState.Available -> current.release
            is UpdateState.Failed -> current.release
            else -> return
        }
        state = UpdateState.Downloading(release, 0f)
        Prefs.remove(READY_KEY)
        scope.launch {
            state = try {
                val apk = withContext(Dispatchers.IO) {
                    fetch(release) { fraction ->
                        scope.launch {
                            if ((state as? UpdateState.Downloading)?.release == release) state = UpdateState.Downloading(release, fraction)
                        }
                    }
                }
                Prefs.setValue(UnifyRelease.serializer(), READY_KEY, release)
                UpdateState.Ready(release, apk)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                if (byItself) UpdateState.Available(release) else UpdateState.Failed(release, failure.message ?: "The update could not be downloaded.")
            }
        }
    }

    /** Downloads [release]'s APK, checks it against the SHA-256 of the notes and checks what it is. */
    private fun fetch(release: UnifyRelease, progress: (Float) -> Unit): File {
        val expected = release.sha256 ?: throw UpdateFailure("The release does not say how to check its download.")
        val folder = folder().apply { deleteRecursively(); mkdirs() }
        val partial = File(folder, release.apkName + ".part")
        val digest = MessageDigest.getInstance("SHA-256")
        val request = Request.Builder().url(release.apkURL).header("User-Agent", userAgent).build()
        downloads.newCall(request).execute().use { response ->
            if (response.code != 200 || response.request.url.scheme != "https") throw UpdateFailure("GitHub did not give the update.")
            val body = response.body ?: throw UpdateFailure("GitHub did not give the update.")
            val total = body.contentLength()
            var read = 0L
            var shown = -1
            body.byteStream().use { input ->
                partial.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count)
                        digest.update(buffer, 0, count)
                        read += count
                        if (total > 0) {
                            val percent = (read * 100 / total).toInt()
                            if (percent != shown) {
                                shown = percent
                                progress(read.toFloat() / total)
                            }
                        }
                    }
                }
            }
        }
        // The APK the release names, and no other.
        if (UpdateRules.hex(digest.digest()) != expected) {
            partial.delete()
            throw UpdateFailure("The download is not the release's APK.")
        }
        checkPackage(partial, release.version)
        val apk = apk(release)
        if (!partial.renameTo(apk)) throw UpdateFailure("The update could not be kept on this phone.")
        return apk
    }

    /** Checks that the APK at [file] is Unify at [version], signed with the same key as the app running. */
    private fun checkPackage(file: File, version: String) {
        val manager = context.packageManager
        val archive = archiveInfo(manager, file) ?: throw UpdateFailure("The download is not an app Android can read.")
        if (archive.packageName != context.packageName || archive.versionName != version) {
            file.delete()
            throw UpdateFailure("The download is not Unify $version.")
        }
        val running = signers(installedInfo(manager))
        val update = signers(archive)
        if (running.isEmpty() || update.isEmpty() || running != update) {
            file.delete()
            throw UpdateFailure("The update is not signed with the same key as this copy of Unify. Install it from GitHub by hand.")
        }
    }

    private fun archiveInfo(manager: PackageManager, file: File): PackageInfo? =
        if (Build.VERSION.SDK_INT >= 33) {
            manager.getPackageArchiveInfo(file.path, PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong()))
        } else {
            @Suppress("DEPRECATION") manager.getPackageArchiveInfo(file.path, PackageManager.GET_SIGNING_CERTIFICATES)
        }

    private fun installedInfo(manager: PackageManager): PackageInfo =
        if (Build.VERSION.SDK_INT >= 33) {
            manager.getPackageInfo(context.packageName, PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong()))
        } else {
            @Suppress("DEPRECATION") manager.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
        }

    /** The SHA-256 of each certificate an app is signed with. */
    private fun signers(info: PackageInfo): Set<String> {
        val signing = info.signingInfo ?: return emptySet()
        val certificates = if (signing.hasMultipleSigners()) signing.apkContentsSigners else signing.signingCertificateHistory
        return certificates.orEmpty().map { UpdateRules.hex(MessageDigest.getInstance("SHA-256").digest(it.toByteArray())) }
            .let { if (signing.hasMultipleSigners()) it.toSet() else setOfNotNull(it.lastOrNull()) }
    }

    /** Not in the cache: Android may clear that before the update is installed. */
    private fun folder(): File = File(context.noBackupFilesDir, "Updates")

    private fun apk(release: UnifyRelease): File = File(folder(), "Unify-${release.version}.apk")

    // Installing

    /** Whether Android lets Unify install updates: allowed once, in a page of the system's settings. */
    fun canInstall(context: Context): Boolean = context.packageManager.canRequestPackageInstalls()

    /**
     * Hands the downloaded APK to Android, which asks for a confirmation, installs it and closes Unify;
     * Unify then starts again ([UpdateRestartReceiver]). Without leave to install apps, the settings
     * page that gives it opens first.
     */
    fun installAndRestart(context: Context) {
        val ready = state as? UpdateState.Ready ?: return
        if (!canInstall(context)) {
            state = ready.copy(problem = "Allow Unify to install apps in the page that opens, then come back and tap Restart.")
            context.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}")))
            return
        }
        state = UpdateState.Installing(ready.release, ready.apk)
        scope.launch {
            try {
                withContext(Dispatchers.IO) { commit(ready.apk) }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                state = UpdateState.Ready(ready.release, ready.apk, failure.message ?: "Android did not take the update.")
            }
        }
    }

    private fun commit(apk: File) {
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(context.packageName)
            setSize(apk.length())
            // Once Unify has installed itself, later updates need no confirmation.
            if (Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = installer.createSession(params)
        try {
            installer.openSession(id).use { session ->
                apk.inputStream().use { input ->
                    session.openWrite("Unify.apk", 0, apk.length()).use { output ->
                        input.copyTo(output)
                        session.fsync(output)
                    }
                }
                val status = PendingIntent.getBroadcast(context, id, Intent(context, UpdateInstallReceiver::class.java),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE)
                session.commit(status.intentSender)
            }
        } catch (failure: Exception) {
            runCatching { installer.abandonSession(id) }
            throw failure
        }
    }

    /** Android's answer to the install: [problem] when it did not happen, null when the person cancelled it. */
    internal fun installEnded(problem: String?) {
        val installing = state as? UpdateState.Installing ?: return
        state = UpdateState.Ready(installing.release, installing.apk, problem)
    }
}

/** What Android says about an install: it may need the person's confirmation first. */
class UpdateInstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirm = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                else @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_INTENT)
                confirm?.let { context.startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            }
            // Android closes Unify to replace it; UpdateRestartReceiver opens the new version.
            PackageInstaller.STATUS_SUCCESS -> {}
            PackageInstaller.STATUS_FAILURE_ABORTED -> Updater.installEnded(null)
            else -> Updater.installEnded(intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "Android did not install the update.")
        }
    }
}

/**
 * Opens Unify again once an update has replaced it. Android may keep an app from opening itself from
 * the background, without a word: a notification that opens it stays until Unify is shown.
 */
class UpdateRestartReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        // Android itself may have brought Unify back already.
        if (MainActivity.visible) return
        val open = Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        UpdateNotice.post(context, open)
        runCatching { context.startActivity(open) }
    }
}

/** The notification that Unify was updated, which opens it. */
object UpdateNotice {
    private const val CHANNEL = "updates"
    private const val ID = 7301

    fun post(context: Context, open: Intent) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (!manager.areNotificationsEnabled()) return
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Updates", NotificationManager.IMPORTANCE_DEFAULT))
        val tap = PendingIntent.getActivity(context, ID, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("Unify is updated")
            .setContentText("Unify ${BuildConfig.VERSION_NAME} is installed. Tap to open it.")
            .setContentIntent(tap)
            .setAutoCancel(true)
            .build()
        runCatching { manager.notify(ID, notification) }
    }

    /** Unify is shown: the notification has done its work. */
    fun dismiss(context: Context) {
        context.getSystemService(NotificationManager::class.java)?.cancel(ID)
    }
}

/** The rules of updating, apart from the network, the disk and Android. */
object UpdateRules {
    /**
     * Whether [version] is downloaded without being asked for: at once, and after a failure an hour later
     * at the earliest, as a check may come with every song.
     */
    fun triesByItself(version: String, last: Pair<String, Long>?, now: Long): Boolean =
        last == null || last.first != version || now - last.second >= 3_600_000

    /** Whether version [a] comes after [b], number by number ("1.10.0" after "1.9.2"). */
    fun isNewer(a: String, b: String): Boolean {
        val first = numbers(a)
        val second = numbers(b)
        for (index in 0 until maxOf(first.size, second.size)) {
            val x = first.getOrElse(index) { 0 }
            val y = second.getOrElse(index) { 0 }
            if (x != y) return x > y
        }
        return false
    }

    private fun numbers(version: String): List<Int> =
        version.trim(' ', 'v', 'V').split(".").map { part -> part.takeWhile { it.isDigit() }.toIntOrNull() ?: 0 }

    /** A published release with an APK, from GitHub's answer; null for a draft, a pre-release or none. */
    fun release(json: JSONObject): UnifyRelease? {
        if (json.optBoolean("draft") || json.optBoolean("prerelease")) return null
        val tag = json.str("tag_name") ?: return null
        val version = tag.removePrefix("v")
        val assets = json.objects("assets")
        val expected = "Unify-$version.apk"
        val apk = assets.firstOrNull { it.str("name") == expected } ?: assets.firstOrNull { it.str("name")?.endsWith(".apk") == true } ?: return null
        val name = apk.str("name") ?: return null
        val address = apk.str("browser_download_url")?.takeIf { it.startsWith("https://") } ?: return null
        val notes = json.str("body") ?: ""
        return UnifyRelease(version, notes, address, name, sha256(notes, name))
    }

    /** The SHA-256 the notes give for [name]: "SHA-256 of `Unify-2.1.0.apk`: `…`". */
    fun sha256(notes: String, name: String): String? =
        Regex("SHA-256 of `" + Regex.escape(name) + "`: `([0-9a-fA-F]{64})`").find(notes)?.groupValues?.get(1)?.lowercase()

    /** The notes' "What's new in [version]" section, without its heading, as the Mac app reads it. */
    fun whatsNew(notes: String, version: String): String? {
        val lines = notes.replace("\r\n", "\n").split("\n")
        val start = lines.indexOfFirst { line ->
            line.startsWith("#") && listOf("what's new in $version", "what’s new in $version").any { line.contains(it, ignoreCase = true) }
        }
        if (start < 0) return null
        val rest = lines.drop(start + 1)
        val end = rest.indexOfFirst { it.startsWith("#") || it.startsWith("---") }.let { if (it < 0) rest.size else it }
        return rest.take(end).joinToString("\n").trim().takeIf { it.isNotEmpty() }
    }

    /** Whether [apk] is still the whole download of [release], and newer than version [current]. */
    fun isKept(release: UnifyRelease, apk: File, current: String): Boolean =
        isNewer(release.version, current) && release.sha256 != null && apk.isFile &&
            runCatching { sha256(apk.inputStream()) }.getOrNull() == release.sha256

    fun sha256(input: InputStream): String = input.use {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val count = it.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
        hex(digest.digest())
    }

    fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }
}
