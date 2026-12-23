using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;

namespace Unify;

/// The picture of the music video, without any controls of its own. While [awake] says so and it is seen,
/// the display stays on.
public sealed class VideoSurface : Control
{
    private readonly Func<bool> shown;
    private readonly bool keepsDisplayAwake;
    private bool running;

    public VideoSurface(Func<bool> shown, bool keepsDisplayAwake = false)
    {
        (this.shown, this.keepsDisplayAwake) = (shown, keepsDisplayAwake);
        IsHitTestVisible = false;
        RenderOptions.SetBitmapInterpolationMode(this, BitmapInterpolationMode.MediumQuality);
        this.Track(_ => { if (this.shown()) Start(); else if (keepsDisplayAwake) Platform.DisplayAwake = false; });
        DetachedFromVisualTree += (_, _) => { running = false; if (keepsDisplayAwake) Platform.DisplayAwake = false; };
    }

    /// Looks for a new picture at each frame of the display, while shown.
    private void Start()
    {
        if (running || TopLevel.GetTopLevel(this) is not { } top) return;
        running = true;
        double last = double.NaN;
        void Next(TimeSpan _)
        {
            if (!running) return;
            if (!Reaction.Untracked(shown)) { running = false; return; }
            if (Shell.Model.Video.Reader?.Current() is { } frame && frame.Time != last)
            {
                last = frame.Time;
                InvalidateVisual();
            }
            if (keepsDisplayAwake) Platform.DisplayAwake = Player.Shared.IsPlaying;
            top.RequestAnimationFrame(Next);
        }
        top.RequestAnimationFrame(Next);
    }

    public override void Render(DrawingContext context)
    {
        if (Shell.Model.Video.Reader?.Current() is not { } frame) return;
        // The whole picture, in its own shape.
        var aspect = Reaction.Untracked(() => Shell.Model.Video.Aspect);
        var size = Bounds.Width / Bounds.Height > aspect ? new Size(Bounds.Height * aspect, Bounds.Height) : new Size(Bounds.Width, Bounds.Width / aspect);
        // Laid out in that shape already, a rounding must not leave a line at an edge.
        if (Math.Abs(size.Width - Bounds.Width) < 1.5 && Math.Abs(size.Height - Bounds.Height) < 1.5) size = Bounds.Size;
        context.DrawImage(frame.Bitmap, new Rect(frame.Bitmap.Size), new Rect(new Point((Bounds.Width - size.Width) / 2, (Bounds.Height - size.Height) / 2), size));
    }
}

/// The large player's place over the window: it slides up when it opens and away when it closes, and is
/// only there in between.
public sealed class SlidingPlayer : Decorator
{
    private static AppModel Model => Shell.Model;
    /// Up, with the slide over: the video takes the cover's place only then.
    public static readonly State<bool> Settled = new(false);
    private int slide;

    public SlidingPlayer()
    {
        ClipToBounds = true;
        IsVisible = false;
        this.Track(_ => Slide(Model.NowPlayingShown));
    }

    private async void Slide(bool open)
    {
        if (!open && Child is null) return;
        var turn = ++slide;
        if (open)
        {
            IsVisible = true;
            if (Child is null)
            {
                Child = Reaction.Untracked(() => new NowPlayingView());
                Child.RenderTransform = UI.Shift(0, Math.Max(400, ((Control)Parent!).Bounds.Height));
                Child.Animate(350, RenderTransformProperty);
                await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Loaded);
                if (turn != slide) return;
            }
            Child.RenderTransform = UI.Shift(0, 0);
            await Task.Delay(370);
            if (turn == slide) Settled.Value = true;
            return;
        }
        Child!.RenderTransform = UI.Shift(0, Bounds.Height);
        await Task.Delay(370);
        if (turn != slide) return;
        Settled.Value = false;
        Child = null;
        IsVisible = false;
        Model.NowPlayingOnScreen = false;
    }
}

/// The large player: the cover (or the music video), the track, its controls and what plays next.
/// Escape closes it.
public sealed class NowPlayingView : UserControl
{
    private static AppModel Model => Shell.Model;
    private static Player Player => Player.Shared;
    private static MusicVideo Video => Model.Video;
    private readonly State<Size> room = new(default);

