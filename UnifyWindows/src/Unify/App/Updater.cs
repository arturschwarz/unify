using System.Diagnostics;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Avalonia.Threading;

namespace Unify;

/// A release of Unify on GitHub: its version, its notes and the zip to install it from.
public sealed record UnifyRelease(string Version, string Notes, string Package, string PackageName)
{
    /// The zip's SHA-256, as the release notes give it.
    public string? Sha256 { get; init; }
}

/// What the header's update button shows; null while Unify is up to date, or nothing is known yet.
public abstract record UpdateState(UnifyRelease Release)
{
    public sealed record Available(UnifyRelease Release) : UpdateState(Release);
    public sealed record Downloading(UnifyRelease Release) : UpdateState(Release);
    /// Downloaded and checked: the new app waits in [Folder] for a restart.
    public sealed record Ready(UnifyRelease Release, string Folder) : UpdateState(Release);
    public sealed record Failed(UnifyRelease Release, string Message) : UpdateState(Release);
}

/// Finding, downloading and installing new versions of Unify from its GitHub releases, and the changelog
/// shown once after an update. Nothing is installed that is not the release's own zip: its SHA-256 as the
/// notes give it. Unlike the Mac's, the Windows app is not signed, so there is no signature to check.
public sealed class Updater
{
    public static readonly Updater Shared = new();
    public const string Repository = "arturschwarz/unify";
    private const string LastLaunchedKey = "update.lastLaunchedVersion";
    /// The release downloaded and not installed yet, so that it is still ready after a restart.
    private const string ReadyKey = "update.ready";
    private static readonly TimeSpan CheckInterval = TimeSpan.FromHours(6);
    private static string NotesKey(string version) => "update.notes." + version;

    private readonly State<UpdateState?> state = new(null);
    private readonly State<double> fraction = new(0);
    private readonly State<(string Version, string Notes)?> changelog = new(null);

    public UpdateState? State { get => state.Value; internal set => state.Value = value; }
    /// How much of the update is downloaded, from 0 to 1.
    public double Fraction { get => fraction.Value; internal set => fraction.Value = value; }
    /// The newest version's "What's new", shown once after an update.
    public (string Version, string Notes)? Changelog { get => changelog.Value; internal set => changelog.Value = value; }

    private bool started;
    /// A check under way: another is not started beside it.
    private bool checking;
    /// The version last downloaded without being asked for, and when it was tried.
    private (string Version, DateTime At)? tried;
    /// The latest release as GitHub last gave it, with its ETag. Asked again with it, an unchanged release
    /// answers 304, which GitHub does not count against the hourly limit for requests without an account; so
    /// asking at every song start costs nothing while there is no new release.
    private (JsonObject Json, string Tag)? latest;
    /// Clearing away what earlier updates left; a download waits for it.
    private Task tidying = Task.CompletedTask;

    public static string CurrentVersion { get; } = Assembly.GetExecutingAssembly().GetName().Version?.ToString(3) ?? "0";
    private static string UserAgent => "Unify/" + CurrentVersion;
    private static string Updates => AppFiles.CacheFolder("Updates");

    /// Shows the changelog if this launch is the first of a newer version and the update that waits from an
    /// earlier one, then checks for updates now and every few hours.
    public void Start()
    {
        // The releases are for Windows: a development run elsewhere has nothing to update to.
        if (started || AppFiles.Testing || !OperatingSystem.IsWindows()) return;
        started = true;
        _ = ShowChangelogIfUpdated();
        _ = KeepChecking();
    }

    private async Task KeepChecking()
    {
        checking = true;
        try { await Restore(); }
        catch (Exception error) { Log.Note("update kept: " + error.Message); }
        finally { checking = false; }
        while (true)
        {
            await Check();
            await Task.Delay(CheckInterval);
        }
    }

    /// An update downloaded before Unify was quit is ready again, without asking GitHub. What else is left of
    /// downloads is cleared away.
    private async Task Restore()
    {
        var (release, folder) = (Settings.Shared.Get<UnifyRelease>(ReadyKey), Updates);
        if (release is not null && await Task.Run(() => KeptApp(release, folder, CurrentVersion)) is { } app)
        {
            State = new UpdateState.Ready(release, app);
            return;
        }
        if (release is not null) Settings.Shared.Set<UnifyRelease>(ReadyKey, null);
        tidying = Task.Run(() => Tidy(folder));
    }

