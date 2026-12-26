using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Chrome;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;

namespace Unify;

/// The window: its header (search and account on the right, before the window buttons), the sidebar and
/// page, and a full-width mini player. The large player covers everything under the header when open.
public sealed class MainWindow : Window
{
    public const double HeaderHeight = 52, HeaderControl = 34, SearchWidth = 360;
    private const double SidebarLeast = 220, SidebarIdeal = 260, SidebarMost = 340, PageLeast = 560;

    private sealed record Placement(int X, int Y, double Width, double Height, bool Maximized);

    private static AppModel Model => Shell.Model;
    private readonly State<double> sidebarWidth = new(Math.Clamp(Settings.Shared.Get(Preferences.SidebarWidth, SidebarIdeal), SidebarLeast, SidebarMost));
    private readonly Live page;
    private WindowState beforeFullScreen = WindowState.Normal;
    private (PixelPoint Position, Size Size)? normal;

    /// Set once Unify quits: until then closing the window only puts it away.
    public bool Quitting { get; set; }

    public MainWindow()
    {
        Shell.Window = this;
        Title = "Unify";
        Icon = App.WindowIcon;
        (MinWidth, MinHeight, Width, Height) = (900, 560, 1280, 800);
        Background = Look.Background;
        Foreground = Look.Text;
        FontSize = Fonts.Body;
        ExtendClientAreaToDecorationsHint = true;
        ExtendClientAreaTitleBarHeightHint = HeaderHeight;
        WindowDrawnDecorations.SetTitleBarDecorations(this, TitleBarDecorations.None);
        if (!OperatingSystem.IsWindows()) WindowDecorations = WindowDecorations.BorderOnly;

        // The page is made once for each selection: what it reads while being made is its own affair.
        page = new Live(() =>
        {
            var item = Model.Selection;
            return Reaction.Untracked(() => Pages.Make(item));
        });
        var body = UI.Column(0, Split().Grow(), PlayerBar.Make());
        var nowPlaying = new SlidingPlayer();
        var video = new Live(() => Model.VideoFullScreen ? Look.With(Look.Night, () => new FullScreenVideo()).FadesIn(250) : null);
        var onboarding = new Live(() => Model.Onboarding ? new OnboardingView().FadesIn(250) : null);
        var root = UI.Layers(body, nowPlaying, Header(), onboarding, new Live(CaptionArea), video, new Live(Dialogs.Current));
        Content = root;
        this.PropertyChanged += (_, change) =>
        {
            // A maximised window reaches past the screen's edges by its frame.
            if (change.Property == OffScreenMarginProperty) root.Margin = OffScreenMargin;
            else if (change.Property == WindowStateProperty) StateChanged((WindowState)change.OldValue!);
        };
        root.Track(_ => { if (Model.VideoFullScreen) EnterFullScreen(); else LeaveFullScreen(); });
        root.Track(_ => LoadVideo());

        AddHandler(KeyDownEvent, DialogKeys, RoutingStrategies.Tunnel);
        AddHandler(KeyDownEvent, Shortcuts);
        AddHandler(PointerPressedEvent, (_, args) =>
        {
            // The mouse's back button, as everywhere on Windows.
            if (args.GetCurrentPoint(this).Properties.IsXButton1Pressed && Model.CanGoBack) Model.GoBack();
            // A click on the ground takes the keyboard away from a field.
            else if (args.Source is Visual at && !Within<TextBox>(at) && FocusManager?.GetFocusedElement() is TextBox) root.Focus();
        }, RoutingStrategies.Tunnel);
        root.Focusable = true;
        Activated += (_, _) => LaunchAtLogin.Refresh();
        Restore();
    }

    private static bool Within<T>(Visual visual) where T : class => Avalonia.VisualTree.VisualExtensions.FindAncestorOfType<T>(visual, includeSelf: true) is not null;

    // Sidebar and page

