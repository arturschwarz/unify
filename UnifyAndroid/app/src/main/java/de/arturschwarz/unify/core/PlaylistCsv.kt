package de.arturschwarz.unify.core

/**
 * The CSV files Melo, the Android app Unify is ported from, writes with "Export as CSV": a header row,
 * then one row per track with its playlist, source, id, title, artists, album, duration, picture and
 * link. Unify reads them and writes them the same way, on every device.
 */
object PlaylistCsv {
    val header = listOf("playlist", "source", "id", "title", "artists", "album", "duration_ms", "image_url", "url")

    /**
     * [tracks] as the playlist [name]: rows end in CRLF, and a field is quoted where it holds a comma,
     * a quote or a line break, or begins or ends with a space. [fileUrl] gives where an audio file is.
     */
    fun write(name: String, tracks: List<Music>, fileUrl: (Music) -> String? = { null }): String {
        val text = StringBuilder(row(header))
        for (track in tracks) {
            text.append(row(listOf(name, sourceName(track.source), track.id, track.title, track.subtitle, track.album,
                if (track.durationMs > 0) "${track.durationMs}" else "", track.imageURL ?: "", link(track, fileUrl))))
        }
        return text.toString()
    }

    fun sourceName(source: MusicSource): String = when (source) {
        MusicSource.spotify -> "spotify"
        MusicSource.youtubeMusic -> "youtube_music"
        MusicSource.soundCloud -> "soundcloud"
        MusicSource.local, MusicSource.file -> "local"
    }

    private fun link(track: Music, fileUrl: (Music) -> String?): String = when {
        track.id.startsWith("spotify:track:") -> "https://open.spotify.com/track/" + track.id.removePrefix("spotify:track:")
        track.id.startsWith(YouTubeIDs.TRACK) -> "https://music.youtube.com/watch?v=" + track.id.removePrefix(YouTubeIDs.TRACK)
        track.isLocalFile -> fileUrl(track) ?: ""
        else -> ""
    }

    private fun row(values: List<String>): String = values.joinToString(",") { value ->
        val quoted = value.any { it == ',' || it == '"' || it == '\n' || it == '\r' } || value != value.trim(' ', '\t')
        if (quoted) "\"" + value.replace("\"", "\"\"") + "\"" else value
    } + "\r\n"

    data class Imported(val name: String, val tracks: List<Music>, val skipped: Int)

    class Failure(message: String) : Exception(message)

    fun read(data: ByteArray, fallbackName: String): Imported = read(String(data, Charsets.UTF_8), fallbackName)

    fun read(text: String, fallbackName: String): Imported {
        val rows = parse(text.removePrefix("\uFEFF")).filter { row -> row.any { it.isNotBlank() } }
        val header = rows.firstOrNull()?.map { it.trim().lowercase() } ?: throw Failure("The file is empty.")
        if ("id" !in header) throw Failure("This file is not an exported playlist.")
        fun value(row: List<String>, column: String): String {
            val index = header.indexOf(column)
            return if (index >= 0 && index < row.size) row[index].trim() else ""
        }
        val body = rows.drop(1)
        val tracks = body.mapNotNull { row ->
            val id = value(row, "id")
            if (!isPlayable(id)) return@mapNotNull null
            val title = value(row, "title")
            val image = value(row, "image_url")
            Music(
                id = id, title = title.ifEmpty { id.substringAfterLast(":") }, subtitle = value(row, "artists"), kind = MusicKind.track,
                imageURL = image.takeIf { it.startsWith("https://") },
                durationMs = maxOf(0, value(row, "duration_ms").toIntOrNull() ?: 0), album = value(row, "album"),
            )
        }
        if (tracks.isEmpty()) throw Failure("None of the songs in this file can be played on the $DEVICE_NAME.")
        val name = body.asSequence().map { value(it, "playlist") }.firstOrNull { it.isNotEmpty() } ?: fallbackName
        return Imported(name, tracks, body.size - tracks.size)
    }

    /** Whether this phone can play the track an id names. */
    private fun isPlayable(id: String): Boolean {
        for (prefix in listOf("spotify:track:", YouTubeIDs.TRACK)) if (id.startsWith(prefix)) return id.length > prefix.length
        if (id.startsWith(SoundCloudIDs.TRACK)) return id.removePrefix(SoundCloudIDs.TRACK).toLongOrNull() != null
        return false
    }

    /** RFC 4180: quoted fields may hold commas, quotes and line breaks. */
    fun parse(text: String): List<List<String>> {
        val rows = mutableListOf<List<String>>()
        var row = mutableListOf<String>()
        val field = StringBuilder()
        var quoted = false
        var index = 0
        fun endField() {
            row.add(field.toString())
            field.setLength(0)
        }
        while (index < text.length) {
            val character = text[index]
            if (quoted) {
                if (character != '"') {
                    field.append(character)
                } else if (index + 1 < text.length && text[index + 1] == '"') {
                    field.append(character)
                    index++
                } else {
                    quoted = false
                }
            } else {
                when (character) {
                    '"' -> quoted = true
                    ',' -> endField()
                    '\r' -> {}
                    '\n' -> {
                        endField()
                        rows.add(row)
                        row = mutableListOf()
                    }
                    else -> field.append(character)
                }
            }
            index++
        }
        if (field.isNotEmpty() || row.isNotEmpty()) {
            endField()
            rows.add(row)
        }
        return rows
    }
}
