using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;

namespace Unify;

/// An audio file on this PC that was added to Unify. The file stays where it is: Unify keeps its
/// path and the number its disk knows it by, which finds it again after it was moved or renamed on
/// the same disk. The folder is the added one the file was found in; null for a file added on its own.
public sealed record LocalFile(Music Music, string Path, string? Identity, DateTimeOffset AddedAt, string? Folder = null);

/// A folder on this PC whose audio files Unify lists, its subfolders included. It is searched again
/// whenever its page opens, so files put in it later appear and deleted ones drop out.
public sealed record LocalFolder(string Id, string Name, string Path, string? Identity, DateTimeOffset AddedAt);

/// The audio files added to Unify, by folder. Files chosen on their own go to "Added Files"; a chosen
/// folder is searched for audio files and listed as a folder of its own. Files play from where they
/// are, always without the network, and count as downloaded wherever they are listed. On the UI thread.
public sealed class LocalFiles
{
    public static readonly LocalFiles Shared = new(AppFiles.PathOf("Local Files"));
    public const string AddedFilesName = "Added Files";

    private static readonly HashSet<string> Extensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".mp3", ".m4a", ".aac", ".flac", ".wav", ".aif", ".aiff", ".aifc", ".ogg", ".oga", ".opus", ".wma", ".alac", ".ape", ".wv", ".mka", ".m4b", ".ac3", ".caf", ".mp2",
    };

    public static IReadOnlyList<string> AudioPatterns => Extensions.Select(extension => "*" + extension).ToList();

    private sealed record Library(IReadOnlyList<LocalFolder> Folders, IReadOnlyList<LocalFile> Files);

    private readonly State<Library> library;
    private readonly string file, artwork;

    public LocalFiles(string folder)
    {
        file = System.IO.Path.Combine(folder, "local-files.json");
        // The cover art found in the files' tags, one picture per file.
        artwork = System.IO.Path.Combine(folder, "Artwork");
        Directory.CreateDirectory(artwork);
        library = new(AppFiles.Read<Library>(file) is { Folders: not null, Files: not null } saved ? saved : new([], []));
    }

    public IReadOnlyList<LocalFolder> Folders => library.Value.Folders;
    public IReadOnlyList<LocalFile> All => library.Value.Files;
    public IReadOnlyList<Music> Tracks => All.Select(entry => entry.Music).ToList();
    public LocalFile? File(string id) => All.FirstOrDefault(entry => entry.Music.Id == id);
    public LocalFolder? Folder(string id) => Folders.FirstOrDefault(entry => entry.Id == id);

    private static string? Key(string folderId) => folderId == LocalFileIds.AddedFiles ? null : folderId;

    /// The files of a folder in the order found, or of Added Files in the order added.
    public IReadOnlyList<LocalFile> FilesIn(string folderId) => All.Where(entry => entry.Folder == Key(folderId)).ToList();

    /// The name a folder is listed under.
    public string Name(string folderId) => Key(folderId) is null ? AddedFilesName : Folder(folderId)?.Name ?? "Folder";

    /// A folder as the sidebar, the player and the listening history name it.
    public Music MusicOf(string folderId) => new(folderId, Name(folderId), Format.SongCount(FilesIn(folderId).Count), MusicKind.Playlist);

    /// Where the file of [trackId] is now, or null when it is gone. A file that was moved is found
    /// by its number on the disk, and its new place is kept.
    public string? PathOf(string trackId)
    {
        if (File(trackId) is not { } entry) return null;
        if (System.IO.File.Exists(entry.Path)) return entry.Path;
        if (FileIdentity.Find(entry.Identity, entry.Path) is not { } moved || !System.IO.File.Exists(moved)) return null;
        Save(library.Peek with { Files = library.Peek.Files.Select(other => other == entry ? entry with { Path = moved } : other).ToList() });
        return moved;
    }

    /// Where a folder is now, or null when it cannot be found (deleted, or on a disk not connected).
    public string? PathOfFolder(string id)
    {
        if (Folder(id) is not { } entry) return null;
        if (Directory.Exists(entry.Path)) return entry.Path;
        if (FileIdentity.Find(entry.Identity, entry.Path) is not { } moved || !Directory.Exists(moved)) return null;
        Save(library.Peek with { Folders = library.Peek.Folders.Select(other => other == entry ? entry with { Path = moved } : other).ToList() });
        return moved;
    }

    // Adding

    /// What adding gave: the tracks of every audio file found (new or known, in order, for a playlist
    /// they go to), the folders added, and the names of the files that cannot play.
    public sealed class Addition
    {
        public List<Music> Tracks { get; } = [];
        public List<string> Folders { get; } = [];
        public List<string> Skipped { get; } = [];
    }

    /// Adds [paths]: each folder among them as a folder of its own, searched for audio files; each
    /// audio file to Added Files. Nothing already added is added twice.
    public async Task<Addition> Add(IEnumerable<string> paths)
    {
        var result = new Addition();
        foreach (var path in paths.Select(System.IO.Path.GetFullPath))
        {
            if (Directory.Exists(path))
            {
                var plain = System.IO.Path.TrimEndingDirectorySeparator(path);
                var folder = Folders.FirstOrDefault(known => SamePath(known.Path, plain));
                if (folder is null)
                {
                    var name = System.IO.Path.GetFileName(plain);
                    folder = new(LocalFileIds.Folder + Guid.NewGuid(), name.Length == 0 ? plain : name, plain, FileIdentity.Of(plain), DateTimeOffset.Now);
                    library.Value = library.Peek with { Folders = [.. library.Peek.Folders, folder] };
                }
                result.Folders.Add(folder.Id);
                await Scan(folder.Id, plain, result);
            }
            else if (IsAudio(path)) await AddFile(path, null, result);
        }
        Save(library.Peek);
        return result;
    }

    private async Task AddFile(string path, string? folder, Addition result)
    {
        if (library.Peek.Files.FirstOrDefault(entry => SamePath(entry.Path, path)) is { } known)
        {
            // A file added on its own moves into the folder it turns out to be in; one already in
            // another added folder stays there.
            if (folder is not null && known.Folder is null)
                library.Value = library.Peek with { Files = library.Peek.Files.Select(entry => entry == known ? known with { Folder = folder } : entry).ToList() };
            result.Tracks.Add(known.Music);
        }
        else if (await Task.Run(() => Read(path, folder)) is { } entry)
        {
            library.Value = library.Peek with { Files = [.. library.Peek.Files, entry] };
            result.Tracks.Add(entry.Music);
        }
        else result.Skipped.Add(System.IO.Path.GetFileName(path));
    }

    /// Searches a folder again: audio files new in it are added, files no longer in it are taken out.
    /// A folder that cannot be found is left as it is. Returns the ids of the files taken out.
    public async Task<IReadOnlyList<string>> Rescan(string folderId)
    {
        if (PathOfFolder(folderId) is not { } path) return [];
        var before = library.Peek;
        var gone = await Scan(folderId, path, new());
        if (library.Peek != before) Save(library.Peek);
        return gone;
    }

    private async Task<IReadOnlyList<string>> Scan(string folderId, string path, Addition found)
    {
        if (await Task.Run(() => AudioFiles(path)) is not { } files) return [];
        foreach (var audio in files) await AddFile(audio, folderId, found);
        var present = files.ToHashSet(PathComparer);
        var gone = library.Peek.Files.Where(entry => entry.Folder == folderId && !present.Contains(entry.Path)).Select(entry => entry.Music.Id).ToList();
        RemoveEntries(gone.ToHashSet());
        return gone;
    }

    // Removing

    /// Takes files out of the library; the files themselves are not touched.
    public void Remove(IReadOnlySet<string> ids)
    {
        RemoveEntries(ids);
        Save(library.Peek);
    }

    /// Stops listing a folder; its files leave the library, and stay on disk. Returns their ids.
    public IReadOnlyList<string> RemoveFolder(string id)
    {
        var ids = library.Peek.Files.Where(entry => entry.Folder == id).Select(entry => entry.Music.Id).ToList();
        RemoveEntries(ids.ToHashSet());
        Save(library.Peek with { Folders = library.Peek.Folders.Where(folder => folder.Id != id).ToList() });
        return ids;
    }

    private void RemoveEntries(IReadOnlySet<string> ids)
    {
        var gone = library.Peek.Files.Where(entry => ids.Contains(entry.Music.Id)).ToList();
        if (gone.Count == 0) return;
        library.Value = library.Peek with { Files = library.Peek.Files.Except(gone).ToList() };
        // Only the covers Unify wrote itself.
        foreach (var entry in gone.Where(entry => entry.Music.ImageUrl is not null)) AppFiles.TryDelete(CoverPath(entry.Music.Id));
    }

    // Files

    private static readonly StringComparer PathComparer = OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;
    private static bool SamePath(string a, string b) => PathComparer.Equals(a, b);

    private string CoverPath(string id) => System.IO.Path.Combine(artwork, id[LocalFileIds.Track.Length..]);

    /// The audio files in [folder] and its subfolders, in name order; null when it cannot be read.
    public static List<string>? AudioFiles(string folder)
    {
        try
        {
            var files = Directory.EnumerateFiles(folder, "*", new EnumerationOptions
            {
                RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.Hidden | FileAttributes.System,
            }).Where(IsAudio).ToList();
            files.Sort(Natural.Compare);
            return files;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
    }

    public static bool IsAudio(string path) => Extensions.Contains(System.IO.Path.GetExtension(path));

    /// The library entry of [path] from its tags, or null when it cannot be played.
    private LocalFile? Read(string path, string? folder)
    {
        if (MediaInput.Probe(path) is not { } probe) return null;
        var id = LocalFileIds.Track + Guid.NewGuid();
        string? title = null, artist = null, album = null, cover = null;
        try
        {
            using var tags = TagLib.File.Create(path, TagLib.ReadStyle.None);
            (title, artist, album) = (tags.Tag.Title?.Trim(), tags.Tag.JoinedPerformers?.Trim(), tags.Tag.Album?.Trim());
            if (string.IsNullOrEmpty(artist)) artist = tags.Tag.JoinedAlbumArtists?.Trim();
            var pictures = tags.Tag.Pictures;
            if ((pictures.FirstOrDefault(picture => picture.Type == TagLib.PictureType.FrontCover) ?? pictures.FirstOrDefault())?.Data?.Data is { Length: > 0 } data)
            {
                System.IO.File.WriteAllBytes(CoverPath(id), data);
                cover = new Uri(CoverPath(id)).AbsoluteUri;
            }
        }
        // A file without tags that can be read is listed by its name.
        catch { }
        var music = new Music(id, string.IsNullOrEmpty(title) ? System.IO.Path.GetFileNameWithoutExtension(path) : title, artist ?? "", MusicKind.Track, cover,
            (int)Math.Clamp(probe.Duration * 1000, 0, int.MaxValue), album ?? "");
        return new(music, path, FileIdentity.Of(path), DateTimeOffset.Now, folder);
    }

    private void Save(Library value)
    {
        library.Value = value;
        AppFiles.Write(file, value);
    }
}

