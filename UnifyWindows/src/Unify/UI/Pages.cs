using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;

namespace Unify;

/// The page chosen in the sidebar, or opened by a link.
public static class Pages
{
    public static Control Make(SidebarItem item)
    {
        var model = Shell.Model;
        switch (item.Kind)
        {
            case PageKind.Home: return new HomePage();
            case PageKind.Search: return new SearchPage();
            case PageKind.Settings: return SettingsPages.Settings();
            case PageKind.Accounts: return SettingsPages.Accounts();
            case PageKind.SpotifyLiked: return new CollectionPage(item, () => "Liked Songs", () => "Spotify");
            case PageKind.SoundCloudLikes: return new CollectionPage(item, () => "Likes", () => "SoundCloud");
            case PageKind.LocalFolder: return new CollectionPage(item, () => LocalFiles.Shared.Name(item.Folder!), () => LocalFiles.Shared.Folder(item.Folder!)?.Path ?? "Local Audio Files");
            case PageKind.Artist: return new ArtistPageView(item.Artist!);
        }
        var playlist = item.Playlist!;
        // A local playlist's name can change while its page is open.
        return new CollectionPage(item, () => model.Local.Playlist(playlist.Id)?.Name ?? playlist.Title,
            () => string.Join(" · ", new[] { playlist.Source.Label(), Owner(playlist) }.Where(part => part.Length > 0)), () => model.CoverOf(playlist));
    }

    /// Your own Spotify playlists show your display name rather than your generated username.
    private static string Owner(Music playlist)
    {
        if (playlist.Source == MusicSource.Local) return "";
        if (playlist.Owner is not { } owner) return playlist.Subtitle;
        return Shell.Model.SpotifyProfile is { } profile && playlist.Source == MusicSource.Spotify && owner == profile.Username ? profile.DisplayName ?? owner : owner;
    }

    /// Play and shuffle, as a list's page and an artist's have them.
    public static (Pressable Play, Pressable Shuffle) PlayButtons(Action<bool> play) =>
        (Buttons.AccentCircle("play.fill", 52, "Play", () => play(false)), Buttons.Circle("shuffle", "Shuffle", () => play(true), 44, filled: true));
}

/// A playlist or a list of likes: its header, then its tracks in the chosen order.
public sealed class CollectionPage : UserControl
{
    private static AppModel Model => Shell.Model;
    private readonly SidebarItem item;
    private readonly State<TrackList> loaded = new(TrackList.Empty);
    private readonly State<bool> loading = new(false), renaming = new(false), searching = new(false);
    private readonly State<string?> error = new(null);
    /// Searching within the list: what the field holds.
    private readonly State<string> query = new("");
    /// The order of a page that keeps none (an artist's songs), for as long as it is open.
    private readonly State<TrackOrder> pageOrder = new(TrackOrder.Original);
    private readonly State<View> view = new(new(TrackList.Empty, new([], null, null, TrackOrder.Original), 0, false));

    /// What is shown: the list, the songs of it in view, how many it has, and whether a search narrows it.
    private sealed record View(TrackList List, TableContent Table, int Count, bool Filtering);

    private Music? Local => item.Playlist is { Source: MusicSource.Local } playlist ? playlist : null;
    /// A folder added from this PC (not Added Files): its songs are what is in it on disk.
    private string? DiskFolder => item.Folder is { } folder && folder != LocalFileIds.AddedFiles ? folder : null;
    /// The order the songs are listed and played in, kept for the list where it can be.
    private TrackOrder Order
    {
        get => item.CacheKey is null ? pageOrder.Value : Model.Order(item);
        set { if (item.CacheKey is null) pageOrder.Value = value; else Model.SetOrder(value, item); }
    }

