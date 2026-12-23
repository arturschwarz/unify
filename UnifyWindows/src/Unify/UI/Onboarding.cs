using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Threading;

namespace Unify;

/// The introduction shown at the very first launch, over the whole window: a welcome, what Unify brings
/// together, what it does, then the services to sign in to. Signing in is optional, and the introduction
/// can be skipped straight to the sign-ins. A two-finger swipe on the touchpad turns the pages too.
public sealed class OnboardingView : UserControl
{
    private const int Last = 3;
    private static AppModel Model => Shell.Model;
    private readonly State<int> step = new(0);
    private readonly Panel pages = new() { ClipToBounds = true };
    private Control? shown;
    private double travel;
    private DateTime swiped;

    public OnboardingView()
    {
        Focusable = true;
        // A soft lime light behind the top of the page.
        var glow = new Border
        {
            Height = 520, VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false,
            Background = new RadialGradientBrush
            {
                Center = new(0.5, 0, RelativeUnit.Relative), GradientOrigin = new(0.5, 0, RelativeUnit.Relative), RadiusX = new(520, RelativeUnit.Absolute), RadiusY = new(520, RelativeUnit.Absolute),
                GradientStops = { new(Look.Rgb(0xE3FF77, 0.16), 0), new(Look.Rgb(0xE3FF77, 0), 1) },
            },
        };
        var skip = Buttons.Plain("Skip Intro", () => Go(Last), Look.Secondary);
        skip.Track(_ => skip.IsVisible = step.Value != Last);
        // Clear of the window buttons, which stay over the introduction.
        var top = UI.Row(0, UI.Spacer(), skip).Pad(24, 40, 24, 0);
        top.Height = 28;

        var back = Buttons.Plain("Back", () => Go(step.Peek - 1), Look.Ink);
        back.Track(_ => back.IsVisible = step.Value > 0);
        var main = new Live(() => step.Value switch
        {
            0 => Buttons.Accent("Get Started", () => Go(1)),
            Last => Model.HasAccount ? Buttons.Accent("Start Listening", Model.FinishOnboarding) : Buttons.Push("Skip for Now", Model.FinishOnboarding, large: true),
            _ => Buttons.Accent("Continue", () => Go(step.Peek + 1)),
        }).At(HorizontalAlignment.Right, VerticalAlignment.Center);
        var bottom = UI.Layers(Dots(), back.At(HorizontalAlignment.Left, VerticalAlignment.Center), main).Pad(28, 8, 28, 24);
        Content = UI.Layers(UI.Box(null, Look.Background), glow, UI.Column(0, top, pages.Grow(), bottom));
        AttachedToVisualTree += (_, _) =>
        {
            if (shown is null) Show(0, 0);
            Dispatcher.UIThread.Post(() => Focus(), DispatcherPriority.Loaded);
        };
        AddHandler(PointerWheelChangedEvent, Swipe, RoutingStrategies.Tunnel);
    }

    protected override void OnKeyDown(KeyEventArgs args)
    {
        // Not on the sign-ins, where Enter and Escape belong to the fields being typed in.
        if (step.Peek == Last || args.Key is not (Key.Enter or Key.Escape)) return;
        args.Handled = true;
        Go(step.Peek + (args.Key == Key.Enter ? 1 : -1));
    }

    /// Two fingers moving across the touchpad, one page a swipe: only one mostly sideways counts, so a page
    /// taller than the window still scrolls.
    private void Swipe(object? sender, PointerWheelEventArgs args)
    {
        // A pause ends the swipe before.
        if (DateTime.Now - swiped > TimeSpan.FromMilliseconds(250)) travel = 0;
        swiped = DateTime.Now;
        if (double.IsNaN(travel) || Math.Abs(args.Delta.X) <= Math.Abs(args.Delta.Y)) return;
        travel += args.Delta.X;
        if (Math.Abs(travel) < 1) return;
        var next = step.Peek + (travel < 0 ? 1 : -1);
        travel = double.NaN;
        Go(next);
    }

    private void Go(int next)
    {
        if (next is < 0 or > Last || next == step.Peek) return;
        Show(next, next > step.Peek ? 1 : -1);
        step.Value = next;
    }

