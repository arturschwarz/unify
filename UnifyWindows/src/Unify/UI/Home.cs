using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;

namespace Unify;

/// What Home picks out of what it is given.
public static class HomePicks
{
    private static readonly string[] Personal = ["discover weekly", "release radar", "on repeat", "repeat rewind", "daylist", "your top songs", "time capsule"];

    public static string Greeting(int hour) => hour switch { >= 5 and < 12 => "Good Morning", >= 12 and < 18 => "Good Afternoon", _ => "Good Evening" };

    /// A playlist Spotify made for this listener, rather than an editorial one or the listener's own.
    public static bool IsSpotifyMix(Music playlist)
    {
        if (playlist.Owner?.ToLowerInvariant() != "spotify") return false;
        var name = playlist.Title.Trim().ToLowerInvariant();
        return name.Contains("mix") || Personal.Any(name.StartsWith);
    }
}

/// The start page: what to pick up again, what was played most, new releases and suggestions. Rankings
/// come from the listening history on this PC, suggestions from YouTube Music.
public sealed class HomePage : UserControl
{
    private static AppModel Model => Shell.Model;

    public HomePage()
    {
        var refresh = Buttons.Push("Refresh", () => { Updater.Shared.CheckSoon(); _ = Model.Home.Refresh(force: true); }, icon: "refresh");
        refresh.Track(_ => refresh.IsEnabled = !Model.Home.Loading);
        var header = UI.Row(0, UI.Text(HomePicks.Greeting(DateTime.Now.Hour), Fonts.LargeTitle, FontWeight.Bold), UI.Spacer(), refresh);
        // Each part is drawn again on its own.
        Content = UI.Scroll(UI.Column(0, new Control[] { header, new Live(Connect), new Live(Shortcuts), new Live(Library), new Live(Releases), new Live(Suggestions), new Live(Status) }
            .Select((part, index) => (Control)new Part(part, index == 0 ? 0 : 32)).ToArray()).Pad(24, 24));
        AttachedToVisualTree += (_, _) => _ = Model.Home.Refresh();
    }

    /// Room above a part, unless it has nothing to show.
    private sealed class Part : Decorator
    {
        private readonly double gap;
        public Part(Control child, double gap) { this.gap = gap; Child = child; }
        protected override Size MeasureOverride(Size available)
        {
            Child!.Measure(available);
            return Child.DesiredSize.Height == 0 ? default : Child.DesiredSize.Inflate(new Thickness(0, gap, 0, 0));
        }
        protected override Size ArrangeOverride(Size final)
        {
            Child!.Arrange(Child.DesiredSize.Height == 0 ? new(final) : new Rect(0, gap, final.Width, Math.Max(0, final.Height - gap)));
            return final;
        }
    }

    private static Control? Connect() => Model.HasAccount ? null : UI.Box(UI.Row(14, new Icon("person.add", 24, Look.Ink),
        UI.Column(2, UI.Text("Bring your library along", weight: FontWeight.Bold),
            UI.Text("Connect Spotify, YouTube Music or SoundCloud to see your playlists and likes here.", brush: Look.Secondary, lines: 2)).Grow(),
        Buttons.Accent("Account Settings", () => Model.Open(SidebarItem.Accounts))), Look.Card, 12, new(16));

    // Jump back in

    /// Likes, the playlists played lately, then the rest of the library, as far as eight tiles.
    private static List<SidebarItem> ShortcutPages()
    {
        var pages = new List<SidebarItem>();
        if (Model.SpotifyUser is not null) pages.Add(SidebarItem.SpotifyLiked);
        if (Model.SoundCloudAccount is not null) pages.Add(SidebarItem.SoundCloudLikes);
        var played = Model.History.RecentPlaylists(8).Where(Model.CanOpen);
        return pages.Concat(played.Concat(Model.Local.All.Select(playlist => playlist.Music)).Concat(Model.SpotifyPlaylists).Concat(Model.YouTubePlaylists).Concat(Model.SoundCloudPlaylists)
            .Select(Model.PageFor)).Distinct().Take(8).ToList();
    }

    private static Control? Shortcuts()
    {
        var pages = ShortcutPages();
        if (pages.Count == 0) return null;
        var grid = new Columns(240, 10, 10);
        grid.Children.AddRange(pages.Select(Shortcut));
        return grid;
    }