    private Control Split()
    {
        var sidebar = new Sidebar();
        var line = UI.Box(null, Look.Separator).Left();
        line.Width = 1;
        var grip = new Border { Background = Brushes.Transparent, Width = 8, Cursor = new Cursor(StandardCursorType.SizeWestEast), HorizontalAlignment = HorizontalAlignment.Left };
        var paged = UI.Box(UI.Layers(page, line), Look.Background, padding: new(0));
        page.Margin = new(1, HeaderHeight, 0, 0);
        var row = UI.Row(0, sidebar, paged.Grow());
        double? from = null;
        grip.PointerPressed += (_, args) => { from = args.GetPosition(row).X - sidebarWidth.Peek; args.Pointer.Capture(grip); };
        grip.PointerMoved += (_, args) =>
        {
            if (from is { } offset) sidebarWidth.Value = Math.Round(Math.Clamp(args.GetPosition(row).X - offset, SidebarLeast, Math.Max(SidebarLeast, Math.Min(SidebarMost, row.Bounds.Width - PageLeast))));
        };
        void End() { if (from is null) return; from = null; Settings.Shared.Set(Preferences.SidebarWidth, sidebarWidth.Peek); }
        grip.PointerReleased += (_, _) => End();
        grip.PointerCaptureLost += (_, _) => End();
        row.Track(_ =>
        {
            sidebar.Width = sidebarWidth.Value;
            grip.Margin = new(sidebarWidth.Value - 4, 0, 0, 0);
        });
        return UI.Layers(row, grip);
    }

    // Header

    private const double CaptionWidth = 46, CaptionHeight = 32;

    private Control Header()
    {
        var back = Buttons.Circle("chevron.left", "Back (Ctrl+[)", () => Model.GoBack(), HeaderControl);
        back.At(HorizontalAlignment.Left, VerticalAlignment.Center);
        back.Track(_ =>
        {
            // Above the top left of the page rather than over the sidebar, and not over the large player.
            back.Margin = new(sidebarWidth.Value + 14, 0, 0, 0);
            back.IsVisible = Model.CanGoBack && !Model.NowPlayingShown;
        });
        var account = new Pressable(Avatars.Mine(HeaderControl), () => Model.Open(SidebarItem.Settings));
        account.Track(_ => account.Tip(Model.SpotifyProfile?.DisplayName is { } name ? $"Settings – {name}" : "Settings"));
        var right = UI.Row(10, new HeaderSearch(), UpdateButton.Make(HeaderControl), account).At(HorizontalAlignment.Right, VerticalAlignment.Center).Pad(0, 0, 3 * CaptionWidth + 12, 0);
        foreach (var control in new Control[] { back, right }) WindowDecorationProperties.SetElementRole(control, WindowDecorationsElementRole.User);
        var header = UI.Layers(DragArea(), back, right);
        (header.Height, header.VerticalAlignment) = (HeaderHeight, VerticalAlignment.Top);
        return header;
    }

    /// Moves the window, and maximises it on a double-click.
    private Control DragArea()
    {
        var area = new Border { Background = Brushes.Transparent };
        WindowDecorationProperties.SetElementRole(area, WindowDecorationsElementRole.TitleBar);
        if (!OperatingSystem.IsWindows())
        {
            area.PointerPressed += (_, args) => { if (args.Pressed(area)) BeginMoveDrag(args); };
            area.DoubleTapped += (_, _) => ToggleMaximised();
        }
        return area;
    }

    /// The window buttons, as Windows draws them. They stay over the introduction, which hides the header.
    private Control? CaptionArea()
    {
        if (Model.VideoFullScreen) return null;
        var maximised = this.maximised.Value;
        var buttons = UI.Row(0,
            Caption("caption.min", "Minimize", WindowDecorationsElementRole.MinimizeButton, () => WindowState = WindowState.Minimized),
            Caption(maximised ? "caption.restore" : "caption.max", maximised ? "Restore" : "Maximize", WindowDecorationsElementRole.MaximizeButton, ToggleMaximised),
            Caption("caption.close", "Close", WindowDecorationsElementRole.CloseButton, Close)).At(HorizontalAlignment.Right, VerticalAlignment.Top);
        if (!Model.Onboarding) return buttons;
        var drag = DragArea();
        (drag.Height, drag.VerticalAlignment) = (CaptionHeight, VerticalAlignment.Top);
        drag.Margin = new(0, 0, 3 * CaptionWidth + 120, 0);
        return UI.Layers(drag, buttons);
    }

    private readonly State<bool> maximised = new(false);
    private void ToggleMaximised() => WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;

    private static Control Caption(string icon, string label, WindowDecorationsElementRole role, Action click)
    {
        var close = role == WindowDecorationsElementRole.CloseButton;
        var symbol = new Icon(icon, 12.8, Look.Text);
        var box = UI.Box(symbol, Brushes.Transparent).Size(CaptionWidth, CaptionHeight);
        var button = new Pressable(box, click, (over, pressed) =>
        {
            box.Background = close && (over || pressed) ? Look.Brush(0xC42B1C, pressed ? 0.9 : 1) : Look.TextAt(pressed ? 0.05 : over ? 0.08 : 0);
            symbol.Ink(close && (over || pressed) ? Brushes.White : Look.Text);
        }) { Focusable = false };
        WindowDecorationProperties.SetElementRole(button, role);
        Avalonia.Automation.AutomationProperties.SetName(button, label);
        return button;
    }

