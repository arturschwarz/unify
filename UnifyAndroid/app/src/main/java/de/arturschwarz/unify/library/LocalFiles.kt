package de.arturschwarz.unify.library

import android.content.Intent
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.documentfile.provider.DocumentFile
import de.arturschwarz.unify.core.AppFiles
import de.arturschwarz.unify.core.LocalFileIDs
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.Unify
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import java.io.File
import java.security.MessageDigest

/** An audio file on this phone that was added to Unify. The file stays where it is: Unify keeps its document address. */
@Serializable
data class LocalFile(
    val id: String,
    val uri: String,
    /** The track as lists show it: title, artist, album and length from the file's tags. */
    val music: Music,
    /** The added folder the file was found in; null for a file added on its own ("Added Files"). */
    val folderID: String? = null,
    val addedAt: Long = System.currentTimeMillis(),
)

/** A folder on this phone whose audio files Unify lists, its subfolders included. It is searched again whenever its page opens. */
@Serializable
data class LocalFolder(val id: String, val uri: String, val name: String)

@Serializable
private data class LocalLibrary(val files: List<LocalFile> = emptyList(), val folders: List<LocalFolder> = emptyList())

/**
 * The audio files added to Unify, by folder. Files chosen on their own go to "Added Files"; a chosen
 * folder is searched for audio files and listed as a folder of its own. Files play from where they
 * are, always without the network, and count as downloaded wherever they are listed.
 */
object LocalFiles {
    const val ADDED_FILES_NAME = "Added Files"
    private val playable = setOf("mp3", "m4a", "aac", "mp4", "flac", "wav", "ogg", "oga", "opus", "amr", "3gp", "mka")

    var all: List<LocalFile> by mutableStateOf(emptyList())
        private set
    var folders: List<LocalFolder> by mutableStateOf(emptyList())
        private set
    private var loaded = false
    private val file: File get() = AppFiles.file("local-files.json")
    internal val artworkDirectory: File get() = AppFiles.folder("LocalArtwork")

    fun load() {
        if (loaded) return
        loaded = true
        val saved = AppFiles.read(LocalLibrary.serializer(), file) ?: return
        all = saved.files
        folders = saved.folders
    }

    private fun save() = AppFiles.write(LocalLibrary.serializer(), LocalLibrary(all, folders), file)

    val tracks: List<Music> get() = load().let { all.map { it.music } }

    fun file(id: String): LocalFile? = all.firstOrNull { it.id == id }

    fun folder(id: String): LocalFolder? = folders.firstOrNull { it.id == id }

    /** The files of a folder in the order found, or of Added Files in the order added. */
    fun files(folderID: String): List<LocalFile> {
        load()
        return if (folderID == LocalFileIDs.ADDED_FILES) all.filter { it.folderID == null } else all.filter { it.folderID == folderID }
    }

    /** The name a folder is listed under. */
    fun name(folderID: String): String = if (folderID == LocalFileIDs.ADDED_FILES) ADDED_FILES_NAME else folder(folderID)?.name ?: "Folder"

    /** A folder as the library, the player and the listening history name it. */
    fun music(folderID: String): Music = Music(id = folderID, title = name(folderID), subtitle = "On This Phone", kind = MusicKind.playlist)

    /** Where the file of [trackID] is, or null when it is gone. */
    fun uri(trackID: String): Uri? {
        load()
        val found = file(trackID) ?: return null
        val uri = Uri.parse(found.uri)
        val exists = runCatching { Unify.context.contentResolver.openAssetFileDescriptor(uri, "r")?.use { true } ?: false }.getOrDefault(false)
        return if (exists) uri else null
    }

    /** What adding gave: the tracks of every audio file found, the folders added, and the names of the files that cannot play. */
    data class Addition(val tracks: List<Music> = emptyList(), val folders: List<String> = emptyList(), val skipped: List<String> = emptyList())

    /** Adds audio files chosen on their own to Added Files. Nothing already added is added twice. */
    suspend fun addFiles(uris: List<Uri>): Addition = withContext(Dispatchers.IO) {
        load()
        val tracks = mutableListOf<Music>()
        val skipped = mutableListOf<String>()
        val added = mutableListOf<LocalFile>()
        for (uri in uris) {
            keep(uri)
            val name = displayName(uri)
            if (!isPlayable(name)) {
                skipped.add(name)
                continue
            }
            val id = idFor(uri)
            val known = all.firstOrNull { it.id == id } ?: added.firstOrNull { it.id == id }
            if (known != null) {
                tracks.add(known.music)
                continue
            }
            val entry = read(uri, name, id, null) ?: run { skipped.add(name); null } ?: continue
            added.add(entry)
            tracks.add(entry.music)
        }
        withContext(Dispatchers.Main) {
            if (added.isNotEmpty()) {
                all = all + added
                save()
            }
        }
        Addition(tracks, emptyList(), skipped)
    }