    public CollectionPage(SidebarItem item, Func<string> title, Func<string> subtitle, Func<IReadOnlyList<string>>? cover = null)
    {
        this.item = item;
        var tall = new Artwork(120);
        this.Track(_ =>
        {
            var list = Model.CachedList(item) ?? loaded.Value;
            var ordered = list.Ordered(Order);
            // The songs shown: all of them, or those the search finds, with their places in the whole list.
            var places = TrackSearch.Places(ordered, query.Value);
            var filtering = places.Count != ordered.Count || query.Value.Trim().Length > 0;
            view.Value = new(list, new(filtering ? places.Select(place => ordered[place]).ToList() : ordered, Model.ContextFor(item), filtering ? places : null, Order), ordered.Count, filtering);
        });
        tall.Track(_ => tall.Urls = cover?.Invoke() is { Count: > 0 } known ? known : MusicText.PlaylistCover(view.Value.List.Tracks));
        var (line, count) = (UI.Text("", Fonts.Subheadline, brush: Look.Secondary), UI.Text("", Fonts.Subheadline, brush: Look.Secondary));
        line.Track(_ => line.Text = subtitle());
        count.Track(_ => count.Text = loading.Value ? "Loading…"
            : view.Value.Filtering ? $"{view.Value.Table.Tracks.Count} of {Format.SongCount(view.Value.Count)}" : Format.SongCount(view.Value.Count));
        var source = Model.ContextFor(item)?.Source;
        var header = UI.Row(16, SourceIcon.Badged(tall, source, 120).Size(120, 120),
            UI.Column(6, line, Title(title), count).Grow().At(HorizontalAlignment.Stretch, VerticalAlignment.Bottom)).Pad(20, 20, 20, 14);

        var (play, shuffle) = Pages.PlayButtons(shuffled => { if (view.Peek.Table is { } table) Player.Shared.Play(table.Tracks, 0, table.Context, shuffled); });
        play.Track(_ => play.IsEnabled = shuffle.IsEnabled = view.Value.Table.Tracks.Count > 0);
        var controls = UI.Row(14, play, shuffle, UI.Spacer(12), UI.Row(4, item.Artist is null ? Search(title) : null, Actions(title))).Pad(20, 0, 20, 12);

        var problem = UI.Text("", brush: Look.Red, lines: 3).Pad(20, 0, 20, 8);
        problem.Track(_ => { problem.IsVisible = error.Value is not null; problem.Text = error.Value; });

        var table = new TrackTable(() => view.Value.Table, order => Order = order);
        var empty = new Live(Empty);
        table.Track(_ => table.IsVisible = !IsEmpty());
        Content = UI.Column(0, header, controls, problem, UI.Layers(table, empty).Grow());

        // Files dropped on Added Files or a local playlist are added to it.
        if (item.Folder == LocalFileIds.AddedFiles || Local is not null)
        {
            DragDrop.SetAllowDrop(this, true);
            Background = Brushes.Transparent;
            AddHandler(DragDrop.DragOverEvent, (_, args) => args.DragEffects = args.DataTransfer.Contains(DataFormat.File) ? DragDropEffects.Copy : DragDropEffects.None);
            AddHandler(DragDrop.DropEvent, (_, args) =>
            {
                var files = args.DataTransfer.TryGetFiles()?.Select(file => file.TryGetLocalPath()).OfType<string>().ToList();
                if (files is { Count: > 0 }) _ = Model.AddLocalFiles(files, Local?.Id);
            });
        }
        AttachedToVisualTree += (_, _) => _ = Open();
    }

    private async Task Open()
    {
        // An added folder is searched again each time its page opens.
        if (DiskFolder is not null) await Rescan();
        await Load(reload: false);
    }

    private async Task Rescan()
    {
        loading.Value = true;
        await Model.RescanLocalFolder(DiskFolder!);
        loading.Value = false;
    }

    private async Task Load(bool reload)
    {
        error.Value = null;
        if (!reload && Model.CachedList(item) is { } known) { loaded.Value = known; return; }
        loading.Value = true;
        try { loaded.Value = await Model.TrackListOf(item, reload); }
        catch (OperationCanceledException) { }
        catch (Exception problem) { error.Value = problem.Message; }
        finally { loading.Value = false; }
    }