    /// Slides the page in from the side the user is going to, and the one before out on the other.
    private async void Show(int index, int direction)
    {
        var before = shown;
        var scroller = UI.Scroll(new Control());
        var content = Page(index);
        var holder = UI.Box(content, padding: new(40, 12));
        holder.VerticalAlignment = VerticalAlignment.Center;
        content.HorizontalAlignment = HorizontalAlignment.Center;
        scroller.Content = holder;
        // Centred in the space it has, scrolling when it is taller than that.
        scroller.PropertyChanged += (_, change) => { if (change.Property == ScrollViewer.ViewportProperty) holder.MinHeight = scroller.Viewport.Height; };
        content.VerticalAlignment = VerticalAlignment.Center;
        shown = scroller;
        pages.Children.Add(scroller);
        if (direction == 0) return;
        var width = pages.Bounds.Width;
        scroller.RenderTransform = UI.Shift(width * direction, 0);
        scroller.Opacity = 0;
        foreach (var page in new[] { before, scroller }) page?.Animate(350, RenderTransformProperty, OpacityProperty);
        if (before is not null) before.IsHitTestVisible = false;
        await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Loaded);
        scroller.RenderTransform = UI.Shift(0, 0);
        scroller.Opacity = 1;
        if (before is null) return;
        before.RenderTransform = UI.Shift(-width * direction, 0);
        before.Opacity = 0;
        await Task.Delay(400);
        pages.Children.Remove(before);
    }

    /// Where the introduction is: one dot per page, the current one a longer lime bar.
    private Control Dots() => UI.Row(6, Enumerable.Range(0, Last + 1).Select(index =>
    {
        var dot = UI.Box(null, null, 3.5).Size(7, 7).Animate(300, WidthProperty);
        return (Control)dot.Track(_ =>
        {
            dot.Background = index == step.Value ? Look.Ink : Look.TextAt(0.2);
            dot.Width = index == step.Value ? 22 : 7;
        });
    }).ToArray()).Center();

    // Pages

    private static Control Page(int index) => index switch { 0 => Welcome(), 1 => Library(), 2 => Features(), _ => Accounts() };

    private static Control Title(string title, string subtitle)
    {
        var text = UI.Text(subtitle, Fonts.Title3, brush: Look.Secondary, lines: 0).Center();
        (text.TextAlignment, text.MaxWidth) = (TextAlignment.Center, 560);
        return UI.Column(10, UI.Text(title, 34, FontWeight.Bold).Center(), text);
    }

    private static Control Welcome()
    {
        var picture = new Image { Source = App.Picture }.Size(148, 148);
        RenderOptions.SetBitmapInterpolationMode(picture, BitmapInterpolationMode.HighQuality);
        picture.Effect = new DropShadowEffect { BlurRadius = 80, OffsetX = 0, OffsetY = 0, Color = Look.Rgb(0xE3FF77), Opacity = 0.35 };
        var words = UI.Column(12, UI.Text("Welcome to Unify", 44, FontWeight.Bold).Center(), UI.Text("All your music. One Windows app.", Fonts.Title2, brush: Look.Ink).Center());
        (picture.RenderTransform, words.RenderTransform) = (UI.Scale(0.85), UI.Shift(0, 12));
        foreach (var part in new Control[] { picture, words })
        {
            part.Opacity = 0;
            part.Animate(700, RenderTransformProperty, OpacityProperty);
            part.AttachedToVisualTree += async (_, _) =>
            {
                await Task.Delay(100);
                part.Opacity = 1;
                part.RenderTransform = part == picture ? UI.Scale(1) : UI.Shift(0, 0);
            };
        }
        return UI.Column(28, picture.Center(), words);
    }

    private static readonly MusicSource[] Services = [MusicSource.Spotify, MusicSource.YoutubeMusic, MusicSource.SoundCloud];

    private static Control Library()
    {
        Control Tile(string name, Control icon) => UI.Box(UI.Column(14, icon.Center(), UI.Text(name, weight: FontWeight.Bold).Center()).Center(), Look.Card, 18).Size(136, 132);
        var tiles = Services.Select(service => Tile(service.Label(), SourceIcon.Coloured(service, 56)))
            .Append(Tile("Your PC", UI.Box(new Icon("note.house", 27, Look.OnAccent), Look.Accent, 14).Size(56, 56)));
        return UI.Column(36, Title("One library, every service", "Your playlists and likes from Spotify, YouTube Music and SoundCloud, side by side with the music on your PC. Search them all at once and mix them in playlists of your own."),
            UI.Row(16, tiles.ToArray()).Center());
    }

    private static Control Features()
    {
        (string Icon, string Title, string Text)[] features =
        [
            ("sparkles", "A Home that knows you", "Your top artists, what's on repeat and new music from the artists you love."),
            ("arrow.circle.fill", "Listen offline", "Download any playlist and take it with you."),
            ("sliders", "Sound your way", "A ten-band equalizer and smooth transitions between songs."),
            ("video", "Music videos", "Switch a song to its music video with one click."),
            ("menubar", "Always within reach", "A mini player in the system tray keeps the music going."),
            ("lock", "Private by design", "Your history and playlists stay on this PC."),
        ];
        var grid = new Columns(300, 14, 14, most: 2, fewest: 2) { MaxWidth = 720 };
        grid.Children.AddRange(features.Select(feature => UI.Box(UI.Row(14,
            UI.Box(new Icon(feature.Icon, 18, Look.OnAccent), Look.Accent, 10).Size(38, 38).At(HorizontalAlignment.Left, VerticalAlignment.Top),
            UI.Column(3, UI.Text(feature.Title, weight: FontWeight.Bold), UI.Text(feature.Text, brush: Look.Secondary, lines: 0)).Grow()), Look.Card, 14, new(14))));
        return UI.Column(32, Title("Made for listening", "Everything you need, and nothing in the way."), grid);
    }

    // Accounts

    /// The optional sign-ins, each opening the service's own sign-in in a browser window, as Account
    /// Settings does.
    private static Control Accounts()
    {
        var other = new SpotifyOther();
        var cards = UI.Column(12,
            Card(MusicSource.Spotify, "Your playlists, Liked Songs and mixes made for you.",
                () => Model.SpotifyUser is not { } user ? null : Model.SpotifyProfile?.Username == user ? Model.SpotifyProfile.DisplayName ?? user : user, "Continue with Google…", WebSignIn.SpotifyGoogle, other),
            Card(MusicSource.YoutubeMusic, "Your library, Liked Music and suggestions picked for you.", () => Model.YouTubeAccountInfo?.Name, "Sign In…", WebSignIn.Google),
            Card(MusicSource.SoundCloud, "Your likes, playlists and full Go+ streams.", () => Model.SoundCloudAccount?.Name, "Sign In…", WebSignIn.SoundCloud));
        cards.MaxWidth = 600;
        return UI.Column(32, Title("Bring your music along", "Sign in to see your playlists and likes in Unify. It's optional: YouTube Music and SoundCloud search and play without an account, and you can sign in any time in Settings."), cards);
    }

    /// A service to sign in to: what signing in brings, then a button for its sign-in window, or who is
    /// signed in. [extra] goes under it, lined up with the text.
    private static Control Card(MusicSource service, string text, Func<string?> signedIn, string label, WebSignIn window, Control? extra = null)
    {
        var header = new Live(() =>
        {
            var name = signedIn();
            var state = service == MusicSource.Spotify ? Model.SpotifySignIn : SpotifySignIn.Idle;
            Control trailing = name is not null ? UI.Row(6, new Icon("check.fill", 14, Look.Ink), UI.Text("Connected", weight: FontWeight.SemiBold, brush: Look.Ink))
                : state.Stage == SignInStage.Working ? new Spinner() : Buttons.Push(label, () => BrowserWindow.Open(window));
            var failed = name is null && state.Stage == SignInStage.Failed;
            return UI.Row(14, UI.Layers(SourceIcon.Coloured(service, 40)).Size(44, 44), UI.Column(3, UI.Text(service.Label(), weight: FontWeight.Bold),
                UI.Text(failed ? state.Message : name is null ? text : $"Signed in as {name}", brush: failed ? Look.Red : Look.Secondary, lines: 2)).Grow().At(HorizontalAlignment.Stretch, VerticalAlignment.Center), trailing);
        });
        return UI.Box(UI.Column(10, header, extra?.Pad(58, 0, 0, 0)), Look.Card, 14, new(14));
    }

    /// Spotify's sign-ins without Google. Folded away under a link until asked for; the code field shows by
    /// itself once Spotify has sent a code.
    private sealed class SpotifyOther : Decorator
    {
        public SpotifyOther()
        {
            var (expanded, byPassword) = (new State<bool>(false), new State<bool>(false));
            Child = new Live(() =>
            {
                IsVisible = Model.SpotifyUser is null;
                var state = Model.SpotifySignIn;
                IsEnabled = state.Stage != SignInStage.Working;
                if (state.Stage == SignInStage.AwaitingCode)
                    return UI.Column(8, UI.Text($"Spotify sent a {state.CodeLength}-digit code to your email address.", brush: Look.Secondary, lines: 2), SpotifyForms.Code(Model.CancelSpotifySignIn, 160));
                if (!expanded.Value) return Buttons.Plain("Use email or password instead", () => expanded.Value = true, Look.Ink);
                var (fields, submit) = byPassword.Value ? SpotifyForms.Password() : SpotifyForms.Email();
                return UI.Column(10, Segments.Make([("Email code", false), ("Password", true)], () => byPassword.Value, value => byPassword.Value = value),
                    UI.Row(8, fields.Select(field => field.Grow()).Append(submit).ToArray()));
            });
        }
    }
}