    // Full screen and placement

    private void EnterFullScreen()
    {
        if (WindowState == WindowState.FullScreen) return;
        beforeFullScreen = WindowState == WindowState.Minimized ? WindowState.Normal : WindowState;
        WindowState = WindowState.FullScreen;
    }

    private void LeaveFullScreen() { if (WindowState == WindowState.FullScreen) WindowState = beforeFullScreen; }

    private void StateChanged(WindowState before)
    {
        maximised.Value = WindowState == WindowState.Maximized;
        if (before == WindowState.FullScreen && WindowState != WindowState.Minimized) Model.VideoFullScreen = false;
        Showing();
    }

    /// Unseen, the window's video is not decoded.
    private void Showing() => App.FollowVideo();
    public bool Seen => IsVisible && WindowState != WindowState.Minimized;

    private void Restore()
    {
        if (Settings.Shared.Get<Placement>(Preferences.Window) is { } saved)
        {
            (Width, Height) = (Math.Max(MinWidth, saved.Width), Math.Max(MinHeight, saved.Height));
            // Only where a screen still is.
            var place = new PixelPoint(saved.X, saved.Y);
            if (Screens.All.Any(screen => screen.WorkingArea.Contains(place + new PixelPoint(80, 20))))
            {
                WindowStartupLocation = WindowStartupLocation.Manual;
                Position = place;
            }
            if (saved.Maximized) WindowState = WindowState.Maximized;
            normal = (place, new(Width, Height));
        }
        else WindowStartupLocation = WindowStartupLocation.CenterScreen;
        // Where it is when it is neither maximised nor full screen; looked at once such a change has settled.
        void Note() => Dispatcher.UIThread.Post(() => { if (WindowState == WindowState.Normal && IsVisible) normal = (Position, ClientSize); }, DispatcherPriority.Background);
        PositionChanged += (_, _) => Note();
        Resized += (_, _) => Note();
    }

    public void SavePlacement()
    {
        if (normal is not { } now) return;
        Settings.Shared.Set(Preferences.Window, new Placement(now.Position.X, now.Position.Y, now.Size.Width, now.Size.Height,
            WindowState == WindowState.Maximized || WindowState == WindowState.FullScreen && beforeFullScreen == WindowState.Maximized));
    }

    protected override void OnClosing(WindowClosingEventArgs args)
    {
        SavePlacement();
        // Closing puts the window away and keeps the music playing from the system tray, unless that is
        // turned off in Settings: then it quits.
        if (!Quitting && args.CloseReason is not (WindowCloseReason.ApplicationShutdown or WindowCloseReason.OSShutdown))
        {
            args.Cancel = true;
            Model.VideoFullScreen = false;
            Hide();
            Showing();
            // Once this closing is over: quitting closes the window itself.
            if (!Prefs.RunsInBackground.Value) Dispatcher.UIThread.Post(App.Quit);
        }
        base.OnClosing(args);
    }

    /// Shows the window again, wherever it was put away.
    public void BringForward()
    {
        Show();
        if (WindowState == WindowState.Minimized) WindowState = maximised.Peek ? WindowState.Maximized : WindowState.Normal;
        Activate();
        Showing();
    }

    // The video

    /// Loads the music video of the track playing whenever something shows it, or will.
    private void LoadVideo()
    {
        var player = Player.Shared;
        var preference = new VideoPreference(Prefs.VideoByDefault.Value, player.Current?.Source, player.VideoChoice);
        var wanted = preference.Loads(Model.NowPlayingOnScreen, Model.TrayPlayerShown);
        var id = wanted ? player.VideoId : null;
        Reaction.Post(() => Model.Video.Follow(id, () => Player.Shared.Voice?.Position ?? 0));
    }

    // Keys

    private void DialogKeys(object? sender, KeyEventArgs args)
    {
        if (Dialogs.Open is not { } dialog) return;
        if (args.Key == Key.Escape) { args.Handled = true; dialog.Cancel(); }
        else if (args.Key == Key.Enter && dialog.Default is { } act && FocusManager?.GetFocusedElement() is not Button) { args.Handled = true; act(); }
        else if (args.KeyModifiers.HasFlag(KeyModifiers.Control) && args.Key is not (Key.A or Key.C or Key.V or Key.X or Key.Z or Key.Y or Key.Left or Key.Right or Key.Back or Key.Delete)) args.Handled = true;
    }