    private bool IsEmpty() => item.Folder is not null && view.Value.Count == 0 && !loading.Value || view.Value is { Filtering: true, Table.Tracks.Count: 0 };

    private Control? Empty()
    {
        if (!IsEmpty()) return null;
        if (view.Value.Filtering) return EmptyState.NoResults(query.Value.Trim());
        if (DiskFolder is not null) return EmptyState.Make("folder", "No Audio Files", "This folder holds no songs that can play on this PC.");
        Pressable add = null!;
        add = Buttons.Push("Add Folders or Files…", () => Menus.Drop(add, Sidebar.AddFiles()));
        return EmptyState.Make("note", "No Added Files", "Add a folder to list the songs in it, or add songs on their own: they play from where they are, without a connection.", add);
    }

    /// The magnifier among the list's icons; clicked, it opens into a field that narrows the list to the
    /// songs whose title, artist or album hold what is typed. Its close button or Escape closes it and shows
    /// the whole list again; so does clicking away while it is empty.
    private Control Search(Func<string> title) => new Live(() =>
    {
        if (!searching.Value) return Buttons.Circle("search", "Search in List (Ctrl+F)", FindInList);
        var box = new SearchBox($"Search in {Reaction.Untracked(title)}", 240, 30, CloseSearch);
        box.Field.Focused();
        box.Field.Box.TextChanged += (_, _) => query.Value = box.Field.Text;
        box.Field.Box.LostFocus += (_, _) => { if (query.Peek.Trim().Length == 0) CloseSearch(); };
        return box.FadesIn();
    });

    public void FindInList() { if (item.Artist is null) searching.Value = true; }

    private void CloseSearch()
    {
        query.Value = "";
        searching.Value = false;
    }

    /// The list's name. A local playlist's is renamed in place: double-click it or use the pencil, then Enter
    /// or a click elsewhere keeps the new name and Escape the old one.
    private Control Title(Func<string> title) => new Live(() =>
    {
        if (renaming.Value && Local is { } local)
        {
            var before = Reaction.Untracked(title);
            var field = new Field("Playlist Name", size: Fonts.LargeTitle, plain: true, weight: FontWeight.Bold) { Text = before }.Focused();
            field.Submit = () => renaming.Value = false;
            field.Cancel = () => { field.Text = before; renaming.Value = false; };
            field.Box.LostFocus += (_, _) => { Model.RenameLocalPlaylist(local.Id, field.Text); renaming.Value = false; };
            field.DetachedFromVisualTree += (_, _) => Model.RenameLocalPlaylist(local.Id, field.Text);
            return field;
        }
        var text = UI.Text(title(), Fonts.LargeTitle, FontWeight.Bold, lines: 2);
        if (Local is null) return text;
        text.Tip("Double-click to rename").Clickable();
        text.DoubleTapped += (_, _) => renaming.Value = true;
        // A local playlist's pencil sits right after its name.
        return UI.Row(6, text.Fit(), Buttons.Circle("pencil", "Rename", () => renaming.Value = true, 28)).Left();
    });

    /// Icon buttons, each named by its tooltip.
    private Control Actions(Func<string> title)
    {
        // An artist's list is already ranked by plays.
        if (item.Artist is { } artist)
            return Buttons.Circle("search", $"Find More by {artist.Name}", () => { Model.SearchQuery = artist.Name; Model.Open(SidebarItem.Search); });
        Pressable? add = null, sort = null, more = null, again = null;
        if (item.Folder == LocalFileIds.AddedFiles) add = Buttons.Circle("plus", "Add Folders or Files…", () => Menus.Drop(add!, Sidebar.AddFiles()));
        sort = Buttons.Circle("sort", "Sort", () => Menus.Drop(sort!, Orders()));
        sort.Track(_ => sort.Tip("Sort: " + Order.Label));
        if (Local is { } local)
            more = Buttons.Circle("more", "More", () => Menus.Drop(more!,
            [
                new("Export as CSV…", () => Platform.ExportPlaylist(local.Id)), null,
                new("Delete Playlist…", () => Model.PlaylistToRemove = local, Destructive: true),
            ]));
        else if (item.Folder is null) again = Buttons.Circle("refresh", "Reload", () => _ = Load(reload: true));
        else if (DiskFolder is not null) again = Buttons.Circle("refresh", "Search the Folder Again", () => _ = Rescan());
        again?.Track(_ => again.IsEnabled = !loading.Value);
        return UI.Row(4, add,
            DiskFolder is { } folder ? Buttons.Circle("folder", "Show in Explorer", () => { if (LocalFiles.Shared.PathOfFolder(folder) is { } path) Platform.Reveal([path]); }) : null,
            sort, AppModel.CanDownload(item) ? DownloadButton.Make(item, title) : null, more, again,
            DiskFolder is not null ? Buttons.Circle("trash", "Remove Folder", () => Model.LocalFolderToRemove = Model.ContextFor(item)) : null);
    }