    /// The folder of [release]'s app as `Prepare` left it in the updates' [folder], if it is newer than
    /// [current] and all of its files are still there.
    internal static string? KeptApp(UnifyRelease release, string folder, string current)
    {
        if (!UpdateRules.IsNewer(release.Version, current)) return null;
        var app = Unpacked(Path.Combine(folder, release.Version));
        try { UpdateRules.CheckApp(app, release.Version); } catch (Failure) { return null; }
        return UpdateInstaller.IsWhole(app) ? app : null;
    }

    private static string Unpacked(string folder) => Path.Combine(folder, "app", "Unify");

    /// Removes old downloads. The copy that installed this version may be about to end, and its files with it.
    private static async Task Tidy(string folder)
    {
        for (var attempt = 0; attempt < 10; attempt++)
        {
            try { Directory.Delete(folder, true); return; }
            catch (DirectoryNotFoundException) { return; }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { await Task.Delay(1000); }
        }
    }

    // Checking

    /// Asks GitHub for the latest release. A newer one shows the update button, also in place of an older one
    /// that waits for a restart; a check that fails (offline, GitHub's limit) changes nothing.
    public async Task Check()
    {
        await AskForRelease();
        // By itself, if that is chosen in Settings.
        if (!Settings.Shared.Get(Preferences.DownloadsUpdates, false) || state.Peek is not UpdateState.Available { Release: var release } || !UpdateRules.TriesByItself(release.Version, tried, DateTime.UtcNow)) return;
        tried = (release.Version, DateTime.UtcNow);
        Download(byItself: true);
    }

    private async Task AskForRelease()
    {
        if (checking || state.Peek is UpdateState.Downloading) return;
        checking = true;
        try
        {
            if (await LatestRelease() is not { } json || UpdateRules.Release(json) is not { } release || !UpdateRules.IsNewer(release.Version, CurrentVersion)) return;
            // A download may have been started meanwhile.
            if (state.Peek is UpdateState.Downloading) return;
            if (state.Peek is UpdateState.Ready ready && !UpdateRules.IsNewer(release.Version, ready.Release.Version)) return;
            if (state.Peek is UpdateState.Failed failed && failed.Release == release) return;
            State = new UpdateState.Available(release);
        }
        catch (Exception error) { Log.Note("update check: " + error.Message); }
        finally { checking = false; }
    }

    /// Checks once, without waiting for it: when a song starts, or Home is refreshed.
    public void CheckSoon() { if (started) _ = Check(); }

    /// The latest release, from GitHub or, when it answers that nothing changed, as last read.
    private async Task<JsonObject?> LatestRelease()
    {
        try
        {
            var (json, tag) = await GitHub("releases/latest", latest?.Tag);
            if (tag is not null) latest = (json, tag);
            return json;
        }
        catch (HttpFailure failure) when (failure.Status == 304) { return latest?.Json; }
        catch (HttpFailure) { return null; }
    }

    /// With [tag], an unchanged answer throws `HttpFailure` with status 304.
    internal static async Task<(JsonObject Json, string? Tag)> GitHub(string path, string? tag = null)
    {
        var call = new HttpCall($"https://api.github.com/repos/{Repository}/{path}", headers: new Dictionary<string, string>
        {
            ["Accept"] = "application/vnd.github+json", ["User-Agent"] = UserAgent, ["X-GitHub-Api-Version"] = "2022-11-28",
        });
        if (tag is not null) call.Headers["If-None-Match"] = tag;
        var answer = await Http.Data(call, "Update check");
        return (JsonReading.ParseObject(answer.Data), answer.Header("ETag"));
    }

    // Downloading