    /// A wide tile for a list to get back to: a click opens it, the round button plays it.
    private static Control Shortcut(SidebarItem page)
    {
        const double size = 60;
        var title = page.Kind switch
        {
            PageKind.SpotifyLiked => "Liked Songs", PageKind.SoundCloudLikes => "SoundCloud Likes", PageKind.LocalFolder => LocalFiles.Shared.Name(page.Folder!), _ => page.Playlist?.Title ?? "",
        };
        Control art = page.Kind switch
        {
            PageKind.SpotifyLiked => SymbolTile.SpotifyLiked(size), PageKind.SoundCloudLikes => SymbolTile.SoundCloudLikes(size), PageKind.LocalFolder => SymbolTile.Folder(page.Folder!, size),
            _ => new Artwork(Model.CoverOf(page.Playlist!), size),
        };
        var body = UI.Box(UI.Row(12, SourceIcon.Badged(art, Model.ContextFor(page)?.Source, size).Size(size, size), UI.Text(title, weight: FontWeight.Bold, lines: 2).Grow().Pad(0, 0, 50, 0)), Look.Card, 8);
        body.ClipToBounds = true;
        var tile = new Pressable(body, () => Model.Open(page), (over, _) => body.Background = over ? Look.CardHover : Look.Card) { HorizontalAlignment = HorizontalAlignment.Stretch };
        var play = PlayCircle(34, title, () => Model.Play(page)).At(HorizontalAlignment.Right, VerticalAlignment.Center).Pad(0, 0, 12, 0);
        var spinner = new Spinner().At(HorizontalAlignment.Right, VerticalAlignment.Center).Pad(0, 0, 18, 0);
        return Hovering(UI.Layers(tile, play, spinner), play, spinner, page)
            .Context(() => [new("Play", () => Model.Play(page)), new("Shuffle", () => Model.Play(page, shuffled: true))]);
    }

    /// Shows [play] while the pointer is over [tile], and [spinner] in its place while its list is read.
    private static Control Hovering(Panel tile, Control play, Control spinner, SidebarItem page)
    {
        var over = new State<bool>(false);
        tile.PointerEntered += (_, _) => over.Value = true;
        tile.PointerExited += (_, _) => over.Value = false;
        return tile.Track(_ =>
        {
            spinner.IsVisible = Model.StartingPlayback == page;
            play.IsVisible = over.Value && !spinner.IsVisible;
        });
    }

    public static Control PlayCircle(double size, string title, Action click) =>
        new Border { Child = Buttons.AccentCircle("play.fill", size, "Play " + title, click), CornerRadius = new(size / 2), BoxShadow = new(new BoxShadow { Blur = 10, OffsetY = 2, Color = Look.Rgb(0, 0.3) }) };

    // Library and history

    private static Control? Library()
    {
        var history = Model.History;
        var repeated = history.TopTracks(18, DateTimeOffset.Now.AddDays(-30), 2);
        return Shelves(
            Shelf("Recently Played", history.RecentTracks(18)),
            Shelf("Made for You", Model.SpotifyPlaylists.Where(HomePicks.IsSpotifyMix).ToList()),
            Shelf("Your Top Artists", history.TopArtists(18).Select(artist =>
                new Music("history:artist:" + artist.Id, artist.Name, artist.Plays == 1 ? "1 play" : $"{artist.Plays} plays", MusicKind.Artist, artist.ImageUrl)).ToList()),
            Shelf("Your Most Played Playlists", history.TopPlaylists(18).Where(Model.CanOpen).ToList()),
            repeated.Count >= 3 ? Shelf("On Repeat", repeated) : null);
    }

    private static Control? Shelves(params Control?[] shelves) => shelves.Any(shelf => shelf is not null) ? UI.Column(32, shelves) : null;

    // YouTube Music

    private static Control? Releases() => Titled(Model.Home.ReleasesArePersonal ? "New Music for You" : "New Music", Model.Home.Releases);
    private static Control? Suggestions() => Titled(Model.YouTubeAccountInfo is null ? "Suggestions" : "Suggested for You", Model.Home.Suggestions);

    private static Control? Titled(string title, IReadOnlyList<HomeShelf> shelves) => shelves.Count == 0 ? null
        : UI.Column(16, UI.Text(title, Fonts.Title, FontWeight.Bold), Shelves(shelves.Select(shelf => Shelf(shelf.Title, shelf.Items)).ToArray()));

    private static Control? Status()
    {
        var home = Model.Home;
        if (home.Loading && home.Suggestions.Count == 0 && home.Releases.Count == 0) return UI.Column(10, new Spinner(28), UI.Text("Loading suggestions…", brush: Look.Secondary)).Center();
        return home.Error is { } error ? UI.Row(8, new Icon("warning", 13, Look.Secondary), UI.Text(error, brush: Look.Secondary, lines: 3).Fit(), Buttons.Push("Try Again", () => _ = home.Refresh(force: true))) : null;
    }

