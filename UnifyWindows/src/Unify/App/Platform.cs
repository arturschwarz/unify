using System.Diagnostics;
using System.Runtime.InteropServices;
using Avalonia.Platform.Storage;
using Microsoft.Win32;

namespace Unify;

/// What Unify asks of Windows.
public static class Platform
{
    /// Shows files or folders in Explorer: one selected in its folder, several each in theirs.
    public static void Reveal(IEnumerable<string> paths)
    {
        foreach (var folder in paths.GroupBy(Path.GetDirectoryName).Take(5))
        {
            try
            {
                if (OperatingSystem.IsWindows()) Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{folder.First()}\"") { UseShellExecute = false });
                else if (OperatingSystem.IsMacOS()) Process.Start("open", ["-R", folder.First()]);
            }
            catch (Exception error) { Log.Note("Explorer did not open: " + error.Message); }
        }
    }

    // Choosing files

    private static IStorageProvider? Storage => Shell.Window?.StorageProvider;

    private static IReadOnlyList<string> Paths(IEnumerable<IStorageItem> items) => items.Select(item => item.TryGetLocalPath()).OfType<string>().ToList();

    public static async Task<IReadOnlyList<string>> ChooseFolders() =>
        Storage is { } storage ? Paths(await storage.OpenFolderPickerAsync(new() { Title = "Add Folders to Local Audio Files", AllowMultiple = true })) : [];

    public static async Task<IReadOnlyList<string>> ChooseAudio() => Storage is { } storage ? Paths(await storage.OpenFilePickerAsync(new()
    {
        Title = "Add Songs to Added Files", AllowMultiple = true,
        FileTypeFilter = [new("Audio Files") { Patterns = LocalFiles.AudioPatterns }, FilePickerFileTypes.All],
    })) : [];

    public static async void ImportPlaylists()
    {
        if (Storage is not { } storage) return;
        var files = Paths(await storage.OpenFilePickerAsync(new()
        {
            Title = "Import Playlist", AllowMultiple = true, FileTypeFilter = [new("CSV Files") { Patterns = ["*.csv", "*.txt"] }],
        }));
        if (files.Count > 0) Shell.Model.ImportPlaylists(files);
    }

    /// Saves a local playlist as a CSV file, where the user chooses, in the Android app's format.
    public static async void ExportPlaylist(string id)
    {
        if (Storage is not { } storage || Shell.Model.PlaylistCsvOf(id) is not { } csv) return;
        try
        {
            var file = await storage.SaveFilePickerAsync(new()
            {
                Title = $"Export “{csv.Name}”", SuggestedFileName = csv.FileName, DefaultExtension = "csv", FileTypeChoices = [new("CSV File") { Patterns = ["*.csv"] }],
            });
            if (file is null) return;
            await using var stream = await file.OpenWriteAsync();
            stream.SetLength(0);
            await stream.WriteAsync(System.Text.Encoding.UTF8.GetBytes(csv.Text));
        }
        catch (Exception error) { Shell.Model.Notice = new("Export Failed", error.Message); }
    }

    // Keeping the display on

    private static bool awake;

    /// Keeps the display on while a video is watched. Asked again as long as it should stay on.
    public static bool DisplayAwake
    {
        set
        {
            if (awake == value) return;
            awake = value;
            Ask();
        }
    }

    private static bool running;
    /// Keeps the PC from falling asleep, its screen aside, while the music plays on Sonos: nothing sounds here to keep it up.
    public static bool KeepsRunning
    {
        set
        {
            if (running == value) return;
            running = value;
            Ask();
        }
    }

    /// ES_CONTINUOUS, with ES_SYSTEM_REQUIRED and ES_DISPLAY_REQUIRED as needed.
    private static void Ask()
    {
        if (OperatingSystem.IsWindows()) SetThreadExecutionState(awake ? 0x80000003 : running ? 0x80000001 : 0x80000000);
    }

    [DllImport("kernel32")] private static extern uint SetThreadExecutionState(uint flags);
}

/// Unify opening by itself when the user signs in to Windows. Windows keeps this, not Unify: it is listed in
/// its settings under Startup apps, where it can be turned off as well, so it is read from there each time
/// it is shown.
public static class LaunchAtLogin
{
    private const string Run = @"Software\Microsoft\Windows\CurrentVersion\Run", Approved = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run", Name = "Unify";
    /// Opened this way, Unify starts in the system tray.
    public const string Argument = "--login";

    private static readonly State<bool> on = new(false);
    private static readonly State<string?> failure = new(null);

    public static bool IsOn => on.Value;
    public static string? Failure => failure.Value;

    public static void Refresh()
    {
        if (!OperatingSystem.IsWindows()) return;
        try
        {
            using var run = Registry.CurrentUser.OpenSubKey(Run);
            using var approved = Registry.CurrentUser.OpenSubKey(Approved);
            // An odd first byte means it was turned off in Windows' settings.
            on.Value = run?.GetValue(Name) is string && !(approved?.GetValue(Name) is byte[] { Length: > 0 } state && (state[0] & 1) == 1);
        }
        catch (Exception error) { failure.Value = error.Message; }
    }

    public static void Set(bool value)
    {
        failure.Value = null;
        if (!OperatingSystem.IsWindows()) { failure.Value = "Only Windows can open Unify at sign-in."; return; }
        try
        {
            using var run = Registry.CurrentUser.CreateSubKey(Run);
            if (value) run.SetValue(Name, $"\"{Environment.ProcessPath}\" {Argument}"); else run.DeleteValue(Name, false);
            using var approved = Registry.CurrentUser.OpenSubKey(Approved, writable: true);
            approved?.DeleteValue(Name, false);
        }
        catch (Exception error) { failure.Value = error.Message; }
        Refresh();
    }
}
