using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;

namespace Unify;

/// What is asked over the window. The model says what for; the first of them shows.
public static class Dialogs
{
    /// The dialog shown: Escape cancels it, Enter does [Default].
    public sealed record Shown(Action Cancel, Action? Default);
    public static Shown? Open { get; private set; }

    private sealed record Question(string Title, string Message, string Act, Action Do);
    private static readonly State<Question?> asked = new(null);

    /// Asks before something that cannot be undone.
    public static void Ask(string title, string message, string act, Action then) => asked.Value = new(title, message, act, then);

    public static Control? Current()
    {
        var model = Shell.Model;
        Open = null;
        if (model.Notice is { } notice) return Alert(notice.Title, notice.Message, "OK", () => model.Notice = null, null);
        if (asked.Value is { } question) return Alert(question.Title, question.Message, question.Act, question.Do, () => asked.Value = null, destructive: true);
        if (model.PlaylistToRemove is { } playlist)
            return Alert($"Delete “{playlist.Title}”?", "It is removed from this PC. If it came from a CSV file, that file is not touched.", "Delete Playlist",
                () => model.RemoveLocalPlaylist(playlist.Id), () => model.PlaylistToRemove = null, destructive: true);
        if (model.LocalFilesToRemove is { } files)
            return Alert(files.Count == 1 ? $"Remove “{files[0].Title}” from Unify?" : $"Remove {files.Count} files from Unify?",
                "They are taken out of Local Audio Files and your local playlists. The files stay on this PC.", "Remove",
                () => model.RemoveLocalFiles(files), () => model.LocalFilesToRemove = null, destructive: true);
        if (model.LocalFolderToRemove is { } folder)
            return Alert($"Remove the folder “{folder.Title}” from Unify?", "Its songs are taken out of Local Audio Files and your local playlists. The folder and its files stay on this PC.", "Remove Folder",
                () => model.RemoveLocalFolder(folder.Id), () => model.LocalFolderToRemove = null, destructive: true);
        if (model.CreatingPlaylist)
            return Name("New Playlist", "A playlist kept on this PC. Add songs to it from any list with the context menu.", "", "Create",
                name => model.CreateLocalPlaylist(name), () => model.CreatingPlaylist = false);
        if (model.PlaylistToRename is { } renamed)
            return Name("Rename Playlist", null, Reaction.Untracked(() => model.Local.Playlist(renamed.Id)?.Name ?? ""), "Rename",
                name => model.RenameLocalPlaylist(renamed.Id, name), () => model.PlaylistToRename = null);
        if (model.AddingToPlaylist is { } addition)
        {
            void Close() => model.AddingToPlaylist = null;
            return Over(Reaction.Untracked(() => new AddToPlaylist(addition, Close)), 400, Close, null);
        }
        if (Updater.Shared.Changelog is { } news && !model.Onboarding)
            return Over(ChangelogView.Make(news.Version, news.Notes, Updater.Shared.DismissChangelog), 440, Updater.Shared.DismissChangelog, Updater.Shared.DismissChangelog);
        return null;
    }

    private static Control Alert(string title, string message, string act, Action then, Action? close, bool destructive = false) =>
        Form(title, message, null, act, then, close, destructive);

    private static Control Name(string title, string? message, string before, string act, Action<string> then, Action close)
    {
        var field = new Field("Name") { Text = before }.Focused();
        return Form(title, message, field, act, () => then(field.Text), close, false);
    }

    private static Control Form(string title, string? message, Control? field, string act, Action then, Action? close, bool destructive)
    {
        void Do() { close?.Invoke(); then(); }
        var buttons = new Avalonia.Controls.Primitives.UniformGrid { Rows = 1, ColumnSpacing = 8 };
        if (close is not null) buttons.Children.Add(Choice("Cancel", close, false, false));
        buttons.Children.Add(Choice(act, Do, !destructive, destructive));
        return Over(UI.Column(0, UI.Text(title, Fonts.Title3, FontWeight.Bold, lines: 0), message is null ? null : UI.Text(message, Fonts.Callout, brush: Look.Secondary, lines: 0).Pad(0, 8, 0, 0),
            field?.Pad(0, 14, 0, 0), buttons.Pad(0, 18, 0, 0)).Pad(20, 20), 340, close ?? Do, destructive ? null : Do);
    }