    /// Downloads the release's zip, checks it, and unpacks the app in it, ready for a restart. A download that
    /// Unify started [byItself] fails quietly: the update is offered as before.
    public async void Download(bool byItself = false)
    {
        if (state.Peek is not (UpdateState.Available or UpdateState.Failed)) return;
        var release = state.Peek.Release;
        Fraction = 0;
        State = new UpdateState.Downloading(release);
        try
        {
            Settings.Shared.Set<UnifyRelease>(ReadyKey, null);
            await tidying;
            // An older version that was downloaded and never installed.
            var updates = Updates;
            await Task.Run(() => Tidy(updates));
            var folder = Path.Combine(updates, release.Version);
            var app = await Task.Run(() => Prepare(release, folder, share => Dispatcher.UIThread.Post(() => Fraction = share)));
            // Kept for the changelog after the restart, so it need not be asked for again.
            Settings.Shared.Set(NotesKey(release.Version), release.Notes);
            Settings.Shared.Set(ReadyKey, release);
            State = new UpdateState.Ready(release, app);
        }
        catch (Exception error)
        {
            Log.Note("update download: " + error.Message);
            State = byItself ? new UpdateState.Available(release) : new UpdateState.Failed(release, error.Message);
        }
    }

    /// Downloads [release]'s zip into [folder], checks it against the SHA-256 of the notes, and unpacks the
    /// app in it, checked to be Unify at that version. Returns the app's folder.
    internal static async Task<string> Prepare(UnifyRelease release, string folder, Action<double> report)
    {
        if (release.Sha256 is not { } expected) throw new Failure("The release does not say how to check its download.");
        if (Directory.Exists(folder)) Directory.Delete(folder, true);
        Directory.CreateDirectory(folder);
        var package = Path.Combine(folder, "Unify.zip");
        var digest = await Fetch(release.Package, package, report);
        // The zip the release names, and no other.
        if (!digest.Equals(expected, StringComparison.OrdinalIgnoreCase))
        {
            AppFiles.TryDelete(package);
            throw new Failure("The download is not the release's own.");
        }
        var app = Unpacked(folder);
        await ZipFile.ExtractToDirectoryAsync(package, Path.GetDirectoryName(app)!);
        AppFiles.TryDelete(package);
        UpdateRules.CheckApp(app, release.Version);
        return app;
    }

    /// Reads [url] into [file], telling [report] each percent, and gives its SHA-256. With a client of its own:
    /// GitHub hands downloads on to another host, which `Http` does not follow.
    private static async Task<string> Fetch(string url, string file, Action<double> report)
    {
        try
        {
            using var client = new HttpClient(new SocketsHttpHandler { UseCookies = false, ConnectTimeout = TimeSpan.FromSeconds(15) }) { Timeout = Timeout.InfiniteTimeSpan };
            client.DefaultRequestHeaders.TryAddWithoutValidation("User-Agent", UserAgent);
            // However long the whole takes, no minute may pass without anything arriving.
            using var stalled = new CancellationTokenSource(TimeSpan.FromMinutes(1));
            using var response = await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, stalled.Token);
            if ((int)response.StatusCode != 200) throw new Failure("GitHub did not give the update.");
            var total = response.Content.Headers.ContentLength ?? 0;
            await using var source = await response.Content.ReadAsStreamAsync(stalled.Token);
            await using var target = File.Create(file);
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            var buffer = new byte[128 * 1024];
            long done = 0, percent = 0;
            while (await source.ReadAsync(buffer, stalled.Token) is var count and > 0)
            {
                stalled.CancelAfter(TimeSpan.FromMinutes(1));
                hash.AppendData(buffer, 0, count);
                await target.WriteAsync(buffer.AsMemory(0, count));
                done += count;
                if (total <= 0 || done * 100 / total == percent) continue;
                percent = done * 100 / total;
                report(percent / 100.0);
            }
            return Convert.ToHexStringLower(hash.GetHashAndReset());
        }
        catch (Exception error) when (error is HttpRequestException or OperationCanceledException or HttpIOException)
        {
            throw new Failure("The connection was lost during the download.");
        }
    }

    // Installing

    /// Quits, and has the new app put itself where this one is and open again; or in the user's own programs,
    /// where this one may not be changed without an administrator.
    public void InstallAndRelaunch()
    {
        if (state.Peek is not UpdateState.Ready ready) return;
        var current = Path.TrimEndingDirectorySeparator(AppContext.BaseDirectory);
        if (UpdateInstaller.Target(current, UpdateInstaller.Home) is not { } target)
        {
            State = new UpdateState.Failed(ready.Release, $"Unify cannot replace itself in {current}. Download the update from GitHub and put it in place.");
            return;
        }
        try { using var _ = Process.Start(UpdateInstaller.Command(ready.Folder, Environment.ProcessId, target, current)); }
        catch (Exception error)
        {
            State = new UpdateState.Failed(ready.Release, "The update could not start: " + error.Message);
            return;
        }
        App.Quit();
    }

    // Changelog

    /// After an update, the new version's "What's new", once: from the notes kept at the download, or from
    /// GitHub when Unify was updated by hand.
    private async Task ShowChangelogIfUpdated()
    {
        try
        {
            var settings = Settings.Shared;
            var last = settings.Get<string>(LastLaunchedKey);
            settings.Set(LastLaunchedKey, CurrentVersion);
            if (last is null || !UpdateRules.IsNewer(CurrentVersion, last)) return;
            var notes = settings.Get<string>(NotesKey(CurrentVersion));
            settings.Set<string>(NotesKey(CurrentVersion), null);
            notes ??= (await GitHub("releases/tags/v" + CurrentVersion)).Json.Str("body");
            if (notes is not null && UpdateRules.WhatsNew(notes, CurrentVersion) is { } news) Changelog = (CurrentVersion, news);
        }
        catch (Exception error) { Log.Note("changelog: " + error.Message); }
    }

    public void DismissChangelog() => Changelog = null;
}