    private void Shortcuts(object? sender, KeyEventArgs args)
    {
        if (Dialogs.Open is not null) return;
        var player = Player.Shared;
        var control = args.KeyModifiers is KeyModifiers.Control || OperatingSystem.IsMacOS() && args.KeyModifiers is KeyModifiers.Meta;
        Action? act = args.Key switch
        {
            Key.Escape when args.KeyModifiers == KeyModifiers.None && Model.VideoFullScreen => () => Model.VideoFullScreen = false,
            Key.Escape when args.KeyModifiers == KeyModifiers.None && Model.NowPlayingShown => () => Model.NowPlayingShown = false,
            Key.Space when control => player.TogglePlayPause,
            Key.Right when control => player.Next,
            Key.Left when control => player.Previous,
            _ => null,
        };
        // The introduction covers the pages the others are about.
        if (act is null && !Model.Onboarding)
            act = args.Key switch
            {
                Key.OemComma when control => () => Model.Open(SidebarItem.Settings),
                Key.I when args.KeyModifiers == (KeyModifiers.Control | KeyModifiers.Shift) => Platform.ImportPlaylists,
                Key.R when control => () => _ = Model.RefreshLibraries(),
                Key.F when control && page.Child is CollectionPage collection && !Model.NowPlayingShown => collection.FindInList,
                Key.OemOpenBrackets when control && Model.CanGoBack => Model.GoBack,
                Key.Left when args.KeyModifiers == KeyModifiers.Alt && Model.CanGoBack => Model.GoBack,
                Key.BrowserBack when Model.CanGoBack => Model.GoBack,
                // By the character, for keyboards where [ is typed with other keys.
                _ when control && args.KeySymbol == "[" && Model.CanGoBack => Model.GoBack,
                _ when control && args.KeySymbol == "," => () => Model.Open(SidebarItem.Settings),
                _ => null,
            };
        if (act is null) return;
        args.Handled = true;
        act();
    }

    // Files dropped on a page are handled there; elsewhere nothing takes them.
}

/// The search in the window's header, as a list's own: a magnifier button that opens the field. The
/// field stays open while it holds text (also text put there from elsewhere, such as an artist's name);
/// its clear button and Escape close it, and so does clicking away while it is empty.
public sealed class HeaderSearch : Decorator
{
    private static AppModel Model => Shell.Model;
    private readonly State<bool> open = new(false);

    public HeaderSearch()
    {
        var shown = new State<bool>(false);
        this.Track(_ => shown.Value = open.Value || Model.SearchQuery.Length > 0);
        this.Track(_ => { if (Model.SearchQuery.Trim().Length > 0) Reaction.Post(() => { if (Model.SearchQuery.Trim().Length > 0) Model.Open(SidebarItem.Search); }); });
        var resets = Reaction.Untracked(() => Model.SearchResets);
        this.Track(_ => { if (Model.SearchResets == resets) return; resets = Model.SearchResets; Reaction.Post(Close); });
        Child = new Live(() => shown.Value ? Reaction.Untracked(Field) : Buttons.Circle("search", "Search Songs and Artists", () => open.Value = true, MainWindow.HeaderControl));
    }

    private Control Field()
    {
        var box = new SearchBox("Search songs and artists", MainWindow.SearchWidth, MainWindow.HeaderControl, Close);
        box.Field.Text = Model.SearchQuery;
        // Text put there from elsewhere leaves the keyboard where it is.
        if (open.Peek) box.Field.Focused();
        box.Field.Box.TextChanged += (_, _) => Model.SearchQuery = box.Field.Text;
        box.Track(_ => { if (box.Field.Text != Model.SearchQuery) box.Field.Text = Model.SearchQuery; });
        box.Field.Submit = () => { Model.Open(SidebarItem.Search); Model.SearchSubmissions++; };
        box.Field.Box.LostFocus += (_, _) => { if (Model.SearchQuery.Trim().Length == 0) Close(); };
        return box.FadesIn();
    }

    private void Close()
    {
        Model.SearchQuery = "";
        open.Value = false;
    }
}

/// Round pictures of accounts.
public static class Avatars
{
    public static Control Make(string? url, double size) =>
        UI.Layers(new Icon("person.fill", size / 1.25 * 1.1, Look.Secondary), url is null ? null : new Artwork(url, size, size / 2)).Size(size, size);

    /// The Spotify profile picture, or a person when there is none.
    public static Control Mine(double size) => new Live(() =>
    {
        var model = Shell.Model;
        return Make(model.SpotifyUser is not null && model.SpotifyProfile?.Username == model.SpotifyUser ? model.SpotifyProfile?.ImageUrl : null, size);
    });
}
