#if WINDOWS
using Avalonia.Controls;
using Windows.Media;
using Windows.Storage.Streams;

namespace Unify;

/// Unify in Windows' own media controls and on the keyboard's media keys: what plays, where it stands, and
/// what is asked there.
public static class MediaKeys
{
    private static SystemMediaTransportControls? controls;
    private static Reaction? song, state, place;
    private static int generation;

    public static void Start(Window window)
    {
        try
        {
            if (window.TryGetPlatformHandle()?.Handle is not { } handle) return;
            controls = SystemMediaTransportControlsInterop.GetForWindow(handle);
            controls.IsEnabled = controls.IsPlayEnabled = controls.IsPauseEnabled = controls.IsPreviousEnabled = controls.IsStopEnabled = true;
            controls.ButtonPressed += (_, args) => { var button = args.Button; Reaction.Post(() => Press(button)); };
            controls.PlaybackPositionChangeRequested += (_, args) => { var at = args.RequestedPlaybackPosition.TotalSeconds; Reaction.Post(() => Player.Shared.Seek(at)); };
            controls.ShuffleEnabledChangeRequested += (_, args) => { var on = args.RequestedShuffleEnabled; Reaction.Post(() => { if (Player.Shared.IsShuffled != on) Player.Shared.ToggleShuffle(); }); };
            controls.AutoRepeatModeChangeRequested += (_, args) =>
            {
                var mode = args.RequestedAutoRepeatMode;
                Reaction.Post(() => Player.Shared.RepeatMode = mode switch { MediaPlaybackAutoRepeatMode.Track => RepeatMode.One, MediaPlaybackAutoRepeatMode.List => RepeatMode.All, _ => RepeatMode.Off });
            };
            (song = new(ShowSong)).Run();
            (state = new(ShowState)).Run();
            (place = new(ShowPlace)).Run();
            // Windows wants to hear of it every few seconds besides.
            var timer = new Avalonia.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
            timer.Tick += (_, _) => { if (Player.Shared.IsPlaying) ShowPlace(); };
            timer.Start();
        }
        // Playback does without them.
        catch (Exception error) { Log.Note("media controls: " + error.Message); }
    }

    private static void Press(SystemMediaTransportControlsButton button)
    {
        var player = Player.Shared;
        switch (button)
        {
            case SystemMediaTransportControlsButton.Play: if (!player.IsPlaying) player.TogglePlayPause(); break;
            case SystemMediaTransportControlsButton.Pause or SystemMediaTransportControlsButton.Stop: player.Pause(); break;
            case SystemMediaTransportControlsButton.Next: player.Next(); break;
            case SystemMediaTransportControlsButton.Previous: player.Previous(); break;
        }
    }

    private static async void ShowSong()
    {
        var attempt = ++generation;
        var display = controls!.DisplayUpdater;
        if (Player.Shared.Current is not { } music)
        {
            display.ClearAll();
            display.Update();
            return;
        }
        void Show(IRandomAccessStream? picture)
        {
            display.Type = MediaPlaybackType.Music;
            (display.MusicProperties.Title, display.MusicProperties.Artist, display.MusicProperties.AlbumTitle) = (music.Title, music.Subtitle, music.Album);
            display.Thumbnail = picture is null ? null : RandomAccessStreamReference.CreateFromStream(picture);
            display.Update();
        }
        Show(null);
        if (music.ImageUrl is not { } url) return;
        try
        {
            if (await ArtworkStore.Shared.Image(url) is not { } cover || attempt != generation) return;
            using var bytes = new MemoryStream();
            cover.Save(bytes, new Avalonia.Media.Imaging.PngBitmapEncoderOptions());
            var stream = new InMemoryRandomAccessStream();
            var writer = new DataWriter(stream);
            writer.WriteBytes(bytes.ToArray());
            await writer.StoreAsync();
            writer.DetachStream();
            stream.Seek(0);
            if (attempt == generation) Show(stream);
        }
        catch (Exception error) { Log.Note("media controls' cover: " + error.Message); }
    }

    private static void ShowState()
    {
        var player = Player.Shared;
        controls!.PlaybackStatus = player.Current is null ? MediaPlaybackStatus.Closed : player.IsPlaying ? MediaPlaybackStatus.Playing : MediaPlaybackStatus.Paused;
        controls.IsNextEnabled = player.HasNext;
        controls.ShuffleEnabled = player.IsShuffled;
        controls.AutoRepeatMode = player.RepeatMode switch { RepeatMode.One => MediaPlaybackAutoRepeatMode.Track, RepeatMode.All => MediaPlaybackAutoRepeatMode.List, _ => MediaPlaybackAutoRepeatMode.None };
    }

    /// The position at each start, stop and seek, not at each step of it.
    private static void ShowPlace()
    {
        var player = Player.Shared;
        var (duration, _, _, _) = (player.Duration, player.IsPlaying, player.SeekCount, player.Current);
        var position = Reaction.Untracked(() => player.Position);
        controls!.UpdateTimelineProperties(new SystemMediaTransportControlsTimelineProperties
        {
            StartTime = TimeSpan.Zero, MinSeekTime = TimeSpan.Zero, Position = TimeSpan.FromSeconds(Math.Clamp(position, 0, Math.Max(0, duration))),
            EndTime = TimeSpan.FromSeconds(duration), MaxSeekTime = TimeSpan.FromSeconds(duration),
        });
    }
}
#endif