/// Putting a downloaded version in place of the one installed. Windows keeps a running program's files, so
/// the new copy does it, from where it was unpacked, once the old one has ended:
/// `Unify.exe --install <process> <folder>`. Versions out there call it so: the arguments must stay. One more may
/// follow: the folder of the old version, where that is another, to open should the new one not get in place.
///
/// A folder such as C:\Program Files may only be changed by an administrator. The new version then goes to
/// `Home`, which is the user's own, and the old one, left where it is, opens it from then on: shortcuts stay good.
public static class UpdateInstaller
{
    public const string Argument = "--install";
    private const string Program = "Unify.exe";
    /// The names of the files Unify came with, one a line, written by scripts/publish.sh.
    internal const string FileList = "files.txt";

    /// Where Windows keeps the programs of one user, which needs no administrator.
    internal static string Home => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Unify");

    /// Where an update of the app in [current] goes: there, or to [home] if it may not be changed. Null if neither may.
    internal static string? Target(string current, string home)
    {
        if (CanWrite(current)) return current;
        try { Directory.CreateDirectory(home); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
        return CanWrite(home) ? home : null;
    }

    /// The program in [home], when an update of the app in [current], which is at [version], went there. An app
    /// that may change its own folder is updated in it; so one run as administrator opens nothing of the user's.
    internal static string? Moved(string current, string home, string version)
    {
        var program = Path.Combine(home, Program);
        if (IsSame(current, home) || !File.Exists(program) || !IsWhole(home) || CanWrite(current)) return null;
        try { return AssemblyName.GetAssemblyName(Path.Combine(home, "Unify.dll")).Version?.ToString(3) is { } there && UpdateRules.IsNewer(there, version) ? program : null; }
        catch (Exception error) when (error is IOException or BadImageFormatException or UnauthorizedAccessException) { return null; }
    }

    private static bool IsSame(string a, string b) =>
        string.Equals(Path.TrimEndingDirectorySeparator(Path.GetFullPath(a)), Path.TrimEndingDirectorySeparator(Path.GetFullPath(b)), StringComparison.OrdinalIgnoreCase);

    /// Opens the newer version in `Home` in place of this one, if an update went there.
    internal static bool HandsOver(string[] args)
    {
        if (!OperatingSystem.IsWindows()) return false;
        try
        {
            if (Moved(AppContext.BaseDirectory, Home, Updater.CurrentVersion) is not { } program) return false;
            using var _ = Process.Start(new ProcessStartInfo(program, args) { UseShellExecute = false, WorkingDirectory = Home });
            return true;
        }
        catch (Exception error) { Log.Note("update: the newer version did not open: " + error.Message); return false; }
    }

    internal static ProcessStartInfo Command(string package, int process, string target, string current) =>
        // Not in the folder to be replaced, nor in the one unpacked, which is deleted later.
        new(Path.Combine(package, Program), IsSame(target, current) ? [Argument, process.ToString(), target] : [Argument, process.ToString(), target, current])
        { UseShellExecute = false, WorkingDirectory = AppFiles.Root };

    /// Does what the arguments ask, if they ask for an installation at all.
    internal static bool Handles(string[] args)
    {
        if (args is not [Argument, var process, var target, .. var rest] || rest.Length > 1 || !int.TryParse(process, out var id)) return false;
        Install(Path.TrimEndingDirectorySeparator(AppContext.BaseDirectory), id, target, file =>
            Process.Start(new ProcessStartInfo(file) { UseShellExecute = false, WorkingDirectory = Path.GetDirectoryName(file) })?.Dispose(), rest.FirstOrDefault());
        return true;
    }

    /// Waits for [process] to end, puts the files of [package] in [target], the old ones back if that fails,
    /// and opens with [open] what is there, or the version in [current] if nothing is.
    internal static void Install(string package, int process, string target, Action<string> open, string? current = null)
    {
        if (!Ended(process, TimeSpan.FromMinutes(1))) { Log.Note("update: Unify did not quit"); return; }
        try { Swap(package, target); }
        catch (Exception error) { Log.Note("update: " + error.Message); }
        try { open(Path.Combine(current is null || File.Exists(Path.Combine(target, Program)) ? target : current, Program)); }
        catch (Exception error) { Log.Note("update: Unify did not open: " + error.Message); }
    }

    private static bool Ended(int id, TimeSpan patience)
    {
        try
        {
            using var process = Process.GetProcessById(id);
            using var self = Process.GetCurrentProcess();
            // The number may be another program's by now.
            return process.ProcessName != self.ProcessName || process.WaitForExit(patience);
        }
        catch (ArgumentException) { return true; }
        catch (InvalidOperationException) { return true; }
    }

    /// Replaces the files Unify came with, and only those: whatever else is in [target] is the user's.
    internal static void Swap(string package, string target)
    {
        var fresh = Directory.EnumerateFiles(package, "*", SearchOption.AllDirectories).Select(file => Path.GetRelativePath(package, file)).ToList();
        if (fresh.Count == 0) throw new Failure("The update is empty.");
        var old = Listed(target).Concat(fresh).Distinct(StringComparer.OrdinalIgnoreCase).Where(name => File.Exists(Path.Combine(target, name))).ToList();
        // In the same folder, so that moving is only renaming.
        var aside = Path.Combine(target, ".previous-" + Guid.NewGuid().ToString("N")[..8]);
        List<string> moved = [], made = [];
        try
        {
            foreach (var name in old)
            {
                var place = Path.Combine(aside, name);
                Directory.CreateDirectory(Path.GetDirectoryName(place)!);
                Patiently(() => File.Move(Path.Combine(target, name), place));
                moved.Add(name);
            }
            foreach (var name in fresh)
            {
                var place = Path.Combine(target, name);
                Directory.CreateDirectory(Path.GetDirectoryName(place)!);
                made.Add(name);
                File.Copy(Path.Combine(package, name), place, true);
            }
        }
        catch
        {
            foreach (var name in made) AppFiles.TryDelete(Path.Combine(target, name));
            var lost = false;
            foreach (var name in moved)
            {
                try { Patiently(() => File.Move(Path.Combine(aside, name), Path.Combine(target, name), true)); }
                catch (Exception error) { lost = true; Log.Note($"update: {name} was not put back: {error.Message}"); }
            }
            if (!lost) Remove(aside);
            throw;
        }
        Remove(aside);
    }

    /// The files the version in [target] came with. Names that lead out of it are not believed.
    private static IEnumerable<string> Listed(string target)
    {
        string[] names;
        try { names = File.ReadAllLines(Path.Combine(target, FileList)); } catch { return []; }
        var root = Path.GetFullPath(target) + Path.DirectorySeparatorChar;
        return names.Where(name => name.Length > 0).Select(name => Path.GetFullPath(Path.Combine(target, name)))
            .Where(file => file.StartsWith(root, StringComparison.OrdinalIgnoreCase)).Select(file => Path.GetRelativePath(target, file));
    }

    /// Whether every file that the version in [folder] came with is there.
    internal static bool IsWhole(string folder) => Listed(folder).ToList() is { Count: > 0 } names && names.All(name => File.Exists(Path.Combine(folder, name)));

    /// Tries for a few seconds: a virus scanner or the old process's last moments may hold a file.
    private static void Patiently(Action act)
    {
        for (var attempt = 0; ; attempt++)
        {
            try { act(); return; }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException && error is not (FileNotFoundException or DirectoryNotFoundException) && attempt < 20) { Thread.Sleep(250); }
        }
    }

