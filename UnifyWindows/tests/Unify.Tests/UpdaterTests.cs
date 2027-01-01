using System.Diagnostics;
using System.IO.Compression;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace Unify.Tests;

/// Updating Unify from its GitHub releases: the rules, with GitHub's answers as doubles, the download from a
/// server of the test's own, the swap on folders standing in for the app, and one live run that downloads the
/// latest release and checks it as an update would, without installing anything.
public class UpdaterTests : FolderTest
{
    [Fact]
    public void AFailedDownloadIsNotTriedByItselfWithEverySong()
    {
        var now = DateTime.UtcNow;
        Assert.True(UpdateRules.TriesByItself("1.3.0", null, now));
        Assert.False(UpdateRules.TriesByItself("1.3.0", ("1.3.0", now.AddMinutes(-1)), now));
        Assert.True(UpdateRules.TriesByItself("1.3.0", ("1.3.0", now.AddHours(-1)), now));
        Assert.True(UpdateRules.TriesByItself("1.4.0", ("1.3.0", now), now));
    }

    private const string Sum = "4C7481216EE599A24804F8F7A33BB63AE7001A8BCB432A3EFA4A6CE4E354B849";
    private const string Notes = $"""
        **All your music.**

        ### What's new in 3.1.0

        - **Likes.** A heart on every song.
        - **Search.** Faster, see [the page](https://example.org).

        ### What's new in 3.0.0

        - Older.

        SHA-256 of `Unify-3.1.0.dmg`: `0000000000000000000000000000000000000000000000000000000000000000`
        SHA-256 of `Unify-3.1.0-windows.zip`: `{Sum}`

        ---

        Unify is free software.
        """;

    private static JsonObject Answer(bool draft = false, bool prerelease = false, params string[] assets) => Make.Json(new
    {
        tag_name = "v3.1.0", draft, prerelease, body = Notes,
        assets = assets.Select(name => new { name, browser_download_url = "https://github.com/arturschwarz/unify/releases/download/v3.1.0/" + name }),
    });

    [Theory]
    [InlineData("1.3.0", "1.2.0", true)]
    [InlineData("1.10.0", "1.9.2", true)]
    [InlineData("2.0", "1.99.99", true)]
    [InlineData("v1.2.1", "1.2", true)]
    [InlineData("1.2.0", "1.2.0", false)]
    [InlineData("1.2", "1.2.0", false)]
    [InlineData("1.1.3", "1.2.0", false)]
    public void VersionsCompareNumberByNumber(string a, string b, bool newer) => Assert.Equal(newer, UpdateRules.IsNewer(a, b));

    [Fact]
    public void AReleaseHasItsWindowsZipAndChecksum()
    {
        var release = UpdateRules.Release(Answer(assets: ["Unify-3.1.0.apk", "Unify-3.1.0.dmg", "Unify-3.1.0-windows.zip"]))!;
        Assert.Equal(("3.1.0", "Unify-3.1.0-windows.zip"), (release.Version, release.PackageName));
        Assert.Equal("https://github.com/arturschwarz/unify/releases/download/v3.1.0/Unify-3.1.0-windows.zip", release.Package);
        Assert.Equal(Sum.ToLowerInvariant(), release.Sha256);
    }

    [Fact]
    public void DraftsPrereleasesAndReleasesForOthersAreNoUpdate()
    {
        const string zip = "Unify-3.1.0-windows.zip";
        Assert.Null(UpdateRules.Release(Answer(draft: true, assets: zip)));
        Assert.Null(UpdateRules.Release(Answer(prerelease: true, assets: zip)));
        Assert.Null(UpdateRules.Release(Answer(assets: ["Unify-3.1.0.dmg", "Unify-3.1.0.apk", "Source.zip"])));
    }