/// The number a disk knows a file or folder by, which stays when it is moved or renamed there.
public static class FileIdentity
{
    /// Null where there is none (a network drive, another system).
    public static string? Of(string path)
    {
        if (!OperatingSystem.IsWindows()) return null;
        try { return Read(path); } catch { return null; }
    }

    /// Where the file [identity] stands for is now, on the disk [path] was on.
    public static string? Find(string? identity, string path)
    {
        if (identity is null || !OperatingSystem.IsWindows()) return null;
        try { return Locate(Convert.FromHexString(identity), path); } catch { return null; }
    }

    private const uint ShareAll = 7, OpenExisting = 3, BackupSemantics = 0x02000000;

    [SupportedOSPlatform("windows")]
    private static string? Read(string path)
    {
        using var handle = CreateFile(path, 0, ShareAll, 0, OpenExisting, BackupSemantics, 0);
        var info = new byte[24];
        // FileIdInfo: the volume's serial number, then the file's 128-bit number.
        return !handle.IsInvalid && GetFileInformationByHandleEx(handle, 18, info, info.Length) ? Convert.ToHexString(info) : null;
    }

    [SupportedOSPlatform("windows")]
    private static string? Locate(byte[] identity, string path)
    {
        if (Path.GetPathRoot(path) is not { Length: > 0 } root) return null;
        using var volume = CreateFile(root, 0, ShareAll, 0, OpenExisting, BackupSemantics, 0);
        var current = new byte[24];
        if (volume.IsInvalid || !GetFileInformationByHandleEx(volume, 18, current, 24) || !current.AsSpan(0, 8).SequenceEqual(identity.AsSpan(0, 8))) return null;
        // FILE_ID_DESCRIPTOR: its size, the kind of number (2: 128 bits), the number.
        var descriptor = new byte[24];
        BitConverter.TryWriteBytes(descriptor.AsSpan(0), 24);
        BitConverter.TryWriteBytes(descriptor.AsSpan(4), 2);
        identity.AsSpan(8, 16).CopyTo(descriptor.AsSpan(8));
        using var file = OpenFileById(volume, descriptor, 0, ShareAll, 0, BackupSemantics);
        if (file.IsInvalid) return null;
        var name = new StringBuilder(1024);
        var length = GetFinalPathNameByHandle(file, name, name.Capacity, 0);
        if (length is 0 or >= 1024) return null;
        var found = name.ToString();
        found = found.StartsWith(@"\\?\") ? found[4..] : found;
        // Thrown away is gone.
        return found.Contains("$Recycle.Bin", StringComparison.OrdinalIgnoreCase) ? null : found;
    }

    [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "CreateFileW")]
    private static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFile(string name, uint access, uint share, nint security, uint creation, uint flags, nint template);
    [DllImport("kernel32", SetLastError = true)]
    private static extern bool GetFileInformationByHandleEx(SafeHandle file, int kind, byte[] info, int size);
    [DllImport("kernel32", SetLastError = true)]
    private static extern Microsoft.Win32.SafeHandles.SafeFileHandle OpenFileById(SafeHandle volume, byte[] descriptor, uint access, uint share, nint security, uint flags);
    [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "GetFinalPathNameByHandleW")]
    private static extern uint GetFinalPathNameByHandle(SafeHandle file, StringBuilder path, int size, uint flags);
}
