using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;

namespace Unify;

/// What the views share: the model, and the window they are in.
public static class Shell
{
    public static AppModel Model { get; set; } = null!;
    public static MainWindow? Window { get; set; }
}

/// A track's artists, each name a link to that artist's page, then [suffix] as plain text. A name is
/// underlined and brightens under the pointer, and dims while pressed.
public static class ArtistLinks
{
    public static Control Make(Music music, string suffix = "", double size = Fonts.Body, IBrush? brush = null, IBrush? highlight = null)
    {
        var plain = brush ?? Look.Secondary;
        var bright = highlight ?? Look.Text;
        if (music.ArtistNames.Count == 0) return UI.Text(music.Subtitle + suffix, size, brush: plain);
        // A narrow space shortens the names; the commas and the suffix stay whole.
        var parts = new List<Control>();
        foreach (var name in music.ArtistNames)
        {
            if (parts.Count > 0) parts.Add(UI.Text(", ", size, brush: plain));
            var text = UI.Text(name, size, brush: plain);
            parts.Add(new Pressable(text, () => Shell.Model.OpenArtist(name, music), (over, pressed) =>
            {
                text.Foreground = over ? bright : plain;
                text.TextDecorations = over ? TextDecorations.Underline : null;
                text.Opacity = pressed ? 0.5 : 1;
            }) { Focusable = false }.Fit());
        }
        if (suffix.Length > 0) parts.Add(UI.Text(suffix, size, brush: plain));
        return new Stack(Orientation.Horizontal, 0, parts.ToArray()) { VerticalAlignment = VerticalAlignment.Center };
    }
}

/// A heart for a song of Spotify, YouTube Music or SoundCloud: filled while it is in the service's list of
/// likes, an outline otherwise. A click likes it there, or takes the like back. Unseen for a song that
/// cannot be liked (a file on this PC, a service signed out or whose likes are not read yet).
public sealed class LikeButton : Decorator
{
    private readonly State<Music?> music = new(null);
    private readonly State<IBrush?> over = new(null);

    public Music? Music { set => music.Value = value; }
    /// The colour on a selected row.
    public IBrush? Selected { set => over.Value = value; }

    public LikeButton(Music? song = null, double size = 13)
    {
        music.Value = song;
        var palette = Look.Current;
        var icon = new Icon("heart", size);
        var button = Buttons.Symbol(icon, "", () => { if (music.Peek is { } current) Shell.Model.ToggleLike(current); }, size + 10);
        Child = button;
        VerticalAlignment = VerticalAlignment.Center;
        this.Track(_ =>
        {
            IsVisible = music.Value is { } current && Shell.Model.CanLike(current);
            if (!IsVisible) return;
            var liked = Shell.Model.IsLiked(music.Value!);
            icon.Symbol = liked ? "heart.fill" : "heart";
            icon.Ink(over.Value ?? (liked ? palette.Ink : palette.Secondary));
            var list = AppModel.LikesListName(music.Value!.Source);
            button.Tip(liked ? $"Remove from {list}" : $"Add to {list}");
        });
    }
}

/// The controls of what is playing, on the mini player, the large one, the full screen video and in the tray.
public static class PlayerControls
{
    private static Player Player => Player.Shared;

    /// The round chevron that opens the large player from the mini player, pointing up, and closes it again.
    public static Pressable Toggle(bool opens, Action click) => new Pressable(
        UI.Box(new Icon(opens ? "chevron.up" : "chevron.down", 13, Look.Text), Look.TextAt(0.12), 15).Size(30, 30), click)
        .Tip(opens ? "Show Now Playing" : "Close Now Playing (Esc)");

    /// The artist and service of the current track, or the player's error in red. With [links], each
    /// artist's name opens their page.
    public static Control Subtitle(double size, bool links = true)
    {
        var palette = Look.Current;
        return new Live(() =>
        {
            if (Player.Message is { } message) return UI.Text(message, size, brush: palette.Red).Tip(message);
            if (Player.Current is not { } current) return UI.Text("", size);
            if (links && current.ArtistNames.Count > 0) return ArtistLinks.Make(current, " · " + current.Source.Label(), size);
            // A local file may have no artist: then only where it comes from.
            return UI.Text(string.Join(" · ", new[] { current.Subtitle, current.Source.Label() }.Where(part => part.Length > 0)), size, brush: palette.Secondary);
        });
    }