    private static bool ShowsVideo => new VideoPreference(Prefs.VideoByDefault.Value, Player.Current?.Source, Player.VideoChoice).Shows;
    private static bool HasVideo => !Video.Failed && (Player.HasMusicVideo || Video.Ready);
    // A track with a video shows its frame at once, even before the first picture.
    private static bool ShowsPicture => ShowsVideo && HasVideo && SlidingPlayer.Settled.Value;

    public NowPlayingView()
    {
        var cover = new Artwork(double.NaN, near: 460);
        cover.Track(_ => cover.Url = Player.Current?.ImageUrl);
        var surface = new VideoSurface(() => ShowsPicture && Video.Ready && !Model.VideoFullScreen, keepsDisplayAwake: true);
        var spinner = Look.With(Look.Night, () => new Spinner(28));
        var picture = new Border { Background = Brushes.Black, CornerRadius = new(12), ClipToBounds = true, Child = UI.Layers(surface, spinner) };
        var shadow = new Border { BoxShadow = new(new BoxShadow { Blur = 48, OffsetY = 12, Color = Look.Rgb(0, 0.35) }), CornerRadius = new(14) };
        var full = OnPicture("expand", 13, () => { Player.VideoChoice = true; Model.VideoFullScreen = true; });
        full.Tip("Full Screen Video");
        var toggleIcon = new Icon("video", 14, Brushes.White);
        var toggle = OnPicture(toggleIcon, () => Player.VideoChoice = !ShowsVideo);
        var frame = UI.Layers(shadow, cover, picture, UI.Row(10, full, toggle).At(HorizontalAlignment.Right, VerticalAlignment.Bottom).Pad(0, 0, 10, 10));
        frame.Center();

        var details = Details();
        details.HorizontalAlignment = HorizontalAlignment.Center;
        var queue = new Decorator { Width = 340, Margin = new(0, 24, 24, 24) };
        var middle = UI.Column(24, frame, details);
        middle.VerticalAlignment = VerticalAlignment.Center;
        var row = UI.Row(0, middle.Pad(40, 0).Grow(), queue).Pad(0, MainWindow.HeaderHeight + 24, 0, 20);
        row.Track(_ =>
        {
            // The heights are those under the header, the margins of the row included.
            var (width, height) = (room.Value.Width, room.Value.Height - MainWindow.HeaderHeight);
            if (width <= 0) return;
            // Up Next only when the window has room and there is more than one song to list; without it the
            // cover and controls take the middle of the whole width.
            var showsQueue = width >= 860 && Player.Queue.Count > 1;
            queue.IsVisible = showsQueue;
            if (showsQueue) queue.Child ??= new UpNext(); else queue.Child = null;
            // The details under the cover take about 290 points, the margins about 90.
            var space = (showsQueue ? width - 380 : width) - 80;
            var side = Math.Max(Math.Min(Math.Min(height - 340, space - 40), 460), 140);
            var wide = Math.Max(280, Math.Min(Math.Min(space, (height - 340) * Video.Aspect), 1280));
            var shows = ShowsPicture;
            frame.Size(shows ? wide : side, shows ? wide / Video.Aspect : side);
            cover.Opacity = shows ? 0 : 1;
            picture.IsVisible = shows;
            spinner.IsVisible = shows && !Video.Ready;
            details.Width = Math.Max(side, 320);
            full.IsVisible = shows;
            toggle.IsVisible = HasVideo;
            toggleIcon.Symbol = ShowsVideo ? "photo" : "video";
            toggle.Tip(ShowsVideo ? "Show the Cover" : "Show the Video");
        });
        SizeChanged += (_, change) => room.Value = change.NewSize;
        var close = PlayerControls.Toggle(opens: false, () => Model.NowPlayingShown = false).At(HorizontalAlignment.Right, VerticalAlignment.Top).Pad(0, MainWindow.HeaderHeight + 10, 18, 0);
        // Opaque, and the pointer stops here: what lies under it is not to be reached.
        Content = UI.Layers(new NowPlayingBackground(), row, close);
    }

    private static Pressable OnPicture(string icon, double size, Action click) => OnPicture(new Icon(icon, size, Brushes.White), click);
    private static Pressable OnPicture(Icon icon, Action click) => new(UI.Box(icon, Look.Brush(0, 0.55), 16).Size(32, 32), click);

    /// The width of the like button beside the title.
    private const double HeartSlot = 28;