    private static Control Choice(string label, Action click, bool main, bool destructive)
    {
        var palette = Look.Current;
        var text = UI.Text(label, weight: FontWeight.Medium, brush: main ? Look.OnAccent : destructive ? palette.Red : palette.Text).Center();
        IBrush Ground(bool over, bool pressed) => main ? pressed ? Look.AccentDeep : Look.Accent : palette.TextAt(pressed ? 0.2 : over ? 0.13 : 0.09);
        var box = UI.Box(text, Ground(false, false), 8, new(10, 7));
        return new Pressable(box, click, (over, pressed) => box.Background = Ground(over, pressed)) { HorizontalAlignment = HorizontalAlignment.Stretch };
    }

    /// A card over the dimmed window.
    private static Control Over(Control content, double width, Action cancel, Action? main)
    {
        Open = new(cancel, main);
        var card = new Border
        {
            Child = content, Width = width, Background = Look.Current.Floating, CornerRadius = new(14), BorderBrush = Look.Separator, BorderThickness = new(1),
            BoxShadow = new(new BoxShadow { Blur = 48, OffsetY = 16, Color = Look.Rgb(0, 0.45) }),
        }.Center();
        // The dimmed ground takes the pointer, and the keyboard stays within.
        var layer = UI.Layers(UI.Box(null, Look.Brush(0, 0.35)), card);
        layer.Focusable = true;
        KeyboardNavigation.SetTabNavigation(layer, KeyboardNavigationMode.Cycle);
        layer.AttachedToVisualTree += (_, _) => Dispatcher.UIThread.Post(() => { if (!layer.IsKeyboardFocusWithin) layer.Focus(); }, DispatcherPriority.Background);
        return layer.FadesIn(150);
    }
}

/// Chooses the playlist that songs go to, or makes a new one on this PC with them. Songs of one service
/// can also go to the listener's own playlists there: Spotify, YouTube Music or SoundCloud.
public sealed class AddToPlaylist : UserControl
{
    private const double Cover = 40;
    private static AppModel Model => Shell.Model;
    private readonly PlaylistAddition addition;
    private readonly Action close;
    private readonly MusicSource? service;
    /// The playlist the songs just went to: it is ticked for a moment before the dialog closes.
    private readonly State<string?> addedTo = new(null), sending = new(null), failure = new(null), youTubeError = new(null);
    /// The YouTube Music playlists the songs can go to, once YouTube Music has listed them.
    private readonly State<IReadOnlyList<(Music Playlist, bool ContainsAll)>?> youTube = new(null);
    private readonly State<bool> naming = new(false);

    public AddToPlaylist(PlaylistAddition addition, Action close)
    {
        (this.addition, this.close) = (addition, close);
        service = Model.ServiceFor(addition.Tracks);
        var tracks = addition.Tracks;
        var subject = tracks.Count == 1 ? tracks[0].Subtitle.Length == 0 ? $"“{tracks[0].Title}”" : $"“{tracks[0].Title}” by {tracks[0].Subtitle}" : Format.SongCount(tracks.Count);
        var list = UI.Scroll(UI.Column(2, service is null ? null : Section("On This PC"), new Live(NewPlaylist), new Live(Here), new Live(There)).Pad(10, 10));
        (list.MinHeight, list.MaxHeight) = (140, 420);
        var problem = UI.Text("", Fonts.Callout, brush: Look.Red, lines: 2);
        problem.Track(_ => problem.Text = failure.Value);
        Content = UI.Column(0, UI.Column(4, UI.Text("Add to Playlist", Fonts.Title2, FontWeight.Bold), UI.Text(subject, brush: Look.Secondary)).Pad(20, 20), UI.Line(), list, UI.Line(),
            UI.Row(8, problem.Grow(), Buttons.Push("Cancel", close)).Pad(16, 16));
        this.Track(_ => IsEnabled = addedTo.Value is null && sending.Value is null);
        if (service == MusicSource.YoutubeMusic) AttachedToVisualTree += async (_, _) =>
        {
            try { youTube.Value = await Model.YouTubePlaylistChoices(tracks); } catch (Exception error) { youTubeError.Value = error.Message; }
        };
    }

    private static Control Section(string title) => UI.Text(title, Fonts.Subheadline, FontWeight.SemiBold, Look.Secondary).Pad(6, 0, 6, 2);

    private static Control Note(string text)
    {
        var note = UI.Text(text, Fonts.Callout, brush: Look.Secondary, lines: 0);
        note.TextAlignment = TextAlignment.Center;
        return note.Pad(0, 16);
    }

