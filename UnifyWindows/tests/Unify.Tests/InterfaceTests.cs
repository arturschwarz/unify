using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Headless;
using Avalonia.Input;
using Avalonia.VisualTree;

namespace Unify.Tests;

/// The main window used with the mouse and the keyboard, without a screen or an account.
public class InterfaceTests : FolderTest
{
    private MainWindow window = null!;
    private AppModel model = null!;

    private Task With(Func<Task> body, bool introduced = true) => Ui.Run(async () =>
    {
        Settings.Shared.Set(Preferences.OnboardingDone, introduced);
        model = Shell.Model = NewModel();
        window = new MainWindow { Width = 1280, Height = 800 };
        window.Show();
        try { await Settle(); await body(); }
        finally
        {
            Player.Shared.Pause();
            window.Quitting = true;
            window.Close();
            Settings.Shared.Set(Preferences.OnboardingDone, true);
        }
    });

    private static async Task Settle(int milliseconds = 250)
    {
        for (var at = 0; at < milliseconds / 10; at++) { AvaloniaHeadlessPlatform.ForceRenderTimerTick(); await Task.Delay(10); }
    }

    private IEnumerable<Control> All() => window.GetVisualDescendants().OfType<Control>().Where(control => control.IsEffectivelyVisible && control.Bounds is { Width: > 0, Height: > 0 });
    private bool Shows(string text) => All().OfType<TextBlock>().Any(block => block.Text == text);
    private Control Text(string text, int which = 0) => All().OfType<TextBlock>().Where(block => block.Text == text).ElementAtOrDefault(which) ?? throw new Xunit.Sdk.XunitException($"“{text}” is not shown; there is: "
        + string.Join(" | ", All().OfType<TextBlock>().Select(block => block.Text)));
    private Control Named(string start) => All().FirstOrDefault(control => (ToolTip.GetTip(control) as string ?? AutomationProperties.GetName(control))?.StartsWith(start) == true)
        ?? throw new Xunit.Sdk.XunitException($"no control named “{start}”: " + string.Join(" | ", All().Select(control => ToolTip.GetTip(control) as string ?? AutomationProperties.GetName(control)).Where(name => name is not null).Distinct()));

    private async Task Click(Control control, MouseButton button = MouseButton.Left, RawInputModifiers keys = RawInputModifiers.None, int times = 1, double across = 0.5)
    {
        var at = control.TranslatePoint(new(control.Bounds.Width * across, control.Bounds.Height / 2), window)!.Value;
        window.MouseMove(at, keys);
        for (var click = 0; click < times; click++) { window.MouseDown(at, button, keys); window.MouseUp(at, button, keys); }
        await Settle();
    }

    private async Task Press(PhysicalKey key, RawInputModifiers keys = RawInputModifiers.None)
    {
        window.KeyPressQwerty(key, keys);
        window.KeyReleaseQwerty(key, keys);
        await Settle(150);
    }

    private async Task Type(string text) { window.KeyTextInput(text); await Settle(); }

    private Music[] Mix(string name = "Mix")
    {
        Music[] songs = [new("ytm:track:ui-1", "Glass", "Zed", MusicKind.Track, DurationMs: 20_000), new("ytm:track:ui-2", "Alpha", "Max", MusicKind.Track, DurationMs: 20_000), new("ytm:track:ui-3", "Echo", "Ann", MusicKind.Track, DurationMs: 20_000)];
        model.CreateLocalPlaylist(name, songs, opening: false);
        return songs;
    }

    [Fact]
    public Task APlaylistIsOpenedSortedSearchedAndPlayed() => With(async () =>
    {
        var songs = Mix();
        var list = model.Local.All[0].Music;
        for (var at = 0; at < 3; at++) Downloads.Shared.Adopt(Make.Tone(In(at + ".m4a"), 440, 20), songs[at], list);
        await Settle();
        await Click(Text("Mix"));
        Assert.Equal(SidebarItem.Of(list), model.Selection);
        await Click(Text("Title"));
        Assert.Equal(TrackOrder.By(TrackColumn.Title, true), model.Order(model.Selection));
        await Click(Text("Title"));
        Assert.Equal(TrackOrder.By(TrackColumn.Title, false), model.Order(model.Selection));
        await Click(Text("Title"));
        Assert.Equal(TrackOrder.Original, model.Order(model.Selection));

        Player.Shared.Volume = 0;
        await Click(Text("Alpha"), times: 2);
        await Sound.Playing(Player.Shared, songs[1]);
        Assert.Equal(songs, Player.Shared.Queue);
        await Sound.Heard(Player.Shared, "a song double-clicked");
        await Press(PhysicalKey.Space, RawInputModifiers.Control);
        Assert.False(Player.Shared.IsPlaying);
        await Press(PhysicalKey.ArrowRight, RawInputModifiers.Control);
        await Sound.Playing(Player.Shared, songs[2]);
        // The slider in the player bar.
        await Click(All().OfType<SlideBar>().OrderByDescending(bar => bar.Bounds.Width).First(), across: 0.5);
        Assert.InRange(Player.Shared.Position, 9, 11.5);
        await Sound.Heard(Player.Shared, "after a click on the slider");

        await Press(PhysicalKey.F, RawInputModifiers.Control);
        await Type("max");
        Assert.True(Shows("Alpha") && !Shows("Glass"));
        Downloads.Shared.Remove(list.Id);
    });