    private static Control Details()
    {
        // The heart has a place of its own beside the title, and an empty one of the same width on the other
        // side keeps the title in the middle: a long title wraps before it, never under it.
        var title = UI.Text("", Fonts.Title, FontWeight.Bold, lines: 2);
        title.TextAlignment = TextAlignment.Center;
        var like = new LikeButton(size: 18);
        var album = UI.Text("", Fonts.Callout, brush: Look.Tertiary);
        var column = UI.Column(18,
            UI.Column(4, UI.Row(4, new Control { Width = HeartSlot }, title.Fit(), UI.Layers(like).Size(HeartSlot, HeartSlot)).Center(), PlayerControls.Subtitle(Fonts.Title3).Center(), album.Center()),
            PlayerControls.Scrubber(compact: false), PlayerControls.Transport(1.6, modes: true),
            UI.Row(10, PlayerControls.Output(24), PlayerControls.Volume(160)).Center());
        return column.Track(_ =>
        {
            title.Text = Player.Current?.Title ?? "Not playing";
            like.Music = Player.Current;
            album.Text = Player.Current?.Album;
            album.IsVisible = !string.IsNullOrEmpty(album.Text);
        });
    }
}

/// The cover, blurred and dimmed behind the large player, reaching under the header.
public sealed class NowPlayingBackground : Panel
{
    private readonly Image image = new() { Stretch = Stretch.UniformToFill, Opacity = 0.55 };
    private int generation;

    public NowPlayingBackground()
    {
        Background = Look.Background;
        ClipToBounds = true;
        RenderOptions.SetBitmapInterpolationMode(image, BitmapInterpolationMode.HighQuality);
        Children.Add(image);
        Children.Add(UI.Box(null, Look.Current.BackgroundAt(0.72)));
        this.Track(_ => Show(Player.Shared.Current?.ImageUrl));
    }

    private async void Show(string? url)
    {
        var attempt = ++generation;
        var cover = url is null ? null : ArtworkStore.Shared.Cached(url) ?? await ArtworkStore.Shared.Image(url);
        if (attempt == generation) image.Source = cover is null ? null : Blurred(cover);
    }

    /// The picture drawn small and smoothed: stretched over the window, that is a wide blur for nothing.
    private static unsafe Bitmap Blurred(Bitmap cover)
    {
        const int side = 64, reach = 3, passes = 3;
        using var small = cover.CreateScaledBitmap(new PixelSize(side, side), BitmapInterpolationMode.HighQuality);
        var blurred = new WriteableBitmap(new PixelSize(side, side), new Vector(96, 96), PixelFormat.Bgra8888, AlphaFormat.Premul);
        using var target = blurred.Lock();
        small.CopyPixels(new PixelRect(0, 0, side, side), target.Address, target.RowBytes * side, target.RowBytes);
        var pixels = (byte*)target.Address;
        var line = new int[side];
        foreach (var (step, across) in new[] { (4, target.RowBytes), (target.RowBytes, 4) })
            for (var row = 0; row < side; row++)
                for (var channel = 0; channel < 3; channel++)
                    for (var pass = 0; pass < passes; pass++)
                    {
                        var start = pixels + row * across + channel;
                        for (var at = 0; at < side; at++)
                        {
                            var sum = 0;
                            for (var near = -reach; near <= reach; near++) sum += start[Math.Clamp(at + near, 0, side - 1) * step];
                            line[at] = sum / (2 * reach + 1);
                        }
                        for (var at = 0; at < side; at++) start[at * step] = (byte)line[at];
                    }
        return blurred;
    }
}

/// The whole queue: the tracks already played greyed out above the current one, which the list keeps in
/// view, and those to come. A click selects a track, a double-click plays it, so going back works too.
public sealed class UpNext : UserControl
{
    private const double RowHeight = 56;
    private static Player Player => Player.Shared;
    private readonly State<int?> selected = new(null);
    private readonly ScrollViewer scroller;
    private readonly DispatcherTimer glide = new() { Interval = TimeSpan.FromMilliseconds(15) };

