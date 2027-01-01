package de.arturschwarz.unify.ui

import androidx.annotation.DrawableRes
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.vectorResource
import de.arturschwarz.unify.R

/**
 * The app's icons: Material Symbols (Rounded, weight 400, 24 dp) from Google Fonts
 * (fonts.google.com/icons), kept as vector drawables named `sym_<symbol>` and `sym_<symbol>_filled`.
 * A symbol drawn filled is the filled variant of the same glyph, as the guidelines use it for an
 * active state (a liked song, the tab shown) and for the transport controls.
 */
object Symbols {
    val Add: ImageVector @Composable get() = symbol(R.drawable.sym_add)
    val ArrowBack: ImageVector @Composable get() = symbol(R.drawable.sym_arrow_back)
    val ArrowDownward: ImageVector @Composable get() = symbol(R.drawable.sym_arrow_downward)
    val ArrowForward: ImageVector @Composable get() = symbol(R.drawable.sym_arrow_forward)
    val ArrowUpward: ImageVector @Composable get() = symbol(R.drawable.sym_arrow_upward)
    val Artist: ImageVector @Composable get() = symbol(R.drawable.sym_artist)
    val AutoAwesome: ImageVector @Composable get() = symbol(R.drawable.sym_auto_awesome)
    val Check: ImageVector @Composable get() = symbol(R.drawable.sym_check)
    val CheckCircle: ImageVector @Composable get() = symbol(R.drawable.sym_check_circle_filled)
    val ChevronRight: ImageVector @Composable get() = symbol(R.drawable.sym_chevron_right)
    val Close: ImageVector @Composable get() = symbol(R.drawable.sym_close)
    val CreateNewFolder: ImageVector @Composable get() = symbol(R.drawable.sym_create_new_folder)
    val Delete: ImageVector @Composable get() = symbol(R.drawable.sym_delete)
    val Description: ImageVector @Composable get() = symbol(R.drawable.sym_description)
    val Download: ImageVector @Composable get() = symbol(R.drawable.sym_download)
    val DownloadForOffline: ImageVector @Composable get() = symbol(R.drawable.sym_download_for_offline_filled)
    val DragHandle: ImageVector @Composable get() = symbol(R.drawable.sym_drag_handle)
    val Edit: ImageVector @Composable get() = symbol(R.drawable.sym_edit)
    val ExpandLess: ImageVector @Composable get() = symbol(R.drawable.sym_expand_less)
    val ExpandMore: ImageVector @Composable get() = symbol(R.drawable.sym_expand_more)
    val Favorite: ImageVector @Composable get() = symbol(R.drawable.sym_favorite_filled)
    val FavoriteBorder: ImageVector @Composable get() = symbol(R.drawable.sym_favorite)
    val Folder: ImageVector @Composable get() = symbol(R.drawable.sym_folder_filled)
    val Fullscreen: ImageVector @Composable get() = symbol(R.drawable.sym_fullscreen)
    val GraphicEq: ImageVector @Composable get() = symbol(R.drawable.sym_graphic_eq)
    /** Where the sound plays: the phone, headphones, a speaker or a Cast device. */
    val Headphones: ImageVector @Composable get() = symbol(R.drawable.sym_headphones)
    val HeartBroken: ImageVector @Composable get() = symbol(R.drawable.sym_heart_broken)
    val Home: ImageVector @Composable get() = symbol(R.drawable.sym_home)
    val HomeFilled: ImageVector @Composable get() = symbol(R.drawable.sym_home_filled)
    val Image: ImageVector @Composable get() = symbol(R.drawable.sym_image)
    val IosShare: ImageVector @Composable get() = symbol(R.drawable.sym_ios_share)
    val KeyboardArrowDown: ImageVector @Composable get() = symbol(R.drawable.sym_keyboard_arrow_down)
    val Language: ImageVector @Composable get() = symbol(R.drawable.sym_language)
    val LibraryAdd: ImageVector @Composable get() = symbol(R.drawable.sym_library_add)
    val LibraryMusic: ImageVector @Composable get() = symbol(R.drawable.sym_library_music)
    val LibraryMusicFilled: ImageVector @Composable get() = symbol(R.drawable.sym_library_music_filled)
    val Lock: ImageVector @Composable get() = symbol(R.drawable.sym_lock)
    val ManageAccounts: ImageVector @Composable get() = symbol(R.drawable.sym_manage_accounts)
    val MoreVert: ImageVector @Composable get() = symbol(R.drawable.sym_more_vert)
    val MoveToBottom: ImageVector @Composable get() = symbol(R.drawable.sym_vertical_align_bottom)
    val MoveToTop: ImageVector @Composable get() = symbol(R.drawable.sym_vertical_align_top)
    val MusicNote: ImageVector @Composable get() = symbol(R.drawable.sym_music_note)
    val Pause: ImageVector @Composable get() = symbol(R.drawable.sym_pause_filled)
    val Person: ImageVector @Composable get() = symbol(R.drawable.sym_person)
    val PersonAdd: ImageVector @Composable get() = symbol(R.drawable.sym_person_add)
    val PlayArrow: ImageVector @Composable get() = symbol(R.drawable.sym_play_arrow_filled)
    val PlaylistAdd: ImageVector @Composable get() = symbol(R.drawable.sym_playlist_add)
    val QueueMusic: ImageVector @Composable get() = symbol(R.drawable.sym_queue_music)
    val Refresh: ImageVector @Composable get() = symbol(R.drawable.sym_refresh)
    val RemoveCircle: ImageVector @Composable get() = symbol(R.drawable.sym_do_not_disturb_on)
    val Repeat: ImageVector @Composable get() = symbol(R.drawable.sym_repeat)
    val RepeatOne: ImageVector @Composable get() = symbol(R.drawable.sym_repeat_one)
    val Reset: ImageVector @Composable get() = symbol(R.drawable.sym_restart_alt)
    val Search: ImageVector @Composable get() = symbol(R.drawable.sym_search)
    val SearchOff: ImageVector @Composable get() = symbol(R.drawable.sym_search_off)
    val Settings: ImageVector @Composable get() = symbol(R.drawable.sym_settings)
    val Shuffle: ImageVector @Composable get() = symbol(R.drawable.sym_shuffle)
    val SkipNext: ImageVector @Composable get() = symbol(R.drawable.sym_skip_next_filled)
    val SkipPrevious: ImageVector @Composable get() = symbol(R.drawable.sym_skip_previous_filled)
    val SmartDisplay: ImageVector @Composable get() = symbol(R.drawable.sym_smart_display)
    /** A Sonos room to play in. */
    val Smartphone: ImageVector @Composable get() = symbol(R.drawable.sym_smartphone)
    val SpeakerGroup: ImageVector @Composable get() = symbol(R.drawable.sym_speaker_group)
    val Tune: ImageVector @Composable get() = symbol(R.drawable.sym_tune)
    val Warning: ImageVector @Composable get() = symbol(R.drawable.sym_warning)

    @Composable
    private fun symbol(@DrawableRes id: Int): ImageVector = ImageVector.vectorResource(id)
}