    /// Previous, play or pause, next; with [modes], shuffle before them and repeat after.
    public static Control Transport(double scale, bool modes = false)
    {
        var palette = Look.Current;
        var play = new Icon("play.fill", 17 * scale, Look.OnAccent);
        var disc = UI.Box(play, Look.Accent, 15 * scale).Size(30 * scale, 30 * scale);
        var spinner = new Spinner(scale > 1.2 ? 26 : 16);
        var middle = new Pressable(UI.Layers(disc, spinner), Player.TogglePlayPause, (_, pressed) => disc.Background = pressed ? Look.AccentDeep : Look.Accent, 0.94);
        var next = Buttons.Symbol(new Icon("forward.fill", 17 * scale, palette.Text), "Next", Player.Next, 24 * scale);
        return UI.Row(20 * scale,
            modes ? Shuffle(scale) : null,
            Buttons.Symbol(new Icon("backward.fill", 17 * scale, palette.Text), "Previous", Player.Previous, 24 * scale),
            middle, next,
            modes ? Repeat(scale) : null).Center().Track(row =>
        {
            row.IsEnabled = Player.Current is not null;
            next.IsEnabled = Player.HasNext;
            play.Symbol = Player.IsPlaying ? "pause.fill" : "play.fill";
            // While loading it stays, unseen, under the spinner, so the controls keep their height.
            disc.Opacity = Player.IsLoading ? 0 : 1;
            spinner.IsVisible = Player.IsLoading;
            middle.Tip(Player.IsPlaying ? "Pause" : "Play");
        });
    }

    private static Control Shuffle(double scale) => Mode(scale, "shuffle", Player.ToggleShuffle, button =>
    {
        // Only a queue of two songs or more has an order to change.
        button.IsEnabled = Player.IsShuffled || Player.Queue.Count > 1;
        button.Tip(Player.IsShuffled ? "Shuffle is on. Click to play the list in its order." : "Shuffle is off. Click to play the rest of the list at random.");
        return (Player.IsShuffled, "shuffle");
    });

    private static Control Repeat(double scale) => Mode(scale, "repeat", Player.CycleRepeat, button =>
    {
        button.Tip(Player.RepeatMode switch
        {
            RepeatMode.Off => "Repeat is off. Click to repeat the whole list.",
            RepeatMode.All => "Repeating the whole list. Click to repeat the current song.",
            _ => "Repeating the current song. Click to turn repeat off.",
        });
        return (Player.RepeatMode != RepeatMode.Off, Player.RepeatMode == RepeatMode.One ? "repeat.one" : "repeat");
    });

    /// A round button that is lime while its mode is on and grey while it is off.
    private static Control Mode(double scale, string symbol, Action click, Func<Pressable, (bool On, string Symbol)> state)
    {
        var palette = Look.Current;
        var icon = new Icon(symbol, 14 * scale);
        var box = UI.Box(icon, null, 14 * scale).Size(28 * scale, 28 * scale);
        bool on = false, hover = false;
        void Draw()
        {
            icon.Ink(on ? palette.Ink : palette.Secondary);
            box.Background = on ? palette.InkAt(hover ? 0.24 : 0.16) : palette.TextAt(hover ? 0.08 : 0);
        }
        var button = new Pressable(box, click, (over, _) => { hover = over; Draw(); }, 0.88);
        return button.Track(_ =>
        {
            (on, icon.Symbol) = state(button);
            Draw();
        });
    }

    /// The position slider with elapsed and total time. A drag seeks when it ends.
    public static Control Scrubber(bool compact)
    {
        var palette = Look.Current;
        var slider = new SlideBar(compact) { KeyStep = 0.02 };
        var (elapsed, total) = (UI.Digits("0:00", Fonts.Caption, palette.Secondary), UI.Digits("0:00", Fonts.Caption, palette.Secondary));
        slider.Moved = seconds => elapsed.Text = Time(seconds);
        slider.Released = Player.Seek;
        Avalonia.Automation.AutomationProperties.SetName(slider, "Position");
        Control view = compact ? UI.Row(8, elapsed, slider.Grow(), total)
            : UI.Column(1, slider, UI.Row(0, elapsed, UI.Spacer(), total));
        return view.Track(_ =>
        {
            slider.IsEnabled = Player.Current is not null;
            slider.Maximum = Math.Max(Player.Duration, 1);
            slider.Value = Player.Position;
            if (!slider.Dragging) elapsed.Text = Time(Player.Position);
            total.Text = Time(Player.Duration);
        });
    }

    private static string Time(double seconds) => double.IsFinite(seconds) && seconds >= 1 ? Format.Duration((long)(seconds * 1000)) : "0:00";

