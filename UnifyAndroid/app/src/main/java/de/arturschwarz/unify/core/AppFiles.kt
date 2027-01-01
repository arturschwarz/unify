package de.arturschwarz.unify.core

import android.annotation.SuppressLint
import android.content.Context
import android.content.SharedPreferences
import kotlinx.serialization.KSerializer
import kotlinx.serialization.json.Json
import java.io.File

/** The app's identifier, also the name of its vault entries and caches folder. */
const val APP_IDENTIFIER = "de.arturschwarz.unify"

/** What the device is called in what Unify says: "this phone". */
const val DEVICE_NAME = "phone"

/** The application, for the services and stores that live as long as the process. */
@SuppressLint("StaticFieldLeak")
object Unify {
    lateinit var context: Context
        private set

    fun start(context: Context) {
        this.context = context.applicationContext
    }

    val isStarted: Boolean get() = ::context.isInitialized
}

val JsonFormat = Json {
    ignoreUnknownKeys = true
    encodeDefaults = false
    explicitNulls = false
}

/** Unify's own files on this phone. Secrets never go here: they are in the vault. */
object AppFiles {
    fun file(name: String): File {
        val folder = File(Unify.context.filesDir, "Unify").apply { mkdirs() }
        return File(folder, name)
    }

    fun folder(name: String): File = File(Unify.context.filesDir, "Unify/$name").apply { mkdirs() }

    /** A folder in the app's cache: kept between launches, but the system may clear it. */
    fun cacheFolder(name: String): File = File(Unify.context.cacheDir, name).apply { mkdirs() }

    /** The JSON in [file], or null when there is none. A file that cannot be read is moved aside. */
    fun <T> read(serializer: KSerializer<T>, file: File): T? {
        if (!file.exists()) return null
        val text = runCatching { file.readText() }.getOrNull() ?: return null
        runCatching { return JsonFormat.decodeFromString(serializer, text) }
        val aside = File(file.path + ".unreadable")
        aside.delete()
        file.renameTo(aside)
        return null
    }

    fun <T> write(serializer: KSerializer<T>, value: T, file: File) {
        val temporary = File(file.path + ".tmp")
        runCatching {
            temporary.writeText(JsonFormat.encodeToString(serializer, value))
            if (!temporary.renameTo(file)) {
                file.delete()
                temporary.renameTo(file)
            }
        }
    }
}

/** The app's settings: what UserDefaults holds in the Swift app. */
object Prefs {
    val store: SharedPreferences by lazy { Unify.context.getSharedPreferences("unify", Context.MODE_PRIVATE) }

    fun string(key: String): String? = store.getString(key, null)
    fun setString(key: String, value: String?) = store.edit().apply { if (value == null) remove(key) else putString(key, value) }.apply()
    fun bool(key: String, default: Boolean = false): Boolean = store.getBoolean(key, default)
    fun setBool(key: String, value: Boolean) = store.edit().putBoolean(key, value).apply()
    fun double(key: String, default: Double = 0.0): Double =
        if (store.contains(key)) java.lang.Double.longBitsToDouble(store.getLong(key, 0)) else default
    fun setDouble(key: String, value: Double) = store.edit().putLong(key, java.lang.Double.doubleToRawLongBits(value)).apply()
    fun float(key: String, default: Float): Float = store.getFloat(key, default)
    fun setFloat(key: String, value: Float) = store.edit().putFloat(key, value).apply()
    fun contains(key: String) = store.contains(key)
    fun remove(key: String) = store.edit().remove(key).apply()

    fun <T> value(serializer: KSerializer<T>, key: String): T? =
        string(key)?.let { runCatching { JsonFormat.decodeFromString(serializer, it) }.getOrNull() }

    fun <T> setValue(serializer: KSerializer<T>, key: String, value: T?) =
        setString(key, value?.let { JsonFormat.encodeToString(serializer, it) })
}

/** The names of the app's settings. */
object Preferences {
    /** Whether YouTube Music tracks show their music video by default, loaded as they play. */
    const val VIDEO_BY_DEFAULT = "player.videoByDefault"
    const val SORT_ORDERS = "library.sortOrders"
    /** The order of the library's sections, as the names of `SidebarSection`. */
    const val SIDEBAR_SECTIONS = "sidebar.sections"
    /** Whether a refused stream is asked again with proof-of-origin tokens. */
    const val PO_TOKENS = "youtube.poTokens"
    /** Light, dark or as the system is set, as the name of an `AppearanceMode`. */
    const val APPEARANCE = "appearance"
    const val EQUALIZER_ENABLED = "equalizer.enabled"
    const val EQUALIZER_GAINS = "equalizer.gains"
    /** Whether the song that was playing when Unify was closed plays on by itself at the next launch. */
    const val RESUME_AT_LAUNCH = "player.resumeAtLaunch"
    /** Whether a new version is downloaded by itself, ready for a restart. Off unless turned on. */
    const val DOWNLOADS_UPDATES = "update.automatic"
    /** How many seconds the end of a song and the start of the next overlap; 0 for none. */
    const val CROSSFADE = "player.crossfade"
    /** Whether the introduction shown at the first launch was finished or skipped. */
    const val ONBOARDING_DONE = "onboarding.done"
}