    [Fact]
    public void TheChangelogIsOnlyWhatIsNewInThatVersion()
    {
        var news = UpdateRules.WhatsNew(Notes, "3.1.0")!;
        Assert.StartsWith("- **Likes.**", news);
        Assert.DoesNotContain("Older", news);
        Assert.Equal("- Older.", UpdateRules.WhatsNew(Notes, "3.0.0")!.Split('\n')[0]);
        Assert.Null(UpdateRules.WhatsNew(Notes, "3.0"));
        Assert.Equal("- Curly.", UpdateRules.WhatsNew("### What’s new in 2.0\r\n\r\n- Curly.\r\n", "2.0"));
        var blocks = ChangelogView.Blocks(news + "\nPlain line.");
        Assert.Equal([true, true, false], blocks.Select(block => block.Bullet));
        Assert.Equal([("Likes.", true), (" A heart on every song.", false)], blocks[0].Parts);
        Assert.Equal(" Faster, see the page.", blocks[1].Parts[1].Text);
    }

    // The download

    /// A zip as scripts/publish.sh makes it, with the app's own assembly standing for the new one.
    private byte[] Package()
    {
        var app = Directory.CreateDirectory(In("package", "Unify")).FullName;
        File.Copy(typeof(App).Assembly.Location, Path.Combine(app, "Unify.dll"), true);
        File.WriteAllText(Path.Combine(app, "Unify.exe"), "exe");
        ZipFile.CreateFromDirectory(In("package"), In("package.zip"));
        return File.ReadAllBytes(In("package.zip"));
    }

    private static async Task<T> Serving<T>(byte[] data, Func<string, Task<T>> body)
    {
        var probe = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
        probe.Start();
        var address = $"http://localhost:{((IPEndPoint)probe.LocalEndpoint).Port}/";
        probe.Stop();
        using var server = new HttpListener { Prefixes = { address } };
        server.Start();
        _ = Task.Run(async () =>
        {
            try
            {
                while (true)
                {
                    var context = await server.GetContextAsync();
                    // GitHub hands a download on to another address.
                    if (context.Request.Url!.AbsolutePath == "/zip") context.Response.Redirect(address + "file");
                    else { context.Response.ContentLength64 = data.Length; await context.Response.OutputStream.WriteAsync(data); }
                    context.Response.Close();
                }
            }
            catch { }
        });
        return await body(address + "zip");
    }

    [Fact]
    public async Task ADownloadIsCheckedAndUnpacked()
    {
        var zip = Package();
        await Serving(zip, async url =>
        {
            var release = new UnifyRelease(Updater.CurrentVersion, "", url, "Unify.zip") { Sha256 = Convert.ToHexString(SHA256.HashData(zip)) };
            var last = 0.0;
            var app = await Updater.Prepare(release, In("update"), share => last = share);
            Assert.Equal(1, last);
            Assert.True(File.Exists(Path.Combine(app, "Unify.exe")));

            var wrong = await Assert.ThrowsAsync<Failure>(() => Updater.Prepare(release with { Sha256 = Sum }, In("update"), _ => { }));
            Assert.Equal("The download is not the release's own.", wrong.Message);
            Assert.Empty(Directory.GetFileSystemEntries(In("update")));
            await Assert.ThrowsAsync<Failure>(() => Updater.Prepare(release with { Sha256 = null }, In("update"), _ => { }));
            var other = await Assert.ThrowsAsync<Failure>(() => Updater.Prepare(release with { Version = "99.0.0" }, In("update"), _ => { }));
            Assert.Equal("The download is not Unify 99.0.0.", other.Message);
            return true;
        });
    }