    public static Control Volume(double width)
    {
        var slider = new SlideBar(compact: true) { Width = width, Moved = value => Player.Volume = value };
        slider.Track(_ => slider.Value = Player.Volume);
        return UI.Row(6, new Icon("speaker.low.fill", 11, Look.Secondary), slider, new Icon("speaker.waves", 12, Look.Secondary)).Tip("Volume");
    }

    /// Chooses the device Unify plays through: the PC's own choice, or the built-in speakers, headphones or any
    /// other output, for Unify alone, or a Sonos room. Grey while it follows the PC, lime otherwise.
    public static Control Output(double size = 22)
    {
        var palette = Look.Current;
        var outputs = AudioOutputs.Shared;
        var icon = new Icon("speaker.wave", size * 0.6);
        Pressable button = null!;
        void Here(string? device)
        {
            Player.OutputDevice = device;
            Player.PlayOn(null);
        }
        IEnumerable<MenuEntry?> Entries()
        {
            var room = Player.SonosRoom;
            yield return new(outputs.SystemDefault is { } name ? $"Same as the PC ({name})" : "Same as the PC", () => Here(null), Checked: room is null && Player.OutputDevice is null);
            yield return null;
            foreach (var device in outputs.Devices)
                yield return new(device.Name, () => Here(device.Name), Checked: room is null && Player.OutputDevice == device.Name, Icon: device.Symbol);
            // The room playing stays listed while the server cannot be asked.
            var rooms = Sonos.Shared.Rooms.ToList();
            if (room is not null && rooms.All(other => other.Id != room.Id)) rooms.Add(room);
            if (rooms.Count > 0) yield return null;
            foreach (var other in rooms) yield return new(other.Name, () => Player.PlayOn(other), Checked: other.Id == room?.Id, Icon: "hifispeaker");
        }
        button = Buttons.Symbol(icon, "", () => Menus.Drop(button, Entries()), size);
        return button.Track(_ =>
        {
            if (Player.SonosRoom is { } room)
            {
                icon.Symbol = "hifispeaker";
                icon.Ink(palette.Ink);
                button.Tip("Play Through: " + room.Name);
                return;
            }
            var current = Player.OutputDevice ?? outputs.SystemDefault;
            icon.Symbol = current is null ? "speaker.wave" : new AudioOutput(current).Symbol;
            icon.Ink(Player.OutputDevice is null ? palette.Secondary : palette.Ink);
            button.Tip("Play Through: " + (current ?? "the PC’s output"));
        });
    }
}

/// The mini player along the bottom of the window. Its expand button opens the large player.
public static class PlayerBar
{
    public static Control Make()
    {
        var player = Player.Shared;
        var expand = PlayerControls.Toggle(opens: true, () => Shell.Model.NowPlayingShown = true);
        expand.Track(button => button.IsEnabled = player.Current is not null);
        var cover = new Artwork(52);
        cover.Track(_ => cover.Url = player.Current?.ImageUrl);
        var title = UI.Text("", Fonts.Body, FontWeight.Bold);
        title.Track(_ => title.Text = player.Current?.Title ?? "Not playing");
        var like = new LikeButton(size: 14);
        like.Track(_ => like.Music = player.Current);
        var song = UI.Row(12, cover, UI.Column(3, title, PlayerControls.Subtitle(Fonts.Subheadline)).At(HorizontalAlignment.Left, VerticalAlignment.Center).Fit(), like);
        var middle = UI.Column(6, PlayerControls.Transport(1, modes: true), PlayerControls.Scrubber(compact: true));
        middle.MaxWidth = 640;
        var right = UI.Row(12, PlayerControls.Output(), PlayerControls.Volume(110), expand);
        var grid = new Grid { ColumnDefinitions = new("*,20,2*,20,*"), Margin = new(20, 12) };
        grid.ColumnDefinitions[0].MinWidth = 220;
        grid.ColumnDefinitions[0].MaxWidth = 340;
        grid.ColumnDefinitions[2].MinWidth = 240;
        grid.ColumnDefinitions[4].MinWidth = 232;
        grid.ColumnDefinitions[4].MaxWidth = 340;
        foreach (var (control, column) in new (Control, int)[] { (song.At(HorizontalAlignment.Left, VerticalAlignment.Center), 0), (middle, 2), (right.At(HorizontalAlignment.Right, VerticalAlignment.Center), 4) })
        {
            Grid.SetColumn(control, column);
            grid.Children.Add(control);
        }
        return UI.Column(0, UI.Line(), UI.Box(grid, Look.Raised));
    }
}
