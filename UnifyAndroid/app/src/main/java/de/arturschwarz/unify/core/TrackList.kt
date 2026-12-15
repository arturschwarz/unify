package de.arturschwarz.unify.core

import java.text.Collator
import java.util.Locale

/** A column of a list a list can be sorted by. */
enum class TrackColumn(val label: String) {
    title("Title"), artist("Artist"), album("Album"), source("Source"), duration("Time");
}

/** How a playlist's tracks are listed and played: in an order of the list itself, or by a column. */
sealed class TrackOrder {
    data object Original : TrackOrder()
    data object RecentlyAdded : TrackOrder()
    data object Reversed : TrackOrder()
    data class Column(val column: TrackColumn, val ascending: Boolean) : TrackOrder()

    /** How it is saved: the list orders by name, a column as "title" or "title-descending". */
    val rawValue: String
        get() = when (this) {
            Original -> "original"
            RecentlyAdded -> "recentlyAdded"
            Reversed -> "reversed"
            is Column -> if (ascending) column.name else column.name + "-descending"
        }

    val label: String
        get() = when (this) {
            Original -> "Playlist Order"
            RecentlyAdded -> "Recently Added"
            Reversed -> "Reverse Order"
            is Column -> "${column.label}, ${if (ascending) "Ascending" else "Descending"}"
        }

    companion object {
        /**
         * The orders of the list itself, before the column sorts. Built on each read: as a stored
         * value it is made while TrackOrder is set up, which can happen while one of the objects is
         * itself being set up (when Original is the first used), and that object would be null in it.
         */
        val listOrders: List<TrackOrder> get() = listOf(Original, RecentlyAdded, Reversed)

        fun from(rawValue: String): TrackOrder? {
            listOrders.firstOrNull { it.rawValue == rawValue }?.let { return it }
            TrackColumn.entries.firstOrNull { it.name == rawValue }?.let { return Column(it, true) }
            if (rawValue.endsWith("-descending")) {
                TrackColumn.entries.firstOrNull { it.name == rawValue.dropLast(11) }?.let { return Column(it, false) }
            }
            return null
        }
    }
}

/** A playlist's tracks in the service's own order, with when each was added where the service says. */
data class TrackList(
    val tracks: List<Music> = emptyList(),
    /** Parallel to [tracks], null where the date is unknown; empty when the service gives no dates (epoch ms). */
    val addedAt: List<Long?> = emptyList(),
    /** Whether the service's order already has the newest first (likes), rather than at the end. */
    val newestFirst: Boolean = false,
) {
    /** The tracks in [order]. Without any dates, "recently added" goes by the service's order. */
    fun ordered(order: TrackOrder): List<Music> = places(order).map { tracks[it] }

    /** Where each track listed in [order] is in the service's order. */
    fun places(order: TrackOrder): List<Int> {
        val indices = tracks.indices.toList()
        return when (order) {
            TrackOrder.Original -> indices
            TrackOrder.Reversed -> indices.reversed()
            TrackOrder.RecentlyAdded -> {
                if (addedAt.size != tracks.size || addedAt.none { it != null }) {
                    if (newestFirst) indices else indices.reversed()
                } else {
                    // Tracks added together keep their order; undated ones go last.
                    indices.sortedWith { first, second ->
                        val a = addedAt[first] ?: Long.MIN_VALUE
                        val b = addedAt[second] ?: Long.MIN_VALUE
                        if (a == b) first.compareTo(second) else b.compareTo(a)
                    }
                }
            }
            is TrackOrder.Column -> indices.sortedWith { first, second ->
                val a = tracks[first]
                val b = tracks[second]
                val result: Int
                if (order.column == TrackColumn.duration) {
                    if ((a.durationMs == 0) != (b.durationMs == 0)) return@sortedWith if (b.durationMs == 0) -1 else 1
                    result = a.durationMs.compareTo(b.durationMs)
                } else {
                    val x = text(a, order.column)
                    val y = text(b, order.column)
                    if (x.isEmpty() != y.isEmpty()) return@sortedWith if (y.isEmpty()) -1 else 1
                    result = NaturalOrder.compare(x, y)
                }
                if (result == 0) first.compareTo(second) else if (order.ascending) result else -result
            }
        }
    }

    companion object {
        /** What a list shows of [track] in [column]. */
        fun text(track: Music, column: TrackColumn): String = when (column) {
            TrackColumn.title -> track.title
            TrackColumn.artist -> track.subtitle
            TrackColumn.album -> track.album
            TrackColumn.source -> track.source.label
            TrackColumn.duration -> track.duration
        }
    }
}

/** Words compare as a file manager does: without case or accents, numbers in them by their value. */
object NaturalOrder : Comparator<String> {
    private val collator: Collator = Collator.getInstance(Locale.getDefault()).apply { strength = Collator.SECONDARY }
    private val chunk = Regex("\\d+|\\D+")

    override fun compare(a: String, b: String): Int {
        val first = chunk.findAll(a).map { it.value }.toList()
        val second = chunk.findAll(b).map { it.value }.toList()
        for (index in 0 until minOf(first.size, second.size)) {
            val x = first[index]
            val y = second[index]
            val result = if (x[0].isDigit() && y[0].isDigit()) {
                x.trimStart('0').length.compareTo(y.trimStart('0').length).takeIf { it != 0 }
                    ?: x.trimStart('0').compareTo(y.trimStart('0'))
            } else {
                collator.compare(x, y)
            }
            if (result != 0) return result
        }
        return first.size.compareTo(second.size)
    }
}

/** Searching within a list of tracks. */
object TrackSearch {
    /**
     * The places in [tracks] of those whose title, artist or album hold every word of [query],
     * ignoring case and accents; all of them for an empty query.
     */
    fun places(tracks: List<Music>, query: String): List<Int> {
        val words = query.split(Regex("\\s+")).filter { it.isNotEmpty() }.map { it.folded() }
        if (words.isEmpty()) return tracks.indices.toList()
        return tracks.indices.filter { index ->
            val track = tracks[index]
            val text = listOf(track.title, track.subtitle, track.album).joinToString(" ").folded()
            words.all { text.contains(it) }
        }
    }
}
