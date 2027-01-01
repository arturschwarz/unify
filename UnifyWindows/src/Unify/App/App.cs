using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Controls.Primitives;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Styling;
using Avalonia.Themes.Fluent;
using Avalonia.Threading;

namespace Unify;

public sealed class App : Application
{
    private static IClassicDesktopStyleApplicationLifetime? desktop;
    private static TrayPlayer? tray;

    private static Bitmap? picture;
    /// The app's icon.
    public static Bitmap Picture => picture ??= new Bitmap(Assets.Open("icon.png"));
    public static WindowIcon WindowIcon => new(Assets.Open("icon.png"));

    public override void Initialize()
    {
        Name = "Unify";
        ColorPaletteResources Palette(uint accent, uint text) => new() { Accent = Look.Rgb(accent), RegionColor = Look.Rgb(text == 0 ? 0xF5F5F5u : 0x131313u) };
        Styles.Add(new FluentTheme { Palettes = { [ThemeVariant.Light] = Palette(0x5A7A0A, 0), [ThemeVariant.Dark] = Palette(0xE3FF77, 1) } });
        // Fields draw their own ground: the theme's would change it under the pointer and with the keyboard.
        foreach (var name in new[] { "TextControlBackground", "TextControlBackgroundPointerOver", "TextControlBackgroundFocused", "TextControlBackgroundDisabled",
            "TextControlBorderBrush", "TextControlBorderBrushPointerOver", "TextControlBorderBrushFocused", "TextControlBorderBrushDisabled" }) Resources[name] = Brushes.Transparent;
        foreach (var name in new[] { "TextControlForeground", "TextControlForegroundPointerOver", "TextControlForegroundFocused" }) Resources[name] = Look.Main.Text;
        Resources["TextControlThemeMinHeight"] = 0.0;
        Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
        Resources["TextControlBorderThemeThickness"] = new Thickness(0);
        Resources["ToolTipContentThemeFontSize"] = 12.0;
        // Menus like the app's other floating panels.
        foreach (var name in new[] { "MenuFlyoutPresenterBackground" }) Resources[name] = Look.Main.Floating;
        Resources["MenuFlyoutItemBackgroundPointerOver"] = Look.Main.TextAt(0.1);
        Resources["MenuFlyoutThemeMinHeight"] = 0.0;
        Resources["OverlayCornerRadius"] = new CornerRadius(8);
        // Scroll bars show only while the pointer is over what they scroll.
        Styles.Add(new Style(x => x.OfType<ScrollBar>()) { Setters = { new Setter(Visual.OpacityProperty, 0.0) } });
        Styles.Add(new Style(x => x.OfType<ScrollViewer>().Class(":pointerover").Template().OfType<ScrollBar>()) { Setters = { new Setter(Visual.OpacityProperty, 1.0) } });
        ActualThemeVariantChanged += (_, _) => Look.Follow();
    }

    public override void OnFrameworkInitializationCompleted()
    {
        desktop = ApplicationLifetime as IClassicDesktopStyleApplicationLifetime;
        if (desktop is not null) Launch(desktop);
        base.OnFrameworkInitializationCompleted();
    }

    private void Launch(IClassicDesktopStyleApplicationLifetime desktop)
    {
        desktop.ShutdownMode = ShutdownMode.OnExplicitShutdown;
        Look.Apply();
        Shell.Model = new AppModel();
        var window = new MainWindow();
        if (window.Screens.Primary is { } screen) SpotifyAndroid.Screen = (screen.Bounds.Width, screen.Bounds.Height, screen.Scaling);
        tray = new TrayPlayer();
        var icon = new TrayIcon { Icon = WindowIcon, ToolTipText = "Unify" };
        icon.Clicked += (_, _) => tray.Toggle();
        // Right click: what the panel's last rows do, and the controls by name.
        var play = new NativeMenuItem("Play");
        play.Click += (_, _) => Player.Shared.TogglePlayPause();
        NativeMenuItem Item(string title, Action act) { var item = new NativeMenuItem(title); item.Click += (_, _) => act(); return item; }
        // The Mac opens a menu on any click; the panel is the point there.
        if (!OperatingSystem.IsMacOS())
            icon.Menu = [Item("Open Unify", OpenMain), new NativeMenuItemSeparator(), play, Item("Next", Player.Shared.Next), Item("Previous", Player.Shared.Previous), new NativeMenuItemSeparator(), Item("Quit Unify", Quit)];
        TrayIcon.SetIcons(this, [icon]);
        var follow = new Reaction(() =>
        {
            var player = Player.Shared;
            play.Header = player.IsPlaying ? "Pause" : "Play";
            // Windows cuts a longer one off.
            var text = player.Current is { } song ? song.Title + (song.Subtitle.Length > 0 ? " – " + song.Subtitle : "") : "Unify";
            icon.ToolTipText = text.Length > 120 ? text[..119] + "…" : text;
        });
        follow.Run();
        var stay = new Reaction(() =>
        {
            icon.IsVisible = Prefs.RunsInBackground.Value;
            if (!icon.IsVisible) tray.PutAway();
        });
        stay.Run();
        desktop.ShutdownRequested += (_, _) => Finish();
        Program.Reopened = () => Dispatcher.UIThread.Post(OpenMain);
        // Opened by Windows at sign-in, it waits in the tray, if it has an icon there.
        if (desktop.Args?.Contains(LaunchAtLogin.Argument) != true || !Prefs.RunsInBackground.Value) window.Show();
#if WINDOWS
        MediaKeys.Start(window);
#endif
        FollowVideo();
        Sonos.Shared.Look();
        _ = Start();
    }