    /// The list's own orders, then a column and its direction, as the table's headers set them.
    private IEnumerable<MenuEntry?> Orders()
    {
        var now = Order;
        foreach (var order in TrackOrder.ListOrders) yield return new(order.Label, () => Order = order, Checked: now == order);
        yield return null;
        yield return new("Sort by Column", Enabled: false);
        foreach (var column in Enum.GetValues<TrackColumn>()) yield return new(column.Label(), () => Order = TrackOrder.By(column, now.Ascending), Checked: now.Column == column);
        yield return null;
        foreach (var ascending in new[] { true, false })
            yield return new(ascending ? "Ascending" : "Descending", now.Column is { } column ? () => Order = TrackOrder.By(column, ascending) : null, Checked: now.Column is not null && now.Ascending == ascending);
    }
}

/// Searches the local files and the chosen services as the query is typed in the header's search field;
/// Enter searches at once.
public sealed class SearchPage : UserControl
{
    private static AppModel Model => Shell.Model;
    private static readonly (string Label, MusicSource? Value)[] Scopes =
        [("All", null), ("Spotify", MusicSource.Spotify), ("YouTube Music", MusicSource.YoutubeMusic), ("SoundCloud", MusicSource.SoundCloud), ("Local Files", MusicSource.File)];

    /// What the last finished search found; the artists' and playlists' pages open from the rows above the songs.
    private sealed record Outcome(string Query, IReadOnlyList<Music> Tracks, IReadOnlyList<Music> Artists, IReadOnlyList<Music> Playlists, IReadOnlyList<string> Errors)
    {
        public bool IsEmpty => Tracks.Count == 0 && Artists.Count == 0 && Playlists.Count == 0;
    }

    // Kept while the app runs, so coming back from a page opened from the results finds them as they were,
    // without asking the services again.
    private static readonly State<MusicSource?> scope = new(null);
    private static readonly State<Outcome?> outcome = new(null);
    private static readonly State<bool> searching = new(false);
    /// The results as found, or sorted by a column of the table.
    private static readonly State<TrackOrder> order = new(TrackOrder.Original);
    /// What was last asked for, with whether Spotify was signed in, and so searched too.
    private static (string Text, MusicSource? Scope, int Submissions, bool Spotify)? asked;
    private static int generation;
    /// What searches; tests put their own in its place.
    internal static Func<string, IReadOnlySet<MusicSource>, Task<AppModel.SearchResult>> Find = (text, sources) => Model.Search(text, sources);

    private static bool SpotifyUnavailable => scope.Value == MusicSource.Spotify && Model.SpotifyUser is null;