    [Fact]
    public void AnUpdateNotInstalledYetIsStillReadyAtTheNextLaunch()
    {
        var release = new UnifyRelease(Updater.CurrentVersion, Notes, "https://example.org/Unify.zip", "Unify.zip") { Sha256 = Sum };
        var settings = new Settings(() => In("settings.json"));
        settings.Set("update.ready", release);
        settings.Flush();
        Assert.Equal(release, new Settings(() => In("settings.json")).Get<UnifyRelease>("update.ready"));

        Assert.Null(Updater.KeptApp(release, In("updates"), "0.0.1"));
        var app = Directory.CreateDirectory(In("updates", release.Version, "app", "Unify")).FullName;
        File.Copy(typeof(App).Assembly.Location, Path.Combine(app, "Unify.dll"));
        foreach (var (name, text) in new[] { ("Unify.exe", "exe"), ("codec.dll", "codec"), ("files.txt", "Unify.dll\nUnify.exe\ncodec.dll\nfiles.txt\n") }) File.WriteAllText(Path.Combine(app, name), text);
        Assert.Equal(app, Updater.KeptApp(release, In("updates"), "0.0.1"));
        // Installed by now, or no longer whole.
        Assert.Null(Updater.KeptApp(release, In("updates"), Updater.CurrentVersion));
        File.Delete(Path.Combine(app, "codec.dll"));
        Assert.Null(Updater.KeptApp(release, In("updates"), "0.0.1"));
    }

    // The swap

