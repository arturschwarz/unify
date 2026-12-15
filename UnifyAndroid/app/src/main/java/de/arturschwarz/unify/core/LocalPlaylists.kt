package de.arturschwarz.unify.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import java.io.File
import java.util.UUID

/** A playlist kept on this phone. */
@Serializable
data class LocalPlaylist(val id: String, val name: String, val tracks: List<Music>) {
    fun contains(track: Music): Boolean = tracks.any { it.id == track.id }

    /** The playlist as the library and pages show it. */
    val music: Music get() = Music(id = id, title = name, subtitle = formatSongCount(tracks.size), kind = MusicKind.playlist)
}

/** The playlists made in Unify or imported from CSV files, newest last. They exist only on this phone. */
class LocalPlaylists(private val file: File?) {
    var all: List<LocalPlaylist> by mutableStateOf(file?.let { AppFiles.read(ListSerializer(LocalPlaylist.serializer()), it) } ?: emptyList())
        private set

    /** Told the playlists after every change, once saved. */
    var onSave: ((List<LocalPlaylist>) -> Unit)? = null

    fun playlist(id: String): LocalPlaylist? = all.firstOrNull { it.id == id }

    fun add(name: String, tracks: List<Music>): LocalPlaylist {
        val playlist = LocalPlaylist(LocalIDs.PLAYLIST + UUID.randomUUID().toString().lowercase(), name, tracks)
        all = all + playlist
        save()
        return playlist
    }

    fun remove(id: String) {
        all = all.filter { it.id != id }
        save()
    }

    /** Gives the playlist a new name. A blank name changes nothing. */
    fun rename(id: String, to: String) {
        val name = to.trim()
        val index = all.indexOfFirst { it.id == id }
        if (name.isEmpty() || index < 0 || all[index].name == name) return
        all = all.toMutableList().also { it[index] = it[index].copy(name = name) }
        save()
    }

    /** Puts [tracks] at the end of the playlist, in order, leaving out those it already has. */
    fun add(tracks: List<Music>, to: String) {
        val index = all.indexOfFirst { it.id == to }
        if (index < 0) return
        val present = all[index].tracks.map { it.id }.toMutableSet()
        val new = tracks.filter { it.kind == MusicKind.track && present.add(it.id) }
        if (new.isEmpty()) return
        all = all.toMutableList().also { it[index] = it[index].copy(tracks = it[index].tracks + new) }
        save()
    }

    /** Takes every copy of [tracks] out of the playlist. */
    fun remove(tracks: List<Music>, from: String) {
        val index = all.indexOfFirst { it.id == from }
        if (index < 0) return
        val gone = tracks.map { it.id }.toSet()
        val kept = all[index].tracks.filter { it.id !in gone }
        if (kept.size == all[index].tracks.size) return
        all = all.toMutableList().also { it[index] = it[index].copy(tracks = kept) }
        save()
    }

    /** Takes out the rows chosen in the playlist's own page, one copy each. [positions] count in the playlist's order. */
    fun removeAt(positions: Set<Int>, from: String) {
        val index = all.indexOfFirst { it.id == from }
        if (index < 0) return
        val kept = all[index].tracks.filterIndexed { place, _ -> place !in positions }
        if (kept.size == all[index].tracks.size) return
        all = all.toMutableList().also { it[index] = it[index].copy(tracks = kept) }
        save()
    }

    private fun save() {
        file?.let { AppFiles.write(ListSerializer(LocalPlaylist.serializer()), all, it) }
        onSave?.invoke(all)
    }
}