    private Control NewPlaylist()
    {
        var tile = SymbolTile.Make("plus", Look.LimeTile, Cover, Look.OnAccent);
        if (!naming.Value) return Choice(UI.Row(12, tile, UI.Text("New Playlist…")), () => naming.Value = true);
        var field = new Field("Playlist Name").Focused();
        void Create() => Finish(Model.CreateLocalPlaylist(field.Text, addition.Tracks, opening: false).Id);
        field.Submit = Create;
        field.VerticalAlignment = VerticalAlignment.Center;
        return UI.Row(12, tile, field.Grow(), Buttons.Push("Create", Create)).Pad(6, 6);
    }

    private Control Here()
    {
        var all = Model.Local.All;
        if (all.Count == 0) return Note("No playlists on this PC yet.");
        return UI.Column(2, all.Select(playlist =>
        {
            var already = addition.Tracks.Count > 0 && addition.Tracks.All(playlist.Contains);
            return Row(playlist.Music, Format.SongCount(playlist.Tracks.Count), already, () => { Model.Local.Add(addition.Tracks, playlist.Id); Finish(playlist.Id); });
        }).ToArray());
    }

    private Control? There()
    {
        if (service is not { } from) return null;
        IReadOnlyList<(Music Playlist, bool ContainsAll)>? choices = from switch
        {
            MusicSource.Spotify => Model.EditableSpotifyPlaylists.Select(playlist => (playlist, HoldsAll(playlist))).ToList(),
            MusicSource.SoundCloud => Model.EditableSoundCloudPlaylists.Select(playlist => (playlist, HoldsAll(playlist))).ToList(),
            _ => youTube.Value,
        };
        var rows = choices is null ? [youTubeError.Value is { } error ? Note(error) : new Spinner().Pad(0, 16)]
            : choices.Count == 0 ? [Note($"You have no {from.Label()} playlists of your own.")]
            : choices.Select(choice => Row(choice.Playlist, from == MusicSource.SoundCloud ? choice.Playlist.Note : choice.Playlist.Subtitle, choice.ContainsAll, () => Send(choice.Playlist))).ToArray();
        return UI.Column(2, rows.Prepend(Section(from.Label()).Pad(6, 10, 6, 2)).ToArray());
    }

    /// Whether [playlist] has every song already. Known only for a list read this session; otherwise the
    /// songs are simply added.
    private bool HoldsAll(Music playlist) =>
        Model.CachedList(SidebarItem.Of(playlist)) is { } list && addition.Tracks.All(list.Tracks.Select(track => track.Id).ToHashSet() is var ids ? track => ids.Contains(track.Id) : _ => false);

    private Control Row(Music playlist, string detail, bool already, Action click)
    {
        var note = UI.Text("", Fonts.Caption, brush: Look.Secondary);
        var tick = new Icon("check.fill", 15, Look.Ink);
        var spinner = new Spinner();
        var row = Choice(UI.Row(12, new Artwork(Reaction.Untracked(() => Model.CoverOf(playlist)), Cover),
            UI.Column(2, UI.Text(playlist.Title), note).Grow().At(HorizontalAlignment.Stretch, VerticalAlignment.Center), spinner, tick), click);
        return row.Track(_ =>
        {
            var just = addedTo.Value == playlist.Id;
            note.Text = already && !just ? "Already added" : detail;
            note.IsVisible = note.Text.Length > 0;
            spinner.IsVisible = sending.Value == playlist.Id;
            tick.IsVisible = !spinner.IsVisible && (just || already);
            row.IsEnabled = !already || just;
        });
    }

    /// A full-width choice in a list: a tint while the pointer is over it, deeper and a little smaller while
    /// it is pressed, faded when it cannot be chosen.
    private static Pressable Choice(Control content, Action click)
    {
        var palette = Look.Current;
        var box = UI.Box(content, Brushes.Transparent, 8, new(6));
        return new(box, click, (over, pressed) => box.Background = palette.TextAt(pressed ? 0.16 : over ? 0.07 : 0), 0.98, 0.55) { HorizontalAlignment = HorizontalAlignment.Stretch };
    }

    private async void Send(Music playlist)
    {
        sending.Value = playlist.Id;
        failure.Value = null;
        try
        {
            await Model.AddToServicePlaylist(addition.Tracks, playlist);
            Finish(playlist.Id);
        }
        catch (Exception error) { failure.Value = error.Message; }
        finally { sending.Value = null; }
    }

    /// Ticks the playlist, then closes the dialog.
    private async void Finish(string id)
    {
        addedTo.Value = id;
        await Task.Delay(450);
        close();
    }
}