    private static async Task Start()
    {
        try { await Shell.Model.Start(); }
        catch (Exception error) { Log.Note("start: " + error); }
    }

    /// The music video is decoded only while something on screen can show it.
    public static void FollowVideo()
    {
        if (Shell.Window is { } window) Shell.Model.Video.Visible = window.Seen || tray?.IsVisible == true;
    }

    public static void OpenMain()
    {
        // Out of the way of the window it brings forward.
        tray?.PutAway();
        Shell.Window?.BringForward();
    }

    private static void Finish()
    {
        if (Shell.Window is not { Quitting: false } window) return;
        window.Quitting = true;
        window.SavePlacement();
        Player.Shared.SaveResume();
        Player.Shared.LeaveSonos();
        Settings.Shared.Flush();
    }

    public static void Quit()
    {
        Finish();
        Player.Shared.Pause();
        desktop?.Shutdown();
    }
}

public static class Program
{
    private const string Id = "de.arturschwarz.unify";
    /// Told when Unify is opened again while it runs.
    public static Action? Reopened;

    [STAThread]
    public static void Main(string[] args)
    {
        AppDomain.CurrentDomain.UnhandledException += (_, error) => Log.Note("crash: " + error.ExceptionObject);
        TaskScheduler.UnobservedTaskException += (_, error) => { Log.Note("unobserved: " + error.Exception.InnerException?.Message); error.SetObserved(); };
        // A downloaded version, putting itself in place of the one that started it.
        if (UpdateInstaller.Handles(args)) return;
        // A version that may not be changed where it is, and was updated elsewhere.
        if (UpdateInstaller.HandsOver(args)) return;
        EventWaitHandle? reopen = null;
        if (OperatingSystem.IsWindows())
        {
            reopen = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\" + Id, out var first);
            // One Unify at a time: a second one brings the first one's window forward.
            if (!first) { AllowSetForegroundWindow(-1); reopen.Set(); return; }
            new Thread(() => { while (reopen.WaitOne()) Reopened?.Invoke(); }) { IsBackground = true, Name = "Unify reopening" }.Start();
            Register();
        }
        Build().StartWithClassicDesktopLifetime(args);
        GC.KeepAlive(reopen);
    }

    public static AppBuilder Build() => AppBuilder.Configure<App>().UsePlatformDetect().WithInterFont();

    /// The name and icon Windows shows for Unify in its media controls.
    private static void Register()
    {
        if (!OperatingSystem.IsWindows()) return;
        try
        {
            SetCurrentProcessExplicitAppUserModelID(Id);
            var icon = AppFiles.PathOf("icon.png");
            if (!File.Exists(icon)) { using var file = File.Create(icon); using var source = Assets.Open("icon.png"); source.CopyTo(file); }
            using var key = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(@"Software\Classes\AppUserModelId\" + Id);
            key.SetValue("DisplayName", "Unify");
            key.SetValue("IconUri", icon);
        }
        catch (Exception error) { Log.Note("app name: " + error.Message); }
    }

    [DllImport("shell32", CharSet = CharSet.Unicode)] private static extern int SetCurrentProcessExplicitAppUserModelID(string id);
    [DllImport("user32")] private static extern bool AllowSetForegroundWindow(int process);
}