    public UpNext()
    {
        var rows = new RowList(RowHeight, () => new QueueRow(this)).Pad(0, 0, 16, 0);
        var end = UI.Text("Nothing else is queued.", Fonts.Callout, brush: Look.Secondary).Pad(8, 8, 8, 0);
        // Room under the last rows, so the current one can stand at the top.
        var rest = new Control();
        scroller = UI.Scroll(UI.Column(0, rows, end, rest));
        scroller.Margin = new(0, 0, -12, 0);
        Content = UI.Box(UI.Column(10, UI.Text("Up Next", Fonts.Title3, FontWeight.Bold), scroller.Grow()), Look.TextAt(0.05), 14, new(16));
        IReadOnlyList<Music>? listed = null;
        var first = true;
        this.Track(_ =>
        {
            var (queue, index) = (Player.Queue, Player.Index);
            rows.Count = queue.Count;
            end.IsVisible = Player.RepeatMode == RepeatMode.Off && index == queue.Count - 1;
            // Rows are known by their place: a new queue must not keep the old selection.
            if (!ReferenceEquals(listed, queue)) selected.Value = null;
            listed = queue;
            if (index is { } current) Dispatcher.UIThread.Post(() => { ScrollTo(current * RowHeight, slides: !first); first = false; }, DispatcherPriority.Loaded);
        });
        DetachedFromVisualTree += (_, _) => glide.Stop();
        var (from, to, step) = (0.0, 0.0, 0);
        glide.Tick += (_, _) =>
        {
            var share = Math.Min(1, ++step / 20.0);
            scroller.Offset = new(0, from + (to - from) * (share < 0.5 ? 2 * share * share : 1 - Math.Pow(2 - 2 * share, 2) / 2));
            if (share >= 1) glide.Stop();
        };
        scrollStart = target => { (from, to, step) = (scroller.Offset.Y, target, 0); glide.Start(); };
        scroller.PointerWheelChanged += (_, _) => glide.Stop();
    }

    private readonly Action<double> scrollStart;

    private void ScrollTo(double top, bool slides)
    {
        var target = Math.Clamp(top, 0, Math.Max(0, scroller.Extent.Height - scroller.Viewport.Height));
        if (slides) scrollStart(target); else scroller.Offset = new(0, target);
    }

    private sealed class QueueRow : RowList.Row
    {
        public QueueRow(UpNext list)
        {
            var palette = Look.Current;
            var hover = new State<bool>(false);
            var cover = new Artwork(44);
            var badge = new Decorator();
            var now = UI.Box(new Icon("speaker.wave", 14, Look.Accent), Look.Brush(0, 0.45), Artwork.RadiusFor(44));
            var (title, artist, time) = (UI.Text(""), UI.Text("", Fonts.Callout, brush: palette.Secondary), UI.Digits("", Fonts.Callout, palette.Secondary));
            var content = UI.Row(10, UI.Layers(cover, badge, now).Size(44, 44), UI.Column(2, title, artist).Grow().At(HorizontalAlignment.Stretch, VerticalAlignment.Center), time);
            var body = UI.Box(content, Brushes.Transparent, 8, new(8, 5)).Pad(0, 0, 0, 2);
            Child = body;
            this.Track(_ =>
            {
                var place = this.place.Value;
                if (place < 0 || place >= Player.Queue.Count) return;
                var music = Player.Queue[place];
                var index = Player.Index;
                var current = place == index;
                cover.Url = music.ImageUrl;
                badge.Child = SourceIcon.Badge(music.Source, 44);
                now.IsVisible = current;
                (title.Text, artist.Text, time.Text) = (music.Title, music.Subtitle, music.Duration);
                title.FontWeight = current ? FontWeight.SemiBold : FontWeight.Normal;
                // Played tracks stay, greyed out, so the list can be gone back through.
                content.Opacity = place < index ? 0.45 : 1;
                body.Background = list.selected.Value == place ? palette.InkAt(0.2) : current ? palette.CardHover : hover.Value ? palette.Card : Brushes.Transparent;
                this.Tip($"Double-click to play {music.Title}");
            });
            PointerEntered += (_, _) => hover.Value = true;
            PointerExited += (_, _) => hover.Value = false;
            this.Clickable();
            PointerPressed += (_, _) => list.selected.Value = Place;
            DoubleTapped += (_, _) => Player.Jump(Place);
            this.Context(() => [new("Play", () => Player.Jump(Place))]);
        }
    }
}