    /// A row's highlight comes with the first click: the second one must still make a double-click, in the
    /// room between the texts as on them.
    [Theory]
    [InlineData(0.02), InlineData(0.3), InlineData(0.52), InlineData(0.7), InlineData(0.97)]
    public Task ARowNotYetChosenPlaysWithOneDoubleClick(double across) => With(async () =>
    {
        Mix();
        await Settle();
        await Click(Text("Mix"));
        Player.Shared.Restore(new([Track("ytm:track:rest")], 0, 0, null));
        await Settle();
        var row = Text("Alpha").GetVisualAncestors().OfType<RowList.Row>().First();
        await Click(row, across: across);
        Assert.Equal("ytm:track:rest", Player.Shared.Current?.Id);
        await Task.Delay(600);
        await Click(Text("Glass").GetVisualAncestors().OfType<RowList.Row>().First(), times: 2, across: across);
        Assert.Equal("Glass", Player.Shared.Current?.Title);
        Player.Shared.Restore(new([Track("ytm:track:rest")], 0, 0, null));
    });

    [Fact]
    public Task APlaylistInTheSidebarPlaysWithOneDoubleClick() => With(async () =>
    {
        Mix();
        await Settle();
        Player.Shared.Restore(new([Track("ytm:track:rest")], 0, 0, null));
        await Click(Text("Mix").GetVisualAncestors().OfType<Pressable>().First(), times: 2, across: 0.8);
        await Settle(500);
        Assert.Equal("Glass", Player.Shared.Current?.Title);
        Player.Shared.Restore(new([Track("ytm:track:rest")], 0, 0, null));
    });

    [Fact]
    public Task RowsAreChosenAndUsedFromTheirMenu() => With(async () =>
    {
        Mix();
        await Settle();
        await Click(Text("Mix"));
        await Click(Text("Glass"));
        await Click(Text("Echo"), keys: RawInputModifiers.Control);
        await Click(Text("Echo"), MouseButton.Right);
        var popup = TopLevel.GetTopLevel(window)!.GetVisualDescendants().OfType<MenuItem>().Concat(OverlayMenu()).ToList();
        var remove = popup.Single(item => item.Header as string == "Remove from Mix" || item.GetVisualDescendants().OfType<TextBlock>().Any(text => text.Text == "Remove from Mix"));
        remove.RaiseEvent(new Avalonia.Interactivity.RoutedEventArgs(MenuItem.ClickEvent));
        await Settle();
        Assert.Equal(["Alpha"], model.Local.All[0].Tracks.Titles());
    });

    [Fact]
    public Task ThePointerIsAHandOverWhatCanBeClicked() => With(async () =>
    {
        Mix();
        await Settle();
        string? Over(Control control) => (window.InputHitTest(control.TranslatePoint(new(control.Bounds.Width / 2, control.Bounds.Height / 2), window)!.Value) as InputElement)?.Cursor?.ToString();
        Assert.Equal("Hand", Over(Text("Mix")));
        await Click(Text("Mix"));
        Assert.Equal("Hand", Over(Text("Glass")));
        Assert.Equal("Hand", Over(Text("Title")));
        // No hand over a button that is off; whether it is depends on what the tests before left in the player.
        var next = Named("Next");
        Assert.Equal(next.IsEffectivelyEnabled, Over(next) == "Hand");
        await Click(Named("Search Songs and Artists"));
        Assert.Equal("Ibeam", Over(All().OfType<TextBox>().First()));
    });

    private IEnumerable<MenuItem> OverlayMenu() => window.GetVisualDescendants().OfType<Control>().Select(control => control.ContextMenu).OfType<ContextMenu>().Where(menu => menu.IsOpen).SelectMany(menu => menu.Items.OfType<MenuItem>());

