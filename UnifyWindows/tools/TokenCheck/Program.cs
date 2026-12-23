using Avalonia;
using Avalonia.Controls;
using Avalonia.Threading;
using Unify;

// Makes YouTube's proof-of-origin tokens in the hidden web page, without an account: what the unit tests
// cannot do, as they have no web view. Prints the tokens' lengths, never the tokens.

AppFiles.Testing = true;
var code = 1;
var app = AppBuilder.Configure<Application>().UsePlatformDetect();
app.SetupWithoutStarting();
var frame = new DispatcherFrame();
Dispatcher.UIThread.Post(async () =>
{
    try
    {
        var clock = System.Diagnostics.Stopwatch.StartNew();
        var pair = await PoTokens.Shared.Pair("dQw4w9WgXcQ", "CgtDZjBSbE5uZDJlQSij7bbFBg%3D%3D").WaitAsync(TimeSpan.FromSeconds(60));
        Console.WriteLine($"video token {pair.Video.Length} characters, session token {pair.Session.Length}, different: {pair.Video != pair.Session}, {clock.Elapsed.TotalSeconds:0.0} s");
        clock.Restart();
        pair = await PoTokens.Shared.Pair("djV11Xbc914", "CgtDZjBSbE5uZDJlQSij7bbFBg%3D%3D").WaitAsync(TimeSpan.FromSeconds(60));
        Console.WriteLine($"another video from the same page: {pair.Video.Length} characters, {clock.Elapsed.TotalSeconds:0.00} s");
        code = 0;
    }
    catch (Exception error) { Console.WriteLine("failed: " + error); }
    finally { frame.Continue = false; }
});
Dispatcher.UIThread.PushFrame(frame);
Environment.Exit(code);