    private string Folders(string name, params (string File, string Text)[] files)
    {
        foreach (var (file, text) in files)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(In(name, file))!);
            File.WriteAllText(In(name, file), text);
        }
        return In(name);
    }

    private static string[] Files(string folder) =>
        Directory.EnumerateFileSystemEntries(folder, "*", SearchOption.AllDirectories).Where(File.Exists).Select(file => Path.GetRelativePath(folder, file).Replace('\\', '/')).Order(StringComparer.Ordinal).ToArray();

    [Fact]
    public void TheSwapReplacesUnifysFilesAndLeavesTheUsersAlone()
    {
        Folders("", ("outside.txt", "outside"));
        var target = Folders("app", ("Unify.exe", "old"), ("codec-1.dll", "old"), ("licenses/a.txt", "old"), ("mine.txt", "mine"), ("files.txt", "Unify.exe\ncodec-1.dll\nlicenses/a.txt\nfiles.txt\n../outside.txt\n"));
        var package = Folders("new", ("Unify.exe", "new"), ("codec-2.dll", "new"), ("licenses/a.txt", "new"), ("files.txt", "Unify.exe"));
        string? opened = null;
        using var ended = Process.Start(new ProcessStartInfo("dotnet", "--version") { RedirectStandardOutput = true })!;
        ended.WaitForExit();
        UpdateInstaller.Install(package, ended.Id, target, file => opened = file);
        Assert.Equal(Path.Combine(target, "Unify.exe"), opened);
        Assert.Equal(["Unify.exe", "codec-2.dll", "files.txt", "licenses/a.txt", "mine.txt"], Files(target));
        Assert.Equal(("new", "new", "mine"), (File.ReadAllText(In("app", "Unify.exe")), File.ReadAllText(In("app", "licenses/a.txt")), File.ReadAllText(In("app", "mine.txt"))));
        Assert.Equal("outside", File.ReadAllText(In("outside.txt")));
        Assert.Empty(Directory.GetDirectories(target, ".previous-*"));
    }

    [Fact]
    public void ASwapThatFailsPutsTheOldFilesBack()
    {
        var target = Folders("app", ("Unify.exe", "old"), ("a.dll", "old"));
        // A folder where the update has a file: that one cannot be copied.
        Directory.CreateDirectory(In("app", "z.dll"));
        var package = Folders("new", ("Unify.exe", "new"), ("a.dll", "new"), ("z.dll", "new"));
        Assert.ThrowsAny<Exception>(() => UpdateInstaller.Swap(package, target));
        Assert.Equal(["Unify.exe", "a.dll"], Files(target));
        Assert.All(["Unify.exe", "a.dll"], name => Assert.Equal("old", File.ReadAllText(In("app", name))));
        Assert.ThrowsAny<Exception>(() => UpdateInstaller.Swap(In("missing"), target));
        Assert.Equal("old", File.ReadAllText(In("app", "Unify.exe")));
    }

    [Fact]
    public void OnlyAnInstallationsArgumentsAreTaken()
    {
        Assert.False(UpdateInstaller.Handles([]));
        Assert.False(UpdateInstaller.Handles([LaunchAtLogin.Argument]));
        Assert.False(UpdateInstaller.Handles([UpdateInstaller.Argument, "x", "y"]));
        // As the versions out there call it, unless the app moves.
        Assert.Equal([UpdateInstaller.Argument, "12", "C:\\My Apps\\Unify"], UpdateInstaller.Command(In("new"), 12, "C:\\My Apps\\Unify", "C:\\My Apps\\Unify").ArgumentList);
        Assert.Equal([UpdateInstaller.Argument, "12", "C:\\Home", "C:\\Old"], UpdateInstaller.Command(In("new"), 12, "C:\\Home", "C:\\Old").ArgumentList);
    }

    [Fact]
    public void AProtectedFolderIsLeftAloneAndTheUpdateOpensFromTheUsersOwn()
    {
        // Another way to protect a folder would be needed on Windows, where these tests do not run.
        if (OperatingSystem.IsWindows()) return;
        var current = Folders("Program Files", ("Unify.exe", "old"));
        var home = In("Programs", "Unify");
        Assert.Equal(current, UpdateInstaller.Target(current, home));
        Assert.False(Directory.Exists(home));
        File.SetUnixFileMode(current, UnixFileMode.UserRead | UnixFileMode.UserExecute);
        try
        {
            Assert.Equal(home, UpdateInstaller.Target(current, home));
            Assert.Null(UpdateInstaller.Moved(current, home, "0.0.1"));

            using var ended = Process.Start(new ProcessStartInfo("dotnet", "--version") { RedirectStandardOutput = true })!;
            ended.WaitForExit();
            string? opened = null;
            // Nothing could be put in place: the old one opens again.
            UpdateInstaller.Install(In("missing"), ended.Id, home, file => opened = file, current);
            Assert.Equal(Path.Combine(current, "Unify.exe"), opened);

            var package = Folders("new", ("Unify.exe", "new"), ("files.txt", "Unify.exe\nUnify.dll\nfiles.txt\n"));
            File.Copy(typeof(App).Assembly.Location, Path.Combine(package, "Unify.dll"));
            UpdateInstaller.Install(package, ended.Id, home, file => opened = file, current);
            Assert.Equal(Path.Combine(home, "Unify.exe"), opened);
            Assert.Equal("old", File.ReadAllText(Path.Combine(current, "Unify.exe")));

            Assert.Equal(opened, UpdateInstaller.Moved(current, home, "0.0.1"));
            Assert.Null(UpdateInstaller.Moved(current, home, Updater.CurrentVersion));
            Assert.Null(UpdateInstaller.Moved(home, home, "0.0.1"));
            File.Delete(Path.Combine(home, "Unify.dll"));
            Assert.Null(UpdateInstaller.Moved(current, home, "0.0.1"));
        }
        finally { File.SetUnixFileMode(current, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute); }
        Assert.Null(UpdateInstaller.Moved(current, home, "0.0.1"));
    }

    [LiveFact]
    public async Task TheLatestReleaseDownloadsAndPassesItsChecks()
    {
        var release = UpdateRules.Release((await Updater.GitHub("releases/latest")).Json);
        Assert.NotNull(release?.Sha256);
        var app = await Updater.Prepare(release!, In("live", release!.Version), _ => { });
        Assert.Equal(app, Updater.KeptApp(release, In("live"), "0.0.1"));
    }

    [LiveFact]
    public async Task AnUnchangedReleaseIsNotSentAgain()
    {
        var (json, tag) = await Updater.GitHub("releases/latest");
        Assert.NotNull(json.Str("tag_name"));
        Assert.Equal(304, (await Assert.ThrowsAsync<HttpFailure>(() => Updater.GitHub("releases/latest", tag))).Status);
    }
}