    public SearchPage()
    {
        this.Track(_ => Ask((Model.SearchQuery.Trim(), scope.Value, Model.SearchSubmissions, Model.SpotifyUser is not null), SpotifyUnavailable));
        var status = new Live(() => outcome.Value is not { IsEmpty: false } found ? null
            // A first search shows its progress in the middle; a new one keeps the old results meanwhile.
            : searching.Value ? new Spinner() : UI.Digits(Format.SongCount(found.Tracks.Count), Fonts.Callout, Look.Secondary));
        var errors = new Live(() => outcome.Value is { IsEmpty: false, Errors.Count: > 0 } found ? UI.Column(4, found.Errors.Select(error => (Control)
            UI.Row(6, new Icon("warning", 12, Look.Current.Orange), UI.Text(error, Fonts.Callout, brush: Look.Secondary, lines: 2).Grow())).ToArray()).Pad(0, 8, 0, 0) : null);
        var header = UI.Column(0, UI.Row(12, Segments.Make(Scopes, () => scope.Value, value => scope.Value = value), UI.Spacer(), status), errors).Pad(16, 10);
        Content = UI.Column(0, header, UI.Line(), new Live(Results).Grow());
    }

    private Control Results()
    {
        if (SpotifyUnavailable)
            return EmptyState.Make("person.warn", "Spotify Is Not Connected", "Sign in to Spotify to search its catalogue. Its tracks play through their YouTube Music match.",
                Buttons.Push("Account Settings", () => Model.Open(SidebarItem.Accounts)));
        if (outcome.Value is { IsEmpty: false } found)
        {
            var list = new TrackList(found.Tracks);
            // Smaller when there are both, to leave room for the songs.
            var size = found.Artists.Count == 0 || found.Playlists.Count == 0 ? 88 : 64;
            Control? Row(string title, IReadOnlyList<Music> items) => items.Count == 0 ? null : UI.Column(0, Cards(title, items, size), UI.Line());
            return UI.Column(0, Row("Artists", found.Artists), Row("Playlists", found.Playlists),
                (found.Tracks.Count == 0 ? new Control() : (Control)new TrackTable(() => new(list.Ordered(order.Value), null, null, order.Value), value => order.Value = value)).Grow());
        }
        if (searching.Value) return UI.Column(10, new Spinner(28), UI.Text("Searching…", brush: Look.Secondary)).Center();
        if (outcome.Value is { Errors.Count: > 0 } failed)
            return EmptyState.Make("warning", "Search Failed", string.Join("\n", failed.Errors), Buttons.Push("Try Again", () => Model.SearchSubmissions++));
        if (outcome.Value is { } nothing) return EmptyState.NoResults(nothing.Query);
        return EmptyState.Make("search", "Search Your Music", Model.SpotifyUser is null
            ? "Find songs in your local files, on YouTube Music and on SoundCloud. Sign in to Spotify in Account Settings to search it too."
            : "Find songs in your local files, on Spotify, YouTube Music and SoundCloud. Spotify tracks play through their YouTube Music match.");
    }

    /// The artists or playlists a search found, in a row above the songs: a click opens the page.
    private static Control Cards(string title, IReadOnlyList<Music> items, double size)
    {
        var row = UI.Row(16, items.Select(item =>
        {
            var round = item.Kind == MusicKind.Artist;
            void Open() => Model.Open(Model.PageFor(item));
            var cover = round ? new Artwork(item.ImageUrl, size, size / 2) : new Artwork(item.ImageUrl, size);
            Control picture = (round ? (Control)cover : SourceIcon.Badged(cover, item.Source, size).Size(size, size)).Animate(120, RenderTransformProperty);
            var card = UI.Column(6, picture.Center(), UI.Text(item.Title, Fonts.Callout).Center());
            // A playlist's name is longer than an artist's.
            card.Width = round ? size + 16 : size + 56;
            return (Control)new Pressable(card, Open, (over, _) => picture.RenderTransform = UI.Scale(over ? 1.04 : 1)).Tip(round || item.Subtitle.Length == 0 ? item.Title : $"{item.Title} · {item.Subtitle}")
                .Context(() => round ? [new("Open Artist Page", Open)] : [new("Play", () => Model.Play(Model.PageFor(item))), new("Open Playlist", Open)]);
        }).ToArray()).Pad(16, 0);
        var scroller = new ScrollViewer { Content = row, HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Auto, VerticalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled };
        // A wheel turned over the row moves it sideways.
        scroller.AddHandler(PointerWheelChangedEvent, (_, args) =>
        {
            if (args.Delta.X != 0) return;
            scroller.Offset = new(scroller.Offset.X - args.Delta.Y * 60, 0);
            args.Handled = true;
        }, Avalonia.Interactivity.RoutingStrategies.Tunnel);
        return UI.Column(8, UI.Text(title, weight: FontWeight.Bold).Pad(16, 0), scroller).Pad(0, 12);
    }

