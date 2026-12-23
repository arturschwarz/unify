using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;

namespace Unify;

/// The panel over the tray icon: the song, its position and the controls, then a way back to the window
/// and a way to quit. While the song's music video plays, it fills the panel behind them, cropped evenly
/// to the panel's shape, black bars in the video included.
public sealed class TrayPlayer : Window
{
    private static AppModel Model => Shell.Model;
    private static Player Player => Player.Shared;
    private DateTime closed;

    private static bool ShowsVideo => Model.TrayPlayerShown && Model.Video.Ready && !Model.Video.Failed
        && new VideoPreference(false, Player.Current?.Source, Player.VideoChoice).ShowsInTray;

    public TrayPlayer()
    {
        Title = "Unify";
        (Width, SizeToContent, CanResize, ShowInTaskbar, Topmost) = (300, SizeToContent.Height, false, false, true);
        WindowDecorations = WindowDecorations.None;
        WindowStartupLocation = WindowStartupLocation.Manual;
        Win32Properties.SetWindowCornerPreference(this, Win32Properties.WindowCornerPreference.Round);
        (Background, Foreground, FontSize) = (Look.Tray.Raised, Look.Tray.Text, Fonts.Body);
        Content = Look.With(Look.Tray, () => UI.Layers(Picture(), Controls(), new Border { BorderBrush = Look.Separator, BorderThickness = new(1), CornerRadius = new(8), IsHitTestVisible = false }));
        ((Control)Content).Track(_ => Look.TrayOverVideo = ShowsVideo);
        // A click anywhere else puts it away.
        Deactivated += (_, _) => PutAway();
        KeyDown += (_, args) =>
        {
            if (args.Key == Key.Escape) PutAway();
            else if (args.Key == Key.Space && args.KeyModifiers == KeyModifiers.Control) Player.TogglePlayPause();
        };
        Closing += (_, args) => { if (args.CloseReason == WindowCloseReason.WindowClosing) { args.Cancel = true; PutAway(); } };
    }

    private static Control Controls()
    {
        var cover = new Artwork(64);
        cover.Track(_ => cover.Url = Player.Current?.ImageUrl);
        var badge = new Live(() => Player.Current is { } current ? SourceIcon.Badge(current.Source, 64) : null);
        var title = UI.Text("", weight: FontWeight.Bold);
        title.Track(_ => title.Text = Player.Current?.Title ?? "Not playing");
        var like = new LikeButton(size: 14);
        like.Track(_ => like.Music = Player.Current);
        return UI.Column(12,
            UI.Row(12, UI.Layers(cover, badge).Size(64, 64), UI.Column(3, title, PlayerControls.Subtitle(Fonts.Subheadline, links: false).Left()).Grow().At(HorizontalAlignment.Stretch, VerticalAlignment.Center), like),
            PlayerControls.Scrubber(compact: false), PlayerControls.Transport(1.1), UI.Row(10, PlayerControls.Output(), PlayerControls.Volume(160)).Center(), UI.Line(),
            UI.Column(2, Row("Open Unify", "window", App.OpenMain), Row("Quit Unify", "power", App.Quit))).Pad(14, 14);
    }

    /// A full-width row that lights up under the pointer, like a menu item.
    private static Control Row(string title, string icon, Action click)
    {
        var palette = Look.Current;
        var box = UI.Box(UI.Row(8, new Icon(icon, 13), UI.Text(title)), Brushes.Transparent, 5, new(8, 5));
        return new Pressable(box, click, (over, pressed) => box.Background = over ? palette.TextAt(pressed ? 0.16 : 0.1) : Brushes.Transparent) { HorizontalAlignment = HorizontalAlignment.Stretch };
    }

    private static Control Picture()
    {
        var surface = new VideoSurface(() => ShowsVideo);
        // Darker towards the controls, so they stay readable on a bright picture.
        var shade = UI.Box(null, new LinearGradientBrush
        {
            StartPoint = new(0, 0, RelativeUnit.Relative), EndPoint = new(0, 1, RelativeUnit.Relative), GradientStops = { new(Look.Rgb(0, 0.35), 0), new(Look.Rgb(0, 0.7), 1) },
        });
        var layer = UI.Layers(new Cropped(surface), shade).Animate(300, OpacityProperty);
        layer.IsHitTestVisible = false;
        layer.ClipToBounds = true;
        return layer.Track(_ => layer.Opacity = ShowsVideo ? 1 : 0);
    }

    /// Lays the frame out so the picture inside its black bars covers the panel.
    private sealed class Cropped : Panel
    {
        private readonly State<Rect> content = new(VideoBars.WholeFrame);
        private double aspect = 16.0 / 9;

        public Cropped(Control surface)
        {
            Children.Add(surface);
            this.Track(_ => { (content.Value, aspect) = (Model.Video.Content, Model.Video.Aspect); InvalidateArrange(); });
        }

        // Never what makes the panel as large as it is.
        protected override Size MeasureOverride(Size available) => default;

        protected override Size ArrangeOverride(Size final)
        {
            Children[0].Arrange(VideoBars.Covering(final, aspect, content.Peek));
            return final;
        }
    }

    /// Shows the panel by the tray, or puts it away.
    public void Toggle()
    {
        // The click on the icon has already taken the keyboard from the panel, which closed it.
        if (IsVisible || DateTime.Now - closed < TimeSpan.FromMilliseconds(300)) { PutAway(); return; }
        Model.TrayPlayerShown = true;
        Show();
        Place();
        Activate();
        App.FollowVideo();
    }

    public void PutAway()
    {
        if (!IsVisible) return;
        closed = DateTime.Now;
        Hide();
        Model.TrayPlayerShown = false;
        App.FollowVideo();
    }

    protected override void OnSizeChanged(SizeChangedEventArgs args)
    {
        base.OnSizeChanged(args);
        if (IsVisible) Place();
    }

    /// In the corner the tray is in: the end of the main screen, next to the taskbar.
    private void Place()
    {
        if ((Screens.Primary ?? Screens.All.FirstOrDefault()) is not { } screen) return;
        var (area, scale) = (screen.WorkingArea, screen.Scaling);
        var gap = (int)(12 * scale);
        var (width, height) = ((int)(Bounds.Width * scale), (int)(Bounds.Height * scale));
        // A taskbar along the top (or the Mac's menu bar) has the tray up there.
        var top = area.Y > screen.Bounds.Y && area.Bottom >= screen.Bounds.Bottom - 2 || OperatingSystem.IsMacOS();
        Position = new(area.Right - width - gap, top ? area.Y + gap : area.Bottom - height - gap);
    }
}