    [Fact]
    public Task TheKeyboardMovesThroughAList() => With(async () =>
    {
        Mix();
        await Settle();
        await Click(Text("Mix"));
        await Click(Text("Glass"));
        await Press(PhysicalKey.ArrowDown);
        await Press(PhysicalKey.ArrowDown);
        await Press(PhysicalKey.Enter);
        Assert.Equal("Echo", Player.Shared.Current?.Title);
        Player.Shared.Restore(new([Track("ytm:track:rest")], 0, 0, null));
    });

    [Fact]
    public Task DialogsAreTypedInAndLeft() => With(async () =>
    {
        model.CreatingPlaylist = true;
        await Settle();
        await Type("Road Trip");
        await Press(PhysicalKey.Enter);
        var made = Assert.Single(model.Local.All);
        Assert.Equal(("Road Trip", false), (made.Name, model.CreatingPlaylist));
        model.PlaylistToRename = made.Music;
        await Settle();
        await Type("Summer");
        await Press(PhysicalKey.Escape);
        Assert.Equal("Road Trip", model.Local.All[0].Name);
        model.PlaylistToRename = made.Music;
        await Settle();
        await Type("Summer");
        await Click(Text("Rename"));
        Assert.Equal("Summer", model.Local.All[0].Name);
        // A deletion is never done by Enter alone.
        model.PlaylistToRemove = model.Local.All[0].Music;
        await Settle();
        await Press(PhysicalKey.Enter);
        Assert.Single(model.Local.All);
        await Click(Text("Delete Playlist"));
        Assert.Empty(model.Local.All);
    });

    [Fact]
    public Task SongsAreAddedToAPlaylistFromTheDialog() => With(async () =>
    {
        Mix("Chosen");
        model.AddingToPlaylist = new([Track("ytm:track:new")]);
        await Settle();
        await Click(Text("Chosen", All().OfType<TextBlock>().Count(block => block.Text == "Chosen") - 1));
        await Settle(400);
        Assert.Contains(model.Local.All[0].Tracks, track => track.Id == "ytm:track:new");
    });

    [Fact]
    public Task TheHeadersSearchOpensAndCloses() => With(async () =>
    {
        await Click(Named("Search Songs and Artists"));
        await Type("adele");
        Assert.Equal((SidebarItem.Search, "adele"), (model.Selection, model.SearchQuery));
        await Press(PhysicalKey.Escape);
        Assert.Equal("", model.SearchQuery);
        await Click(Named("Back"));
        Assert.Equal(SidebarItem.Home, model.Selection);
    });

    [Fact]
    public Task ComingBackToTheSearchShowsItsResultsWithoutSearchingAgain() => With(async () =>
    {
        var find = SearchPage.Find;
        var asked = new List<string>();
        SearchPage.Find = (text, _) =>
        {
            asked.Add(text);
            return Task.FromResult(new AppModel.SearchResult([new("ytm:track:hit", "A Hit", "Ann", MusicKind.Track)], [],
                [new("spotify:playlist:a", "All Out 90s", "Spotify", MusicKind.Playlist), new("ytm:playlist:b", "90s Hits", "Redlist", MusicKind.Playlist)], []));
        };
        try
        {
            await Click(Named("Search Songs and Artists"));
            await Type("90s");
            await Settle(700);
            Assert.True(Shows("Playlists") && Shows("All Out 90s") && Shows("90s Hits") && Shows("A Hit"));
            model.Open(SidebarItem.Settings);
            await Settle(500);
            Assert.False(Shows("All Out 90s"));
            await Click(Named("Back"));
            await Settle(700);
            Assert.True(Shows("All Out 90s") && Shows("A Hit"));
            Assert.Equal(["90s"], asked);
            await Click(Named("Back"));
            Assert.Equal((SidebarItem.Home, ""), (model.Selection, model.SearchQuery));
        }
        finally { SearchPage.Find = find; }
    });

    [Fact]
    public Task SettingsAreReachedAndWork() => With(async () =>
    {
        await Click(Named("Settings"));
        Assert.Equal(SidebarItem.Settings, model.Selection);
        await Press(PhysicalKey.BracketLeft, RawInputModifiers.Control);
        Assert.Equal(SidebarItem.Home, model.Selection);
        await Press(PhysicalKey.Comma, RawInputModifiers.Control);
        Assert.Equal(SidebarItem.Settings, model.Selection);
        var dark = Look.Appearance.Value;
        foreach (var mode in new[] { "Light", "Dark" })
        {
            await Click(Text(Look.Appearance.Value));
            await Click(Text(mode));
            Assert.Equal(mode, Look.Appearance.Value);
        }
        Look.Appearance.Value = dark;
    });

