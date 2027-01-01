using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;

namespace Unify;

/// The settings pages' own layout: groups as wide as the page, one under another.
public static class Form
{
    public static Control Page(string title, string? back, Action? goBack, params Control[] groups)
    {
        Pressable? way = null;
        if (back is not null)
        {
            var label = UI.Row(4, new Icon("chevron.left", 11, Look.Ink), UI.Text(back, brush: Look.Ink));
            way = new Pressable(label, goBack, (over, pressed) => label.Opacity = pressed ? 0.5 : over ? 0.8 : 1);
        }
        return UI.Column(0, UI.Column(6, way, UI.Text(title, Fonts.LargeTitle, FontWeight.Bold)).Pad(20, 16, 20, 0), UI.Scroll(UI.Column(22, groups).Pad(20, 18, 20, 24)).Grow());
    }

    /// A titled box of rows, with lines between them and a note under it. [rows] is asked again when what it
    /// read changes.
    public static Control Group(string title, string? footer, Func<IEnumerable<Control?>> rows) => UI.Column(8, UI.Text(title, weight: FontWeight.Bold),
        new Border { Child = new Live(() => Rows(rows())), Background = Look.Card, CornerRadius = new(10), BorderBrush = Look.TextAt(0.07), BorderThickness = new(1) },
        footer is null ? null : UI.Text(footer, Fonts.Callout, brush: Look.Secondary, lines: 0).Pad(12, 0));

    private static Control Rows(IEnumerable<Control?> rows)
    {
        var column = UI.Column(0);
        foreach (var row in rows.OfType<Control>())
        {
            if (column.Children.Count > 0) column.Children.Add(UI.Line().Pad(12, 0, 0, 0));
            row.VerticalAlignment = VerticalAlignment.Center;
            var box = UI.Box(row, null, 0, new(12, 8));
            box.MinHeight = 40;
            column.Children.Add(box);
        }
        return column;
    }

    /// A row's label on the left, what it shows or does on the right.
    public static Control Row(string label, params Control[] trailing) => UI.Row(12, UI.Text(label, lines: 2).Grow(), trailing.Length == 1 ? trailing[0] : UI.Row(10, trailing));
    public static Control Value(string label, string value) => Row(label, UI.Text(value, brush: Look.Secondary));
    public static Control Toggle(string label, Func<bool> get, Action<bool> set) => Row(label, Switch.Make(label, get, set));
    public static Control Toggle(string label, Setting<bool> setting) => Toggle(label, () => setting.Value, value => setting.Value = value);

    /// A button that shows what is chosen and opens the choices.
    public static Control Picker(string name, Func<string> chosen, Func<IEnumerable<MenuEntry?>> choices)
    {
        var holder = new Decorator { VerticalAlignment = VerticalAlignment.Center };
        return holder.Track(_ =>
        {
            Pressable button = null!;
            button = Buttons.Push(chosen(), () => Menus.Drop(button, choices()), menu: true);
            AutomationProperties.SetName(button, name + ": " + chosen());
            holder.Child = button;
        });
    }

    public static Pressable Enabled(this Pressable button, Func<bool> when) => button.Track(_ => button.IsEnabled = when());
}

public static class SettingsPages
{
    private static AppModel Model => Shell.Model;