    /// Any part that changes starts a new search in place of the one under way.
    private static async void Ask((string Text, MusicSource? Scope, int Submissions, bool Spotify) request, bool unavailable)
    {
        if (request == asked && !unavailable) return;
        var attempt = ++generation;
        // Typing waits for a pause; Enter or a new scope searches at once.
        var typed = asked is { } before && before.Submissions == request.Submissions && before.Scope == request.Scope;
        asked = request;
        if (request.Text.Length == 0 || unavailable)
        {
            // Not while the effect that asks still runs.
            Reaction.Post(() => { if (attempt == generation) { outcome.Value = null; searching.Value = false; } });
            return;
        }
        await Task.Delay(typed ? 400 : 1);
        if (attempt != generation) return;
        searching.Value = true;
        var found = await Find(request.Text, request.Scope is { } only ? new HashSet<MusicSource> { only }
            : new HashSet<MusicSource> { MusicSource.File, MusicSource.Spotify, MusicSource.YoutubeMusic, MusicSource.SoundCloud });
        if (attempt != generation) return;
        outcome.Value = new(request.Text, Interleave(found.Tracks), found.Artists, Interleave(found.Playlists), found.Errors);
        // One that failed is asked again when the page is next opened.
        if (outcome.Peek is { IsEmpty: true, Errors.Count: > 0 }) asked = null;
        searching.Value = false;
    }

    /// Songs on this PC first; then the services' results alternate, so each one's best matches come first.
    public static IReadOnlyList<Music> Interleave(IReadOnlyList<Music> tracks)
    {
        var groups = new[] { MusicSource.YoutubeMusic, MusicSource.Spotify, MusicSource.SoundCloud }.Select(source => tracks.Where(track => track.Source == source).ToList()).ToList();
        var merged = tracks.Where(track => track.IsLocalFile).ToList();
        for (var rank = 0; rank < groups.Max(group => group.Count); rank++) merged.AddRange(groups.Where(group => rank < group.Count).Select(group => group[rank]));
        return merged;
    }
}

/// An artist's page: from Spotify where it knows them (picture, monthly listeners, popular songs and
/// releases), then the songs heard by them. Without Spotify, or for an artist it does not know, the songs
/// heard by them alone.
public sealed class ArtistPageView : UserControl
{
    private readonly ArtistRef artist;
    private readonly State<SpotifyArtistPage?> page = new(null);
    private readonly State<bool> loading = new(true);

    public ArtistPageView(ArtistRef artist)
    {
        this.artist = artist;
        Content = new Live(() => page.Value is { } found ? Found(found)
            : loading.Value && Shell.Model.SpotifyUser is not null ? new Spinner(28)
            : new CollectionPage(SidebarItem.Of(artist), () => artist.Name, () => "Songs you’ve played by"));
        AttachedToVisualTree += (_, _) => Load();
    }

    private async void Load()
    {
        try
        {
            if (Shell.Model.SpotifyUser is null) return;
            if ((artist.SpotifyId ?? await SpotifyCatalog.Shared.ArtistUri(artist.Name, artist.Track)) is { } uri) page.Value = await SpotifyCatalog.Shared.ArtistPage(uri);
        }
        // The songs heard by them still show.
        catch (Exception error) { Log.Note("artist page: " + error.Message); }
        finally { loading.Value = false; }
    }