    private static void Remove(string folder)
    {
        try { if (Directory.Exists(folder)) Directory.Delete(folder, true); }
        catch (Exception error) { Log.Note("update: the previous version was not cleared away: " + error.Message); }
    }

    internal static bool CanWrite(string folder)
    {
        var probe = Path.Combine(folder, ".unify-" + Guid.NewGuid().ToString("N")[..8]);
        try { File.WriteAllText(probe, ""); File.Delete(probe); return true; }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return false; }
    }
}

/// The rules of updating, apart from the network.
public static class UpdateRules
{
    /// Whether [version] is downloaded without being asked for: at once, and after a failure an hour later at the
    /// earliest, as a check may come with every song.
    public static bool TriesByItself(string version, (string Version, DateTime At)? last, DateTime now) =>
        last is not { } before || before.Version != version || now - before.At >= TimeSpan.FromHours(1);

    /// Whether version [a] comes after [b], number by number ("1.10.0" after "1.9.2").
    public static bool IsNewer(string a, string b)
    {
        var (first, second) = (Numbers(a), Numbers(b));
        for (var at = 0; at < Math.Max(first.Length, second.Length); at++)
        {
            var (x, y) = (first.ElementAtOrDefault(at), second.ElementAtOrDefault(at));
            if (x != y) return x > y;
        }
        return false;
    }

