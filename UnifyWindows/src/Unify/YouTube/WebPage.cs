using System.Text.Json;
using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Platform;
using Avalonia.Threading;

namespace Unify;

/// Scripts in a web view, the same on every engine: a script's answer comes back as JSON.
public static class WebScripts
{
    /// Runs the expression [script] in the page and gives its value; null when the page has none to give.
    public static async Task<JsonNode?> Value(this NativeWebView view, string script)
    {
        var answer = await view.InvokeScript($"JSON.stringify([{script}])");
        if (string.IsNullOrEmpty(answer)) return null;
        // An engine may hand the text on as JSON of its own.
        if (answer.StartsWith('"')) answer = JsonSerializer.Deserialize<string>(answer);
        return answer is null or "null" or "undefined" ? null : (JsonNode.Parse(answer) as JsonArray)?[0]?.DeepClone();
    }

    /// Runs [body] as an async function in the page and waits for its answer, up to 20 seconds: a page whose
    /// process died would otherwise never give one.
    public static async Task<JsonNode?> Call(this NativeWebView view, string body)
    {
        var key = "unify" + Guid.NewGuid().ToString("N");
        await view.InvokeScript($$"""
            window.{{key}} = 0;
            (async () => { {{body}} })().then(value => { window.{{key}} = { value: value === undefined ? null : value }; },
                error => { window.{{key}} = { error: String(error && error.message || error) }; });
            0;
            """).WaitAsync(TimeSpan.FromSeconds(20));
        var clock = System.Diagnostics.Stopwatch.StartNew();
        while (clock.Elapsed < TimeSpan.FromSeconds(20))
        {
            if (await view.Value($"window.{key}").WaitAsync(TimeSpan.FromSeconds(20)) is JsonObject answer)
            {
                await view.InvokeScript($"delete window.{key}; 0;");
                return answer["error"] is { } error ? throw new PoTokenFailure(error.ToString()) : answer["value"]?.DeepClone();
            }
            await Task.Delay(40);
        }
        throw new PoTokenFailure("The token page did not answer.");
    }
}

/// A web page nobody sees, for what only a browser can do. It keeps nothing on disk that outlives it.
public sealed class HiddenWebPage : IDisposable
{
    private readonly Window window;
    public NativeWebView View { get; }

    private HiddenWebPage()
    {
        View = new NativeWebView();
        View.EnvironmentRequested += (_, args) => WebProfiles.Private(args, "tokens");
        window = new Window
        {
            Width = 1280, Height = 800, Content = View, ShowInTaskbar = false, ShowActivated = false, WindowDecorations = WindowDecorations.None,
            CanResize = false, WindowStartupLocation = WindowStartupLocation.Manual, Position = new PixelPoint(-30_000, -30_000), Title = "Unify",
        };
    }

    /// A page with its engine running, before it has loaded anything.
    public static async Task<HiddenWebPage> Open()
    {
        Dispatcher.UIThread.VerifyAccess();
        var page = new HiddenWebPage();
        var created = new TaskCompletionSource();
        page.View.AdapterCreated += (_, _) => created.TrySetResult();
        page.window.Show();
        page.window.Position = new PixelPoint(-30_000, -30_000);
        try { await created.Task.WaitAsync(TimeSpan.FromSeconds(20)); }
        catch (TimeoutException)
        {
            page.Dispose();
            throw new PoTokenFailure("Windows’ web view did not start. Unify needs the Microsoft Edge WebView2 Runtime.");
        }
        return page;
    }

    public void Dispose() => window.Close();
}

/// Where web views keep their data.
public static class WebProfiles
{
    /// A profile that is gone when its view closes. [name] keeps the views of different uses apart.
    public static void Private(WebViewEnvironmentRequestedEventArgs args, string name)
    {
        switch (args)
        {
            case WindowsWebView2EnvironmentRequestedEventArgs windows:
                windows.UserDataFolder = Path.Combine(AppFiles.CacheFolder("WebView"), name);
                windows.IsInPrivateModeEnabled = true;
                break;
            case AppleWKWebViewEnvironmentRequestedEventArgs apple:
                apple.NonPersistentDataStore = true;
                break;
        }
    }

    /// The identity a view shows to websites. Google refuses sign-in in views that say they are one, so
    /// it is the engine's own browser; null where the engine's own identity is that already (Edge).
    public static string? Agent => OperatingSystem.IsMacOS()
        ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15" : null;
}