    /// What the header's account button opens: the app's settings, with Account Settings among them.
    public static Control Settings()
    {
        LaunchAtLogin.Refresh();
        return Form.Page("Settings", null, null,
            Form.Group("Account", null, () => [Accounts_()]),
            Form.Group("Appearance", "System follows the light or dark mode set in Windows Settings.", () =>
            [
                Form.Row("Mode", Form.Picker("Mode", () => Look.Appearance.Value, () => new[] { "System", "Light", "Dark" }
                    .Select(mode => new MenuEntry(mode, () => { Look.Appearance.Value = mode; Look.Apply(); }, Checked: Look.Appearance.Value == mode)))),
            ]),
            Form.Group("Startup", "Unify then starts in the system tray, or with its window open if it is not kept running there. Windows lists it in Windows Settings › Apps › Startup, where you can turn it off too.", () =>
            [
                Form.Toggle("Open Unify when you sign in to Windows", () => LaunchAtLogin.IsOn, LaunchAtLogin.Set),
                LaunchAtLogin.Failure is { } failure ? UI.Text(failure, Fonts.Callout, brush: Look.Secondary, lines: 0) : null,
            ]),
            Form.Group("Background", "The music then keeps going when you close the window, and Unify’s icon in the system tray has the controls. When off, there is no icon, and closing the window quits Unify.", () =>
            [
                Form.Toggle("Keep Unify running in the system tray", Prefs.RunsInBackground),
            ]),
            Form.Group("Playback", "Unify always opens on the song you last played, paused where it stopped; resuming plays it on from there by itself. Overlapping fades each song out as the next one fades in, when a song ends by itself. A YouTube Music track with a music video loads it while playing, so the full screen player opens on the video. This uses much more data, even if you never open the player. When off, the button on the cover shows the video.", () =>
            [
                Form.Toggle("Resume the last song when Unify opens", Prefs.ResumeAtLaunch), Overlap(), Form.Toggle("Show video by default for YouTube Music", Prefs.VideoByDefault),
            ]),
            Form.Group("Equalizer", "Shapes everything Unify plays, at once.", EqualizerRows),
            Form.Group("Downloads", "Downloaded playlists play without a connection. While you are online they follow their playlist: new songs are fetched, and songs taken out are deleted. Each playlist's page has a download button.", DownloadRows),
            Form.Group("Library", "On your phone, choose “Export as CSV” on a playlist, move the file to this PC and import it here.", () =>
            [
                Form.Row("Playlist from a CSV file", Buttons.Push("Import…", Platform.ImportPlaylists)),
                Form.Row("Playlists of your accounts", Buttons.Push("Refresh", () => _ = Model.RefreshLibraries()).Enabled(() => !Model.LoadingLibraries)),
            ]),
            Form.Group("Sidebar", "Drag a section’s title in the sidebar to move it, or right-click the title for a menu.", () =>
            [
                Form.Row("Order of the sections", Buttons.Push("Reset", () => Model.SetSections(Enum.GetValues<SidebarSection>())).Enabled(() => !Model.Sections.SequenceEqual(Enum.GetValues<SidebarSection>()))),
            ]),
            Form.Group("Listening History", "Kept on this PC only, to show what you played lately and most.", () =>
            [
                Form.Value("Songs played", $"{Model.History.Plays.Count}"),
                Form.Row("Home page rankings", Buttons.Push("Clear History…", () => Dialogs.Ask("Clear your listening history?", "The Home page forgets what you played. This cannot be undone.", "Clear History",
                    Model.History.Clear), destructive: true).Enabled(() => Model.History.Plays.Count > 0)),
            ]),
            Form.Group("Updates", "A new version is then downloaded in the background while Unify is open. To install it, click the button next to your profile picture, which restarts Unify.", () =>
            [
                Form.Toggle("Download new versions automatically", () => Prefs.DownloadsUpdates.Value, value => { Prefs.DownloadsUpdates.Value = value; if (value) Updater.Shared.CheckSoon(); }),
            ]),
            Form.Group("About", null, () =>
            [
                Form.Value("Version", Updater.CurrentVersion), Form.Row("Introduction", Buttons.Push("Show Introduction", Model.ShowOnboarding)),
            ]));
    }

    private static Control Accounts_()
    {
        var connected = new[] { Model.SpotifyUser is null ? null : "Spotify", Model.YouTubeAccountInfo is null ? null : "YouTube Music", Model.SoundCloudAccount is null ? null : "SoundCloud" }.OfType<string>().ToList();
        return new Pressable(UI.Row(12, Avatars.Mine(32), UI.Column(2, UI.Text("Account Settings"),
            UI.Text(connected.Count == 0 ? "Sign in to Spotify, YouTube Music or SoundCloud" : string.Join(", ", connected), Fonts.Caption, brush: Look.Secondary)).Grow(),
            new Icon("chevron.right", 12, Look.Secondary)), () => Model.Open(SidebarItem.Accounts)) { HorizontalAlignment = HorizontalAlignment.Stretch };
    }