/// The music video over the whole screen, with the playback controls in a flat bar along the bottom.
/// They fade out a few seconds after they show, and moving the mouse or a click on the video brings them
/// back. Escape, a double-click or the button in the bar leaves.
public sealed class FullScreenVideo : UserControl
{
    private static AppModel Model => Shell.Model;
    private static Player Player => Player.Shared;
    private static bool HasVideo => !Model.Video.Failed && (Player.HasMusicVideo || Model.Video.Ready);
    private readonly DispatcherTimer hiding = new() { Interval = TimeSpan.FromSeconds(3) };
    private readonly Control controls;
    /// The pointer is over the controls: they stay while it is.
    private bool overControls;
    private Point? pointer;

    public FullScreenVideo()
    {
        Background = Brushes.Black;
        Focusable = true;
        var cover = new Artwork(360).Center();
        cover.Track(_ => cover.Url = Player.Current?.ImageUrl);
        var surface = new VideoSurface(() => HasVideo && Model.Video.Ready, keepsDisplayAwake: true);
        var spinner = new Spinner(32);
        // The video once it can be shown; until then the song's cover, with a spinner while one is coming.
        var picture = UI.Layers(UI.Box(null, Brushes.Black), cover, surface, spinner).Track(_ =>
        {
            var ready = HasVideo && Model.Video.Ready;
            (cover.IsVisible, surface.IsVisible, spinner.IsVisible) = (!ready, ready, HasVideo && !ready);
        });
        picture.DoubleTapped += (_, _) => Model.VideoFullScreen = false;
        picture.PointerPressed += (_, _) => Reveal();
        controls = Controls();
        Content = UI.Layers(picture, controls).Ink(Look.Text);
        PointerMoved += (_, args) =>
        {
            var now = args.GetPosition(this);
            // Only a move brings the controls back, not a pointer reported again where it stands.
            var moved = pointer is not { } before || Math.Abs(now.X - before.X) >= 1 || Math.Abs(now.Y - before.Y) >= 1;
            pointer = now;
            if (moved) Reveal();
        };
        hiding.Tick += (_, _) =>
        {
            hiding.Stop();
            controls.Opacity = 0;
            controls.IsHitTestVisible = false;
            Cursor = new Cursor(StandardCursorType.None);
        };
        AttachedToVisualTree += (_, _) => { Reveal(); Dispatcher.UIThread.Post(() => Focus()); };
        DetachedFromVisualTree += (_, _) => hiding.Stop();
        // A new song keeps to the video, whatever the setting for the cover is.
        int? playing = Player.Index;
        this.Track(_ => { if (Player.Index == playing) return; playing = Player.Index; Reaction.Post(() => Player.VideoChoice = true); });
    }

    private void Reveal()
    {
        controls.Opacity = 1;
        controls.IsHitTestVisible = true;
        Cursor = Cursor.Default;
        hiding.Stop();
        if (!overControls) hiding.Start();
    }

    /// The scrubber across the width; under it the song, the transport in the middle, volume and exit.
    private Control Controls()
    {
        var title = UI.Text("", weight: FontWeight.Bold);
        title.Track(_ => title.Text = Player.Current?.Title ?? "Not playing");
        var song = UI.Column(2, title, PlayerControls.Subtitle(Fonts.Callout, links: false).Left());
        song.MaxWidth = 300;
        var bar = UI.Column(8, PlayerControls.Scrubber(compact: false), UI.Layers(
            UI.Row(14, song.Center(), UI.Spacer(16), PlayerControls.Volume(120), Buttons.Symbol(new Icon("shrink", 14, Look.Text), "Exit Full Screen (Esc)", () => Model.VideoFullScreen = false, 28)),
            PlayerControls.Transport(1.15)));
        var box = UI.Box(bar, new LinearGradientBrush
        {
            StartPoint = new(0, 0, RelativeUnit.Relative), EndPoint = new(0, 1, RelativeUnit.Relative), GradientStops = { new(Colors.Transparent, 0), new(Look.Rgb(0, 0.7), 1) },
        }, padding: new(28, 48, 28, 20)).Animate(300, OpacityProperty);
        box.VerticalAlignment = VerticalAlignment.Bottom;
        // Over the controls they stay; leaving them starts the wait again.
        box.PointerEntered += (_, _) => { overControls = true; hiding.Stop(); };
        box.PointerExited += (_, _) => { overControls = false; hiding.Stop(); hiding.Start(); };
        return box;
    }
}