    private Control Found(SpotifyArtistPage page)
    {
        var played = Reaction.Untracked(() => Shell.Model.History.TracksBy(artist.Name));
        var songs = page.Popular.Count > 0 ? page.Popular : played;
        var (play, shuffle) = Pages.PlayButtons(shuffled => Player.Shared.Play(songs, 0, shuffled: shuffled));
        play.IsEnabled = shuffle.IsEnabled = songs.Count > 0;
        var header = UI.Column(18, UI.Row(20, new Artwork(page.Artist.ImageUrl, 160, 80), UI.Column(6, UI.Text("Spotify · Artist", Fonts.Subheadline, brush: Look.Secondary),
            UI.Text(page.Artist.Title, Fonts.LargeTitle, FontWeight.Bold, lines: 2),
            page.MonthlyListeners is { } listeners ? UI.Text($"{listeners:N0} monthly listeners", Fonts.Subheadline, brush: Look.Secondary) : null).Grow().At(HorizontalAlignment.Stretch, VerticalAlignment.Bottom)),
            UI.Row(14, play, shuffle));
        Control? Releases(string title, IReadOnlyList<Music> releases) => releases.Count == 0 ? null
            : HomeShelfView.Make(title, releases, release => Shell.Model.Open(Shell.Model.PageFor(release)), release => Shell.Model.Play(Shell.Model.PageFor(release)));
        return UI.Scroll(UI.Column(32, header, page.Popular.Count > 0 ? Songs("Popular", page.Popular) : null, Releases("Popular Releases", page.PopularReleases),
            Releases("Albums", page.Albums), Releases("Singles and EPs", page.Singles), played.Count > 0 ? Songs("Songs You’ve Played", played) : null).Pad(28, 28));
    }

    /// The first five of a list of songs, and all of them on request. A double-click plays from that song,
    /// with the rest of the list after it.
    private static Control Songs(string title, IReadOnlyList<Music> songs)
    {
        const int shown = 5;
        var expanded = new State<bool>(false);
        return UI.Column(8, UI.Text(title, Fonts.Title2, FontWeight.Bold),
            new Live(() => UI.Column(2, songs.Take(expanded.Value ? int.MaxValue : shown).Select((song, index) => Song(songs, index)).ToArray())),
            songs.Count > shown ? new Live(() => Buttons.Plain(expanded.Value ? "Show Less" : "Show More", () => expanded.Value = !expanded.Value)).Pad(8, 0) : null);
    }

    private static Control Song(IReadOnlyList<Music> list, int index)
    {
        var (player, music) = (Player.Shared, list[index]);
        var number = UI.Digits($"{index + 1}", brush: Look.Secondary).At(HorizontalAlignment.Right, VerticalAlignment.Center);
        var speaker = new Icon("speaker.fill", 13, Look.Ink).At(HorizontalAlignment.Right, VerticalAlignment.Center);
        var title = UI.Text(music.Title);
        var time = UI.Digits(music.Duration, brush: Look.Secondary).At(HorizontalAlignment.Right, VerticalAlignment.Center);
        var row = UI.Box(UI.Row(12, UI.Layers(number, speaker).Size(24, 24), new Artwork(music.ImageUrl, 40), UI.Column(2, title, ArtistLinks.Make(music, size: Fonts.Callout).Left()).Grow(),
            UI.Text(music.Album, brush: Look.Secondary).Grow(), new LikeButton(music), UI.Layers(time).Size(48, 20)), Brushes.Transparent, 8, new(8, 5));
        void Play() => player.Play(list, index);
        row.PointerEntered += (_, _) => row.Background = Look.Card;
        row.PointerExited += (_, _) => row.Background = Brushes.Transparent;
        row.Clickable().DoubleTapped += (_, _) => Play();
        return row.Context(() =>
        [
            new("Play", Play), new("Add to Queue", () => player.AddToQueue([music])), null, new("Add to Playlist…", () => Shell.Model.AddingToPlaylist = new([music])),
        ]).Track(_ =>
        {
            var current = player.Current == music;
            (number.IsVisible, speaker.IsVisible) = (!current, current);
            speaker.Symbol = player.IsPlaying ? "speaker.wave" : "speaker.fill";
            title.FontWeight = current ? FontWeight.SemiBold : FontWeight.Normal;
        });
    }
}