    private static int[] Numbers(string version) =>
        version.Trim('v', 'V', ' ').Split('.').Select(part => int.TryParse(string.Concat(part.TakeWhile(char.IsAsciiDigit)), out var number) ? number : 0).ToArray();

    /// A published release with a zip for Windows, from GitHub's answer; null for a draft or a pre-release.
    public static UnifyRelease? Release(JsonObject json)
    {
        if (json.Bool("draft") == true || json.Bool("prerelease") == true || json.Str("tag_name") is not { } tag) return null;
        var version = tag.StartsWith('v') ? tag[1..] : tag;
        var name = $"Unify-{version}-windows.zip";
        if (json.Objs("assets").FirstOrDefault(asset => asset.Str("name") == name)?.Str("browser_download_url") is not { } url || !url.StartsWith("https://")) return null;
        var notes = json.Str("body") ?? "";
        return new(version, notes, url, name) { Sha256 = Sha256(notes, name) };
    }

    /// The SHA-256 the notes give for [name]: "SHA-256 of `Unify-3.0.0-windows.zip`: `…`".
    public static string? Sha256(string notes, string name)
    {
        var match = Regex.Match(notes, "SHA-256 of `" + Regex.Escape(name) + "`: `([0-9a-fA-F]{64})`");
        return match.Success ? match.Groups[1].Value.ToLowerInvariant() : null;
    }

    /// The notes' "What's new in [version]" section, without its heading.
    public static string? WhatsNew(string notes, string version)
    {
        var lines = notes.ReplaceLineEndings("\n").Split('\n');
        var start = Array.FindIndex(lines, line => line.StartsWith('#') && line.Replace('’', '\'').TrimEnd().EndsWith("what's new in " + version, StringComparison.OrdinalIgnoreCase));
        if (start < 0) return null;
        var section = string.Join("\n", lines.Skip(start + 1).TakeWhile(line => !line.StartsWith('#') && !line.StartsWith("---"))).Trim();
        return section.Length == 0 ? null : section;
    }

    /// Checks that [folder] holds Unify at [version].
    public static void CheckApp(string folder, string version)
    {
        AssemblyName? found = null;
        try { if (File.Exists(Path.Combine(folder, "Unify.exe"))) found = AssemblyName.GetAssemblyName(Path.Combine(folder, "Unify.dll")); }
        catch (Exception error) when (error is IOException or BadImageFormatException) { }
        if (found?.Name != "Unify" || found.Version?.ToString(3) != version) throw new Failure($"The download is not Unify {version}.");
    }
}