    private static Control Overlap()
    {
        var slider = new SlideBar(compact: true) { Width = 180, Step = 1, Maximum = 12, Moved = value => Prefs.Crossfade.Value = value };
        AutomationProperties.SetName(slider, "Overlap songs");
        var label = UI.Digits("", brush: Look.Secondary);
        (label.Width, label.TextAlignment) = (32, TextAlignment.Right);
        slider.Track(_ =>
        {
            slider.Value = Prefs.Crossfade.Value;
            label.Text = Prefs.Crossfade.Value == 0 ? "Off" : $"{(int)Prefs.Crossfade.Value} s";
        });
        return Form.Row("Overlap songs", slider, label);
    }

    /// The equalizer: on or off, a preset, and a slider for each band.
    private static IEnumerable<Control?> EqualizerRows()
    {
        var equalizer = Equalizer.Shared;
        yield return Form.Toggle("Equalizer", () => equalizer.Enabled, value => equalizer.Enabled = value);
        yield return Form.Row("Preset", Form.Picker("Preset", () => equalizer.Preset?.Name ?? "Custom", () => EqualizerPreset.All
            .Select(preset => new MenuEntry(preset.Name, () => equalizer.Apply(preset), Checked: equalizer.Preset == preset))));
        TextBlock Scale(string text) => UI.Digits(text, Fonts.Caption, Look.Tertiary).Left();
        var scale = UI.Column(0, Scale("+12"), UI.Spacer(), Scale("0"), UI.Spacer(), Scale("−12"));
        (scale.Height, scale.VerticalAlignment, scale.Margin) = (BandSlider.Tall, VerticalAlignment.Bottom, new(0, 0, 4, 20));
        var bands = UI.Row(0, Equalizer.Frequencies.Select((frequency, band) =>
        {
            var name = frequency >= 1000 ? $"{(int)(frequency / 1000)}k" : $"{(int)frequency}";
            var gain = UI.Digits("", Fonts.Caption, Look.Secondary).Center();
            gain.Track(_ => gain.Text = Gain(equalizer.Gains[band]));
            return (Control)UI.Column(6, gain, new BandSlider(name, () => equalizer.Gains[band], value => equalizer.SetGain(value, band)), UI.Digits(name, Fonts.Caption, Look.Secondary).Center()).Grow();
        }).Prepend(scale).ToArray()).Pad(0, 6);
        yield return bands.Track(_ => { bands.IsEnabled = equalizer.Enabled; bands.Opacity = equalizer.Enabled ? 1 : 0.45; });
        yield return Form.Row("Set every band to 0 dB", Buttons.Push("Reset", () => equalizer.Apply(EqualizerPreset.Flat)).Enabled(() => equalizer.Preset != EqualizerPreset.Flat));
    }

    public static string Gain(double gain) => gain == 0 ? "0" : (gain > 0 ? "+" : "") + gain.ToString("0.#", CultureInfo.InvariantCulture);

    private static IEnumerable<Control?> DownloadRows()
    {
        var downloads = Downloads.Shared;
        var manifest = downloads.Manifest;
        yield return Form.Value("Songs on this PC", manifest.Tracks.Count == 0 ? "None" : $"{manifest.Tracks.Count} · {Format.Bytes(manifest.Bytes)}");
        if (downloads.Paused is { } paused) yield return Form.Row(paused, Buttons.Push("Go On", downloads.RetryAll));
        var remove = Buttons.Push("Remove All…", () => Dialogs.Ask("Remove all downloads?", "Every downloaded song is deleted from this PC. The playlists themselves stay.", "Remove All Downloads", downloads.RemoveAll), destructive: true);
        remove.IsEnabled = manifest.Collections.Count > 0;
        yield return Form.Row(manifest.Collections.Count == 1 ? "1 downloaded playlist" : $"{manifest.Collections.Count} downloaded playlists", remove);
    }