    [Fact]
    public Task TheLargePlayerOpensAndEscapeClosesIt() => With(async () =>
    {
        Player.Shared.Restore(new([Track("ytm:track:big-1") with { Title = "First Song" }, Track("ytm:track:big-2") with { Title = "Second Song" }], 0, 0, null));
        await Settle();
        await Click(Named("Show Now Playing"));
        await Settle(700);
        Assert.True(model.NowPlayingShown);
        Assert.True(Shows("Second Song"));
        await Press(PhysicalKey.Escape);
        await Settle(700);
        Assert.False(model.NowPlayingShown);
    });

    [Fact]
    public Task ASectionIsDraggedAboveAnother() => With(async () =>
    {
        Mix();
        await Settle();
        var before = model.Sections.ToList();
        Point At(string text) => Text(text) is var control ? control.TranslatePoint(new(20, control.Bounds.Height / 2), window)!.Value : default;
        var (from, to) = (At("Local Audio Files"), At("Local Playlists"));
        window.MouseMove(from);
        window.MouseDown(from, MouseButton.Left);
        for (var step = 1; step <= 10; step++) { window.MouseMove(from + (to - from - new Point(0, 12)) * (step / 10.0), RawInputModifiers.LeftMouseButton); await Settle(20); }
        window.MouseUp(to - new Point(0, 12), MouseButton.Left);
        await Settle(400);
        Assert.True(model.Sections.ToList().IndexOf(SidebarSection.Files) < model.Sections.ToList().IndexOf(SidebarSection.Local), string.Join(", ", model.Sections));
        model.SetSections(before);
    });

    [Fact]
    public Task TheIntroductionIsWalkedThrough() => With(async () =>
    {
        Assert.True(model.Onboarding);
        for (var page = 0; page < 6 && model.Onboarding; page++)
        {
            await Press(PhysicalKey.Enter);
            await Settle(500);
        }
        // Enter does not leave the sign-ins: it belongs to the fields there.
        Assert.True(model.Onboarding);
        await Click(Text("Skip for Now"));
        Assert.False(model.Onboarding);
        Assert.True(Settings.Shared.Get<bool>(Preferences.OnboardingDone));
    }, introduced: false);

    [Fact]
    public Task AnUpdateShowsInTheHeaderAndItsNewsOnce() => With(async () =>
    {
        var updater = Updater.Shared;
        var release = new UnifyRelease("99.0.0", "", "https://example.org/none.zip", "none.zip");
        try
        {
            Assert.Null(updater.State);
            updater.State = new UpdateState.Available(release);
            await Settle();
            // Without a checksum in the notes nothing is even asked for.
            await Click(Named("Unify 99.0.0 is available"));
            await Settle();
            Assert.Contains("how to check", Assert.IsType<UpdateState.Failed>(updater.State).Message);
            Named("Unify 99.0.0 could not be installed");
            updater.State = new UpdateState.Downloading(release);
            updater.Fraction = 0.42;
            await Settle();
            Named("Downloading Unify 99.0.0… 42 %");
            updater.State = new UpdateState.Ready(release, In("none"));
            await Settle();
            Named("Unify 99.0.0 is ready");

            updater.Changelog = ("99.0.0", "- **News.** Something.");
            await Settle();
            Assert.True(Shows("Unify Is Up to Date"));
            await Press(PhysicalKey.Enter);
            Assert.False(Shows("Unify Is Up to Date"));
            Assert.Null(updater.Changelog);
        }
        finally { updater.State = null; updater.Changelog = null; }
    });

    [Fact]
    public Task ClosingPutsTheWindowAway() => With(async () =>
    {
        await Click(Named("Close"));
        Assert.False(window.IsVisible);
        window.BringForward();
        await Settle();
        Assert.True(window.IsVisible && Shows("Home"));
    });

    [Fact]
    public Task ClosingQuitsWhenUnifyIsNotKeptInTheTray() => With(async () =>
    {
        Assert.True(Prefs.RunsInBackground.Value);
        await Click(Named("Settings"));
        Assert.True(Shows("Keep Unify running in the system tray"));
        try
        {
            Prefs.RunsInBackground.Value = false;
            await Click(Named("Close"));
            Assert.True(window.Quitting);
            Assert.False(window.IsVisible);
        }
        finally { Prefs.RunsInBackground.Value = true; }
    });
}