    /** Adds [tree] as a folder (or searches it again when it is one already) and returns what it holds. */
    suspend fun addFolder(tree: Uri): Addition {
        load()
        keep(tree)
        val existing = folders.firstOrNull { it.uri == tree.toString() }
        val id = existing?.id ?: (LocalFileIDs.FOLDER + hash(tree.toString()))
        if (existing == null) {
            val name = DocumentFile.fromTreeUri(Unify.context, tree)?.name ?: "Folder"
            folders = folders + LocalFolder(id, tree.toString(), name)
            save()
        }
        val (found, _) = scan(id, tree)
        return found.copy(folders = listOf(id))
    }

    /** Searches a folder again: audio files new in it are added, files no longer in it are taken out. Returns the ids taken out. */
    suspend fun rescan(folderID: String): List<String> {
        load()
        val folder = folder(folderID) ?: return emptyList()
        return scan(folderID, Uri.parse(folder.uri)).second
    }

    private suspend fun scan(folderID: String, tree: Uri): Pair<Addition, List<String>> = withContext(Dispatchers.IO) {
        val root = DocumentFile.fromTreeUri(Unify.context, tree) ?: return@withContext Addition() to emptyList()
        if (!root.canRead()) return@withContext Addition() to emptyList()
        val found = mutableListOf<DocumentFile>()
        val skipped = mutableListOf<String>()
        fun walk(directory: DocumentFile, depth: Int) {
            if (depth > 8) return
            for (child in directory.listFiles().sortedBy { it.name?.lowercase() }) {
                if (child.isDirectory) walk(child, depth + 1)
                else if (child.isFile) {
                    val name = child.name ?: continue
                    if (isPlayable(name)) found.add(child) else if (child.type?.startsWith("audio/") == true) skipped.add(name)
                }
            }
        }
        walk(root, 0)
        val known = all.filter { it.folderID == folderID }.associateBy { it.uri }
        val entries = mutableListOf<LocalFile>()
        for (document in found) {
            val uri = document.uri
            entries.add(known[uri.toString()] ?: read(uri, document.name ?: "", idFor(uri), folderID) ?: continue)
        }
        val present = entries.map { it.id }.toSet()
        val gone = known.values.map { it.id }.filter { it !in present }
        withContext(Dispatchers.Main) {
            all = all.filter { it.folderID != folderID } + entries
            save()
        }
        Addition(entries.map { it.music }, listOf(folderID), skipped) to gone
    }

    /** Takes files out of the library; the files themselves are not touched. */
    fun remove(ids: Set<String>) {
        all = all.filter { it.id !in ids }
        ids.forEach { File(artworkDirectory, "$it.jpg".replace(":", "_")).delete() }
        save()
    }

    /** Stops listing a folder; its files leave the library, and stay where they are. Returns their ids. */
    fun removeFolder(id: String): List<String> {
        val gone = all.filter { it.folderID == id }.map { it.id }
        folders.firstOrNull { it.id == id }?.let { release(Uri.parse(it.uri)) }
        folders = folders.filter { it.id != id }
        all = all.filter { it.folderID != id }
        save()
        return gone
    }

    private fun read(uri: Uri, name: String, id: String, folderID: String?): LocalFile? {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(Unify.context, uri)
            val title = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)?.trim()?.ifEmpty { null }
                ?: name.substringBeforeLast(".")
            val artist = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST)?.trim()
                ?: retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUMARTIST)?.trim() ?: ""
            val album = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUM)?.trim() ?: ""
            val duration = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toIntOrNull() ?: 0
            val cover = retriever.embeddedPicture?.let { bytes ->
                File(artworkDirectory, "${id.replace(":", "_")}.jpg").also { it.writeBytes(bytes) }.toURI().toString()
            }
            LocalFile(id, uri.toString(), Music(id = id, title = title, subtitle = artist, kind = MusicKind.track, imageURL = cover,
                durationMs = duration, album = album), folderID)
        } catch (error: Exception) {
            null
        } finally {
            runCatching { retriever.release() }
        }
    }

    private fun keep(uri: Uri) {
        runCatching { Unify.context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
    }

    private fun release(uri: Uri) {
        runCatching { Unify.context.contentResolver.releasePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
    }

    private fun displayName(uri: Uri): String =
        runCatching {
            Unify.context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        }.getOrNull() ?: uri.lastPathSegment ?: "File"

    private fun isPlayable(name: String): Boolean = name.substringAfterLast(".", "").lowercase() in playable

    private fun idFor(uri: Uri): String = LocalFileIDs.TRACK + hash(uri.toString())

    private fun hash(text: String): String =
        MessageDigest.getInstance("SHA-1").digest(text.toByteArray()).take(10).joinToString("") { "%02x".format(it.toInt() and 0xff) }
}