    // Accounts

    public static Control Accounts() => Form.Page("Account Settings", "Settings", () => Model.Selection = SidebarItem.Settings,
        Form.Group("Spotify", "Opens a Spotify-linked Google sign-in in a browser window. Your library, playlists and search; every track plays through its YouTube Music match.", SpotifyRows()),
        Form.Group("YouTube Music", "Search and playback work without an account. Signing in adds your library playlists, and Unify uses your account to play the tracks YouTube refuses to play anonymously. Google may restrict accounts it sees used by other apps.", () =>
        [
            Model.YouTubeAccountInfo is { } account ? SignedIn(account.Name, account.Handle, account.PhotoUrl, Model.SignOutYouTube) : Buttons.Push("Sign in with Google…", () => BrowserWindow.Open(WebSignIn.Google)),
        ]),
        Form.Group("SoundCloud", "Search and playback work without an account. Signing in adds your likes, playlists and full Go+ streams.", () =>
        [
            Model.SoundCloudAccount is { } account ? SignedIn(account.Name, account.Permalink, account.PhotoUrl, Model.SignOutSoundCloud) : Buttons.Push("Sign in to SoundCloud…", () => BrowserWindow.Open(WebSignIn.SoundCloud)),
        ]));

    private static Control SignedIn(string name, string detail, string? photo, Action signOut) => UI.Row(8, Avatars.Make(photo, 32),
        UI.Column(1, UI.Text(name), detail.Length == 0 ? null : UI.Text(detail, Fonts.Caption, brush: Look.Secondary)).Grow().At(HorizontalAlignment.Stretch, VerticalAlignment.Center), Buttons.Push("Sign Out", signOut));

    private static Func<IEnumerable<Control?>> SpotifyRows()
    {
        var (manual, byPassword) = (new State<bool>(false), new State<bool>(false));
        return () =>
        {
            if (Model.SpotifyUser is { } user)
            {
                var profile = Model.SpotifyProfile?.Username == user ? Model.SpotifyProfile : null;
                return [SignedIn(profile?.DisplayName ?? user, "", profile?.ImageUrl, Model.SignOutSpotify).Tip($"Spotify username: {user}")];
            }
            var state = Model.SpotifySignIn;
            if (state.Stage == SignInStage.Working) return [UI.Row(8, new Spinner(), UI.Text("Signing in…"))];
            if (state.Stage == SignInStage.AwaitingCode)
                return [UI.Text($"Spotify sent a {state.CodeLength}-digit code to your email address.", lines: 2), SpotifyForms.Code(Model.CancelSpotifySignIn, double.NaN)];
            var rows = new List<Control?>
            {
                state.Stage == SignInStage.Failed ? UI.Text(state.Message, brush: Look.Red, lines: 0) : null,
                Buttons.Push("Continue with Google…", () => BrowserWindow.Open(WebSignIn.SpotifyGoogle)),
                Form.Toggle("Sign in with an email code or password instead", () => manual.Value, value => manual.Value = value),
            };
            if (!manual.Value) return rows;
            rows.Add(Form.Row("Sign in with", Segments.Make([("Email code", false), ("Password", true)], () => byPassword.Value, value => byPassword.Value = value)));
            var (fields, submit) = byPassword.Value ? SpotifyForms.Password() : SpotifyForms.Email();
            return rows.Concat(fields).Append(submit);
        };
    }
}

/// Spotify's sign-ins without Google: a code sent to the email address, or the password.
public static class SpotifyForms
{
    private static AppModel Model => Shell.Model;

    public static Control Code(Action cancel, double width)
    {
        var field = new Field("Code");
        void Submit() { if (field.Text.Trim().Length > 0) Model.SubmitSpotifyCode(field.Text.Trim()); }
        field.Submit = Submit;
        var go = Buttons.Push("Continue", Submit);
        go.IsEnabled = false;
        field.Box.TextChanged += (_, _) => go.IsEnabled = field.Text.Trim().Length > 0;
        if (double.IsNaN(width)) field.Grow(); else field.Width = width;
        return UI.Row(8, field, go, Buttons.Push("Cancel", cancel));
    }

