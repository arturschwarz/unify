using System.Net;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;

namespace Unify;

/// A service's own sign-in, shown in a browser window inside Unify. Unify never sees the password: for
/// Google and SoundCloud it reads the session the page leaves in its own window's cookies; for Spotify it
/// captures the code and ID token Google returns and sends them to Login5. Nothing is read from the
/// user's other browsers.
public enum WebSignIn { SpotifyGoogle, Google, SoundCloud }

/// The browser window of one sign-in: the chrome, the web view, and the handoff to the account.
public sealed class BrowserWindow : Window
{
    private const string MusicHost = "music.youtube.com";
    private static readonly string[] YouTubeHomes = ["www.youtube.com", "m.youtube.com", "youtube.com"];
    private const string ReadConfig = "(function(){try{return ytcfg.get('VISITOR_DATA')?{v:ytcfg.get('VISITOR_DATA')||'',d:ytcfg.get('DATASYNC_ID')||''}:null}catch(e){return null}})()";
    /// The YouTube page is only here to sign in: its own player stays silent and hidden.
    private const string HidePlayer = "(function(){try{document.querySelectorAll('video,audio').forEach(function(m){m.pause()});" +
        "if(!document.getElementById('unify-hide')){var s=document.createElement('style');s.id='unify-hide';" +
        "s.textContent='ytmusic-player-bar,ytmusic-player-page,#player-bar-background{display:none!important}';document.head.appendChild(s)}}catch(e){}return 0})()";

    private static readonly Dictionary<WebSignIn, BrowserWindow> open = [];

    /// Each sign-in has one window, brought forward when asked for again.
    public static void Open(WebSignIn kind)
    {
        if (open.TryGetValue(kind, out var window)) { window.Activate(); return; }
        open[kind] = window = new BrowserWindow(kind);
        window.Closed += (_, _) => open.Remove(kind);
        if (Shell.Window is { IsVisible: true } main) window.Show(main); else window.Show();
    }

