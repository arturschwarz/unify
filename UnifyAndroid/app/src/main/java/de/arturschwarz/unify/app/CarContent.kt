package de.arturschwarz.unify.app

import de.arturschwarz.unify.core.LocalFileIDs
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicSource
import de.arturschwarz.unify.playback.Player
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.SidebarSection
import de.arturschwarz.unify.core.formatSongCount
import de.arturschwarz.unify.library.LocalFiles

/** A row of a list in the car: a list to open, or a song that plays with the other songs of its section after it. */
sealed class CarRow {
    data class PageRow(val page: Page, val detail: String) : CarRow()
    data class Track(val music: Music) : CarRow()
}

/** A titled part of a list in the car. */
data class CarSection(val title: String, val rows: List<CarRow>) {
    /** The songs of the section, in their order: what plays when one of them is chosen. */
    val tracks: List<Music> get() = rows.mapNotNull { (it as? CarRow.Track)?.music }

    companion object {
        /** The first [limit] rows of [sections], across sections, leaving out the sections left empty. */
        fun limited(sections: List<CarSection>, limit: Int, sectionLimit: Int): List<CarSection> {
            var left = limit
            val kept = mutableListOf<CarSection>()
            for (section in sections) {
                if (section.rows.isEmpty()) continue
                if (left <= 0 || kept.size >= sectionLimit) break
                val rows = section.rows.take(left)
                left -= rows.size
                kept.add(CarSection(section.title, rows))
            }
            return kept
        }
    }
}

/** What Android Auto lists: Home and the Library, as the phone shows them. Artists are left out: the car has no artist pages. */
object CarContent {
    suspend fun playSearch(query: String) {
        if (query.isBlank()) {
            Player.play()
            return
        }
        val tracks = search(query)
        if (tracks.isNotEmpty()) Player.play(tracks, 0)
    }

    suspend fun search(query: String): List<Music> {
        val (tracks, _) = AppModel.search(query, setOf(MusicSource.file, MusicSource.spotify, MusicSource.youtubeMusic, MusicSource.soundCloud))
        val groups = listOf(MusicSource.youtubeMusic, MusicSource.spotify, MusicSource.soundCloud).map { source -> tracks.filter { it.source == source } }
        val merged = tracks.filter { it.isLocalFile }.toMutableList()
        for (rank in 0 until (groups.maxOfOrNull { it.size } ?: 0)) for (group in groups) group.getOrNull(rank)?.let(merged::add)
        return merged
    }

    /** Home in the car: the lists to get back to and what was played, then YouTube Music's new releases and suggestions. */
    fun home(): List<CarSection> {
        val model = AppModel
        val sections = mutableListOf<CarSection>()
        sections.add(CarSection("Jump Back In", model.shortcutPages().map { CarRow.PageRow(it, model.subtitle(it)) }))
        sections.add(CarSection("Recently Played", model.history.recentTracks(12).map { CarRow.Track(it) }))
        val repeated = model.history.topTracks(12, System.currentTimeMillis() - 30L * 86_400_000, 2)
        if (repeated.size >= 3) sections.add(CarSection("On Repeat", repeated.map { CarRow.Track(it) }))
        sections.add(shelf("Made for You", model.spotifyPlaylists.filter(HomePicks::isSpotifyMix)))
        sections.add(shelf("Your Most Played Playlists", model.history.topPlaylists(12).filter(model::canOpen)))
        for (feed in model.home.releases + model.home.suggestions) sections.add(shelf(feed.title, feed.items))
        return sections.filter { it.rows.isNotEmpty() }
    }

    /** The library in the car, in the order of the phone's: each account's likes and playlists, the local playlists and the folders of audio files. */
    fun library(): List<CarSection> {
        val model = AppModel
        return model.sidebarSections.filter { it in model.shownSidebarSections }.mapNotNull { section ->
            val rows = mutableListOf<CarRow>()
            when (section) {
                SidebarSection.spotify -> {
                    rows.add(CarRow.PageRow(Page.SpotifyLiked, "Spotify"))
                    rows += model.spotifyPlaylists.map { CarRow.PageRow(Page.Playlist(it), model.listDetail(it)) }
                }
                SidebarSection.youtubeMusic -> rows += model.youtubePlaylists.map { CarRow.PageRow(Page.Playlist(it), model.listDetail(it)) }
                SidebarSection.soundCloud -> {
                    rows.add(CarRow.PageRow(Page.SoundCloudLikes, "SoundCloud"))
                    rows += model.soundCloudPlaylists.map { CarRow.PageRow(Page.Playlist(it), model.listDetail(it)) }
                }
                SidebarSection.local -> rows += model.local.all.map { CarRow.PageRow(Page.Playlist(it.music), formatSongCount(it.tracks.size)) }
                SidebarSection.files -> {
                    val added = LocalFiles.files(LocalFileIDs.ADDED_FILES).size
                    if (added > 0) rows.add(CarRow.PageRow(Page.LocalFolder(LocalFileIDs.ADDED_FILES), formatSongCount(added)))
                    rows += LocalFiles.folders.map { CarRow.PageRow(Page.LocalFolder(it.id), formatSongCount(LocalFiles.files(it.id).size)) }
                }
            }
            if (rows.isEmpty()) null else CarSection(section.title, rows)
        }
    }

    /** Songs play from the shelf; playlists and albums open. Artists have no page in the car. */
    private fun shelf(title: String, items: List<Music>): CarSection = CarSection(title, items.mapNotNull { item ->
        when (item.kind) {
            MusicKind.track -> CarRow.Track(item)
            MusicKind.artist -> null
            else -> CarRow.PageRow(AppModel.page(item), item.subtitle)
        }
    })
}