    public static (Control[] Fields, Pressable Submit) Email()
    {
        var field = new Field("Email address");
        void Send() { if (field.Text.Contains('@')) Model.SignInSpotify(field.Text.Trim()); }
        field.Submit = Send;
        var send = Buttons.Push("Send Code", Send);
        send.IsEnabled = false;
        field.Box.TextChanged += (_, _) => send.IsEnabled = field.Text.Contains('@');
        return ([field], send);
    }

    public static (Control[] Fields, Pressable Submit) Password()
    {
        var (user, password) = (new Field("Email or username"), new Field("Password", secret: true));
        bool Ready() => user.Text.Trim().Length > 0 && password.Text.Length > 0;
        void SignIn()
        {
            if (!Ready()) return;
            var secret = password.Text;
            password.Text = "";
            Model.SignInSpotify(user.Text.Trim(), secret);
        }
        user.Submit = password.Submit = SignIn;
        var go = Buttons.Push("Sign In", SignIn);
        go.IsEnabled = false;
        user.Box.TextChanged += (_, _) => go.IsEnabled = Ready();
        password.Box.TextChanged += (_, _) => go.IsEnabled = Ready();
        return ([user, password], go);
    }
}

/// A vertical slider for one band, filled in the theme's lime from 0 dB to its value. A double click sets
/// it back to 0 dB; the arrow keys move it by half a decibel.
public sealed class BandSlider : Control
{
    public const double Tall = 132;
    private const double Knob = 14;
    private readonly Func<double> get;
    private readonly Action<double> set;
    private readonly Palette palette = Look.Current;
    private double value;

    public BandSlider(string label, Func<double> get, Action<double> set)
    {
        (this.get, this.set) = (get, set);
        this.Size(28, Tall).Center().Clickable();
        Focusable = true;
        AutomationProperties.SetName(this, label + " hertz");
        this.Track(_ => { value = get(); InvalidateVisual(); });
        DoubleTapped += (_, _) => set(0);
    }

    private static double Y(double gain) => Knob / 2 + (Equalizer.Highest - gain) / (Equalizer.Highest - Equalizer.Lowest) * (Tall - Knob);

    public override void Render(DrawingContext context)
    {
        context.FillRectangle(Brushes.Transparent, new Rect(Bounds.Size));
        var middle = Bounds.Width / 2;
        context.DrawRectangle(palette.TextAt(0.12), null, new Rect(middle - 2, 0, 4, Tall), 2, 2);
        context.FillRectangle(palette.Ink, new Rect(middle - 2, Math.Min(Y(value), Y(0)), 4, Math.Abs(Y(value) - Y(0))));
        context.DrawRectangle(palette.Text, null, new RoundedRect(new Rect(middle - Knob / 2, Y(value) - Knob / 2, Knob, Knob), Knob / 2), new BoxShadows(new BoxShadow { Blur = 4, OffsetY = 1, Color = Look.Rgb(0, 0.25) }));
    }

    private void Go(double y) => set(Equalizer.Highest - (y - Knob / 2) / (Tall - Knob) * (Equalizer.Highest - Equalizer.Lowest));

    protected override void OnPointerPressed(PointerPressedEventArgs args)
    {
        if (!args.Pressed(this)) return;
        args.Handled = true;
        args.Pointer.Capture(this);
        Focus();
        if (args.ClickCount == 1) Go(args.GetPosition(this).Y);
    }

    protected override void OnPointerMoved(PointerEventArgs args) { if (args.Pointer.Captured == this) Go(args.GetPosition(this).Y); }

    protected override void OnKeyDown(KeyEventArgs args)
    {
        if (args.Key is not (Key.Up or Key.Down)) return;
        set(get() + (args.Key == Key.Up ? 0.5 : -0.5));
        args.Handled = true;
    }
}