    private readonly WebSignIn kind;
    private readonly NativeWebView view = new();
    private readonly Panel page = new();
    private readonly Field address = new("Address", size: Fonts.Callout, plain: true);
    private readonly State<Uri?> current = new(null);
    private readonly State<bool> loading = new(false), connecting = new(false), canGoBack = new(false), canGoForward = new(false);
    private readonly State<string?> error = new(null);
    /// The sites are single-page apps: the session can land without a page load, so it is looked for on a timer.
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(0.7) };
    private bool sentToMusic, finished, checking;
    private DateTime? tokenSeen;

    private BrowserWindow(WebSignIn kind)
    {
        this.kind = kind;
        Title = kind switch { WebSignIn.SpotifyGoogle => "Sign in to Spotify", WebSignIn.Google => "Sign in to YouTube Music", _ => "Sign in to SoundCloud" };
        Icon = App.WindowIcon;
        (Width, Height, MinWidth, MinHeight) = (560, 720, 480, 600);
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        (Background, Foreground, FontSize) = (Look.Background, Look.Text, Fonts.Body);

        Pressable Tool(string icon, string tip, Action click) => Buttons.Symbol(new Icon(icon, 13, Look.Ink), tip, click, 24);
        var back = Tool("chevron.left", "Back", () => view.GoBack());
        back.Track(_ => back.IsEnabled = canGoBack.Value);
        var forward = Tool("chevron.right", "Forward", () => view.GoForward());
        forward.Track(_ => forward.IsEnabled = canGoForward.Value);
        var reload = new Live(() => loading.Value ? Tool("close", "Stop", () => view.Stop()) : Tool("refresh", "Reload", () => view.Refresh()));
        var mark = new Icon("globe", 11, Look.Secondary);
        mark.Track(_ => mark.Symbol = current.Value?.Scheme == "https" ? "lock" : "globe");
        var bar = UI.Box(UI.Row(6, mark, address.Grow()), Look.TextAt(0.08), 6, new(8, 5));
        address.Submit = Submit;
        var spinner = new Spinner();
        spinner.Track(_ => spinner.IsVisible = connecting.Value);
        var problem = new Live(() => error.Value is { } message ? UI.Box(UI.Text(message, Fonts.Callout, brush: Look.Red, lines: 0), Look.Brush(0xFF453A, 0.08), padding: new(12, 6)) : null);
        Content = UI.Column(0, UI.Row(8, back, forward, reload, bar.Grow(), spinner, Buttons.Plain("Cancel", Close, Look.Ink)).Pad(12, 8), problem, UI.Line(), page.Grow());

        // A clean start: no other account's session is reused, and nothing is kept after the window closes.
        view.EnvironmentRequested += (_, args) => WebProfiles.Private(args, "signin");
        if (WebProfiles.Agent is { } agent) view.UserAgent = agent;
        view.NavigationStarted += (_, args) =>
        {
            if (kind == WebSignIn.SpotifyGoogle && args.Request is { } url && SpotifyGoogle.Redirect(url) is { } redirect)
            {
                // Google's redirect back to Spotify carries the code and ID token. It is caught before it loads,
                // as the official app does: the browser never sends them anywhere.
                args.Cancel = true;
                if (!finished && (redirect.Code is not null || redirect.IdToken is not null)) Finish(() => Shell.Model.ConnectSpotifyGoogle(redirect.Code, redirect.IdToken));
                return;
            }
            loading.Value = true;
            Sync(args.Request);
        };
        view.NavigationCompleted += (_, args) => { loading.Value = false; Sync(args.Request ?? view.Source); Check(); };
        // A page that asks for a window of its own gets this one.
        view.NewWindowRequested += (_, args) => { args.Handled = true; if (args.Request is { } url) view.Navigate(url); };
        view.AdapterCreated += (_, _) => { if (view.Source is null || view.Source.Scheme == "about") view.Navigate(Start(kind)); };
        timer.Tick += (_, _) => Check();
        // The web view comes once the window stands: if Windows cannot start it, the window says so.
        Opened += (_, _) =>
        {
            try { page.Children.Add(view); timer.Start(); }
            catch (Exception problem)
            {
                Log.Note("sign-in window: " + problem);
                error.Value = "The sign-in page could not be opened: " + problem.Message;
            }
        };
        Closed += (_, _) => timer.Stop();
    }

    private static Uri Start(WebSignIn kind) => kind switch
    {
        WebSignIn.SpotifyGoogle => new(SpotifyGoogle.AuthorizationUrl(Guid.NewGuid().ToString(), Guid.NewGuid().ToString())),
        WebSignIn.Google => new("https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true" +
            "&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F"),
        _ => new("https://soundcloud.com/signin"),
    };

    private void Sync(Uri? url)
    {
        (canGoBack.Value, canGoForward.Value) = (view.CanGoBack, view.CanGoForward);
        if (url is null || url.Scheme == "about") return;
        current.Value = url;
        if (!address.Box.IsFocused) address.Text = url.AbsoluteUri;
    }

    /// Navigates to what was typed in the address bar, adding https:// and treating plain words as a search.
    private void Submit()
    {
        var text = address.Text.Trim();
        if (text.Length == 0) return;
        var target = text.Contains(' ') || !text.Contains('.') ? "https://www.google.com/search?q=" + Uri.EscapeDataString(text) : text.Contains("://") ? text : "https://" + text;
        if (Uri.TryCreate(target, UriKind.Absolute, out var url)) { view.Navigate(url); view.Focus(); }
    }

    // The session in the cookies

    private async void Check()
    {
        if (finished || checking || kind == WebSignIn.SpotifyGoogle || view.TryGetCookieManager() is not { } manager) return;
        checking = true;
        try
        {
            var cookies = await manager.GetCookiesAsync();
            if (finished) return;
            if (kind == WebSignIn.Google) await InspectGoogle(cookies); else InspectSoundCloud(cookies);
        }
        // A page on its way in or out answers nothing: the next look will tell.
        catch (Exception problem) { Log.Note("sign-in page: " + problem.GetType().Name); }
        finally { checking = false; }
    }

    private async Task InspectGoogle(IReadOnlyList<Cookie> cookies)
    {
        var host = view.Source?.Host ?? "";
        if (host == MusicHost) await view.Value(HidePlayer);
        // The cookies music.youtube.com receives: those of youtube.com and of music.youtube.com itself.
        var sent = cookies.Where(cookie => cookie.Domain.TrimStart('.') is var domain && (domain == MusicHost || MusicHost.EndsWith("." + domain))).ToList();
        if (!sent.Any(cookie => cookie.Name is "SAPISID" or "__Secure-3PAPISID")) return;
        if (YouTubeHomes.Contains(host))
        {
            // Google may end the sign-in on www.youtube.com: the session is there, music.youtube.com reads it.
            if (sentToMusic) return;
            sentToMusic = true;
            view.Navigate(new("https://music.youtube.com"));
            return;
        }
        if (host != MusicHost || await view.Value(ReadConfig) is not { } config || finished) return;
        var header = string.Join("; ", sent.Select(cookie => $"{cookie.Name}={cookie.Value}"));
        string? Read(string key) => config[key]?.ToString() is { Length: > 0 } value ? value : null;
        Finish(() => Shell.Model.ConnectYouTube(header, Read("v"), Read("d")));
    }

    private void InspectSoundCloud(IReadOnlyList<Cookie> cookies)
    {
        string? Read(string name) => cookies.FirstOrDefault(cookie => cookie.Domain.EndsWith("soundcloud.com") && cookie.Name == name && cookie.Value.Length > 0)?.Value;
        if (Read("oauth_token") is not { } token) return;
        var refresh = Read("oauth_refresh_token");
        // Both come from one answer: the refresh cookie is waited for a moment once the access token is there.
        tokenSeen ??= DateTime.Now;
        if (refresh is null && DateTime.Now - tokenSeen < TimeSpan.FromSeconds(3)) return;
        Finish(() => Shell.Model.ConnectSoundCloud(token, refresh));
    }

    private async void Finish(Func<Task> connect)
    {
        finished = true;
        timer.Stop();
        connecting.Value = true;
        error.Value = null;
        try
        {
            await connect();
            Close();
        }
        catch (Exception problem)
        {
            error.Value = "The account could not be opened: " + problem.Message;
            connecting.Value = false;
        }
    }
}