    private static Control? Shelf(string title, IReadOnlyList<Music> items) =>
        items.Count == 0 ? null : HomeShelfView.Make(title, items, item => OpenItem(item, items), item => PlayItem(item, items));

    /// A song plays, with the shelf's other songs after it; anything else opens its page.
    private static void OpenItem(Music item, IReadOnlyList<Music> shelf)
    {
        if (item.Kind == MusicKind.Track) PlayItem(item, shelf); else Model.Open(Model.PageFor(item));
    }

    private static void PlayItem(Music item, IReadOnlyList<Music> shelf)
    {
        if (item.Kind == MusicKind.Track)
        {
            var tracks = shelf.Where(other => other.Kind == MusicKind.Track).ToList();
            Player.Shared.Play(tracks, Math.Max(0, tracks.IndexOf(item)));
        }
        // Their page has the songs to play: the history may have none of theirs.
        else if (item.Kind == MusicKind.Artist && item.Source == MusicSource.YoutubeMusic) OpenItem(item, shelf);
        else Model.Play(Model.PageFor(item));
    }
}

/// A titled row of covers, as many as fit the width; "Show All" unfolds the rest.
public static class HomeShelfView
{
    /// The shelves unfolded, by title: they stay so when they are drawn again.
    private static readonly State<HashSet<string>> unfolded = new([]);

    public static Control Make(string title, IReadOnlyList<Music> items, Action<Music> open, Action<Music> play)
    {
        var fitting = new State<int>(6);
        var grid = new Columns(140, 18, 20, fewest: 2) { Fits = count => Reaction.Post(() => fitting.Value = count) };
        grid.Track(_ =>
        {
            var wanted = unfolded.Value.Contains(title) ? items.Count : Math.Min(items.Count, fitting.Value);
            while (grid.Children.Count > wanted) grid.Children.RemoveAt(grid.Children.Count - 1);
            for (var at = grid.Children.Count; at < wanted; at++) grid.Children.Add(Card(items[at], open, play));
        });
        var more = new Live(() => items.Count <= fitting.Value ? null : Buttons.Plain(unfolded.Value.Contains(title) ? "Show Less" : "Show All", () =>
        {
            if (!unfolded.Peek.Remove(title)) unfolded.Peek.Add(title);
            unfolded.Touch();
        }));
        return UI.Column(12, UI.Row(12, UI.Text(title, Fonts.Title2, FontWeight.Bold).Grow(), more), grid);
    }

    private static Control Card(Music item, Action<Music> open, Action<Music> play)
    {
        var round = item.Kind == MusicKind.Artist;
        var cover = new Artwork(double.NaN, round ? 200 : 9);
        if (round) cover.Url = item.ImageUrl; else cover.Track(_ => cover.Urls = Shell.Model.CoverOf(item));
        // Songs, albums and playlists show where they come from; artists do not.
        var square = new Square { Children = { cover } };
        if (round) square.SizeChanged += (_, change) => cover.CornerRadius = new(change.NewSize.Width / 2);
        else square.Children.Add(SourceIcon.Badge(item.Source, 100));
        var circle = HomePage.PlayCircle(38, item.Title, () => play(item)).At(HorizontalAlignment.Right, VerticalAlignment.Bottom).Pad(0, 0, 8, 8);
        circle.IsVisible = false;
        var (title, subtitle) = (UI.Text(item.Title), UI.Text(item.Subtitle, Fonts.Callout, brush: Look.Secondary));
        title.HorizontalAlignment = subtitle.HorizontalAlignment = round ? HorizontalAlignment.Center : HorizontalAlignment.Left;
        var button = new Pressable(UI.Column(6, square, title, subtitle), () => open(item)) { HorizontalAlignment = HorizontalAlignment.Stretch }.Tip(item.Title);
        var card = UI.Layers(button, new Square { Children = { circle }, VerticalAlignment = VerticalAlignment.Top });
        card.PointerEntered += (_, _) => circle.IsVisible = true;
        card.PointerExited += (_, _) => circle.IsVisible = false;
        return card.Context(() => item.Kind != MusicKind.Track ? [] :
        [
            new("Play", () => play(item)), new("Add to Queue", () => Player.Shared.AddToQueue([item])), null, new("Add to Playlist…", () => Shell.Model.AddingToPlaylist = new([item])),
        ]);
    }
}
