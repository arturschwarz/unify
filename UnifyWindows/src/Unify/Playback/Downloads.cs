using System.Text.Json.Serialization;

namespace Unify;

/// A song kept on this PC: its file in the downloads folder, its size, and the YouTube video its
/// audio came from (for the music video, when online).
public sealed record DownloadedTrack(string File, long Bytes, [property: JsonPropertyName("videoID")] string? VideoId = null);

/// A playlist or list of likes kept on this PC, with its songs as last seen. The list is as its page and
/// the sidebar know it; its id is the collection's key.
public sealed record DownloadedCollection(Music Item, IReadOnlyList<Music> Tracks)
{
    [JsonIgnore] public string Id => Item.Id;
}

/// What is downloaded: songs by id, and the lists that asked for them, in the order they were added.
public sealed class DownloadManifest
{
    public Dictionary<string, DownloadedTrack> Tracks { get; set; } = [];
    public List<DownloadedCollection> Collections { get; set; } = [];
    /// Songs with no recording to download (a Spotify track YouTube Music has no match for), by id with
    /// why: skipped, and left out of a list's progress, until tried again by hand.
    public Dictionary<string, string> Unavailable { get; set; } = [];
    /// Lists paused by hand: their missing songs wait until they are resumed, also across launches.
    public HashSet<string> PausedLists { get; set; } = [];

    private static IEnumerable<Music> Songs(IEnumerable<DownloadedCollection> lists) =>
        lists.SelectMany(list => list.Tracks).Where(track => track.Kind == MusicKind.Track && !track.IsLocalFile).DistinctBy(track => track.Id);

    /// Every song a kept list holds, each once, in list order. Audio files on this PC are there
    /// already: they are never fetched.
    [JsonIgnore] public List<Music> Wanted => Songs(Collections).ToList();

    /// Songs the lists hold that are not on disk yet, but for those only paused lists hold.
    [JsonIgnore]
    public List<Music> Missing => Songs(Collections.Where(list => !PausedLists.Contains(list.Id)))
        .Where(track => !Tracks.ContainsKey(track.Id) && !Unavailable.ContainsKey(track.Id)).ToList();

    /// Songs on disk that no kept list holds any more.
    [JsonIgnore] public List<string> Unreferenced => Tracks.Keys.Except(Wanted.Select(track => track.Id)).Order().ToList();

    public DownloadedCollection? Collection(string id) => Collections.FirstOrDefault(list => list.Id == id);

    /// How many of a list's songs are on disk, of how many it has. Audio files on this PC count as done.
    public (int Done, int Total)? Progress(string id)
    {
        if (Collection(id) is not { } list) return null;
        var available = list.Tracks.Where(track => track.Kind == MusicKind.Track && !Unavailable.ContainsKey(track.Id)).ToList();
        return (available.Count(track => track.IsLocalFile || Tracks.ContainsKey(track.Id)), available.Count);
    }

    [JsonIgnore] public long Bytes => Tracks.Values.Sum(track => track.Bytes);
}

/// The parts of an HLS media playlist needed to put its audio in one file: the initialisation
/// section (fragmented MP4) and the segments, in order, each with its byte range when it has one.
public sealed record HlsMediaPlaylist(HlsMediaPlaylist.Part? Initialization, IReadOnlyList<HlsMediaPlaylist.Part> Segments)
{
    /// The range's last byte is included.
    public sealed record Part(string Url, (long First, long Last)? Range = null);

    public static HlsMediaPlaylist Parse(string text, string address)
    {
        Part? initialization = null;
        var segments = new List<Part>();
        (long, long)? range = null;
        long next = 0;
        (long, long)? ByteRange(string value)
        {
            var parts = value.Split('@');
            if (!long.TryParse(parts[0], out var length) || length <= 0) return null;
            var start = parts.Length > 1 && long.TryParse(parts[1], out var given) ? given : next;
            next = start + length;
            return (start, next - 1);
        }
        string? Absolute(string url) => Uri.TryCreate(new Uri(address), url, out var found) ? found.AbsoluteUri : null;
        foreach (var line in text.Split('\n').Select(line => line.Trim()))
        {
            if (line.StartsWith("#EXT-X-MAP:"))
            {
                if (line.FirstMatch("URI=\"([^\"]+)\"") is { } uri && Absolute(uri[1]) is { } url)
                    initialization = new(url, line.FirstMatch("BYTERANGE=\"([^\"]+)\"") is { } bytes ? ByteRange(bytes[1]) : null);
            }
            else if (line.StartsWith("#EXT-X-BYTERANGE:")) range = ByteRange(line["#EXT-X-BYTERANGE:".Length..]);
            else if (line.Length > 0 && line[0] != '#' && Absolute(line) is { } url)
            {
                segments.Add(new(url, range));
                range = null;
            }
        }
        return new(initialization, segments);
    }
}

/// A song with nothing to download: YouTube Music has no recording that matches it.
public sealed class NoRecording(string title) : Failure($"No YouTube Music recording matches “{title}”.");

/// Puts one song's audio in a file. YouTube Music tracks (and Spotify tracks, through their match)
/// are read like playback reads them; SoundCloud MP3 files are copied, and HLS is joined into one
/// file: an MP3 stream of its segments, or the fragmented MP4 of its initialisation and fragments.
public static class TrackDownloader
{
    public static Task<DownloadedTrack> Download(Music music, string folder, Action<double> progress, CancellationToken cancel) => Download(music, folder, false, progress, cancel);

    /// [quickly] reads YouTube's audio over several connections, for a song that is waited for.
    public static Task<DownloadedTrack> Download(Music music, string folder, bool quickly, Action<double> progress, CancellationToken cancel) => Task.Run(async () =>
    {
        var name = FileName(music.Id);
        if (music.Id.StartsWith(SoundCloudIds.Track) && long.TryParse(music.Id[SoundCloudIds.Track.Length..], out var id))
        {
            var stream = await SoundCloud.Shared.Stream(id);
            return await Write(name + (stream.MimeType.Contains("mp4") ? ".m4a" : ".mp3"), null, async part =>
            {
                if (stream.Hls) await JoinHls(stream.Url, part, progress, cancel);
                else await Copy(stream.Url, part, progress, cancel);
            });
        }
        var videoId = await PlaybackSource.VideoOf(music) ?? throw new NoRecording(music.Title);
        return await Write(name + ".m4a", videoId, async part =>
        {
            using var source = await YouTubeSource.Open(videoId);
            if (quickly) await source.DownloadQuickly(part, cancel); else await source.Download(part, progress, cancel);
        });

        async Task<DownloadedTrack> Write(string file, string? video, Func<string, Task> read)
        {
            var target = Path.Combine(folder, file);
            var part = target + ".part";
            try
            {
                await read(part);
                cancel.ThrowIfCancellationRequested();
                File.Move(part, target, true);
                return new(file, new FileInfo(target).Length, video);
            }
            finally { AppFiles.TryDelete(part); }
        }
    }, cancel);

    /// The id as a file name: letters, digits, dots and dashes only.
    public static string FileName(string id) => string.Concat(id.Select(letter => char.IsLetterOrDigit(letter) || letter is '-' or '.' ? letter : '_'));

    private static async Task Copy(string url, string file, Action<double> progress, CancellationToken cancel)
    {
        using var response = await Http.Open(new HttpCall(url), cancel);
        if (!response.IsSuccessStatusCode) throw new HttpFailure($"SoundCloud audio: HTTP response {(int)response.StatusCode}.", (int)response.StatusCode);
        var length = response.Content.Headers.ContentLength ?? 0;
        await using var body = await response.Content.ReadAsStreamAsync(cancel);
        await using var output = File.Create(file);
        var piece = new byte[65_536];
        long done = 0;
        for (int count; (count = await body.ReadAsync(piece, cancel).AsTask().WaitAsync(TimeSpan.FromSeconds(20), cancel)) > 0;)
        {
            output.Write(piece, 0, count);
            done += count;
            if (length > 0) progress((double)done / length);
        }
        if (length > 0 && done != length) throw new SoundCloudFailure("The audio ended early.");
    }

    private static async Task JoinHls(string address, string file, Action<double> progress, CancellationToken cancel)
    {
        var playlist = HlsMediaPlaylist.Parse((await Http.Data(new HttpCall(address), "SoundCloud playlist", cancel)).Text, address);
        if (playlist.Segments.Count == 0) throw new SoundCloudFailure("The SoundCloud stream has no segments.");
        List<HlsMediaPlaylist.Part> parts = playlist.Initialization is { } first ? [first, .. playlist.Segments] : [.. playlist.Segments];
        await using var output = File.Create(file);
        for (var index = 0; index < parts.Count; index++)
        {
            var call = new HttpCall(parts[index].Url);
            if (parts[index].Range is { } range) call.Headers["Range"] = $"bytes={range.First}-{range.Last}";
            output.Write((await Http.Data(call, "SoundCloud audio", cancel)).Data);
            progress((index + 1.0) / parts.Count);
        }
    }
}

/// The playlists kept on this PC and their songs' files. A kept list follows its playlist: a newer
/// copy seen online adds its new songs and lets go of those taken out, and a song no kept list holds
/// any more is deleted. Songs download two at a time, in list order; one that fails is tried again
/// the next time downloads start. YouTube's bot check pauses them all, since every song after would
/// be refused too. On the UI thread.
public sealed class Downloads
{
    public delegate Task<DownloadedTrack> Fetch(Music music, string folder, Action<double> progress, CancellationToken cancel);

    /// Under tests nothing is fetched from the network.
    public static readonly Downloads Shared = new(AppFiles.PathOf("Downloads"),
        AppFiles.Testing ? (_, _, _, _) => throw new YouTubeFailure("Unit tests do not download.") : null);

    private const int Concurrent = 2;

    private readonly State<DownloadManifest> manifest;
    private readonly State<string?> paused = new(null);
    private readonly Dictionary<string, double> active = [];
    private readonly Dictionary<string, string> failures = [];
    private readonly Dictionary<string, CancellationTokenSource> workers = [];
    private readonly Fetch fetch;
    private readonly string file;
    private int unsaved;

    public string Folder { get; }

    public Downloads(string folder, Fetch? fetch = null)
    {
        Folder = folder;
        Directory.CreateDirectory(folder);
        file = Path.Combine(folder, "downloads.json");
        manifest = new(AppFiles.Read<DownloadManifest>(file) ?? new());
        this.fetch = fetch ?? TrackDownloader.Download;
        // A list kept while the app quit picks up where it stopped.
        Reaction.Post(Schedule);
    }

    // Everything the views ask reads the manifest's state, which is touched by every change here.
    public DownloadManifest Manifest => manifest.Value;
    /// The songs being read now, with how far each has got.
    public IReadOnlyDictionary<string, double> Active { get { _ = manifest.Value; return active; } }
    /// Songs that failed since downloads last started, with why.
    public IReadOnlyDictionary<string, string> Failures { get { _ = manifest.Value; return failures; } }
    /// Why downloads stopped by themselves, when they did.
    public string? Paused => paused.Value;

    // Questions

    public bool IsKept(string id) => Manifest.Collection(id) is not null;
    /// Whether every song of the list is on disk.
    public bool IsComplete(string id) => Manifest.Progress(id) is { } progress && progress.Done == progress.Total;
    public (int Done, int Total)? Progress(string id) => Manifest.Progress(id);
    private IReadOnlyList<Music> TracksOf(string id) => Manifest.Collection(id)?.Tracks ?? [];

    /// How much of the list is on disk, counting songs partly read.
    public double Fraction(string id)
    {
        if (Manifest.Progress(id) is not { Total: > 0 } progress) return 0;
        var partial = TracksOf(id).Select(track => track.Id).Distinct().Sum(track => active.GetValueOrDefault(track));
        return Math.Min((progress.Done + partial) / progress.Total, 1);
    }

    /// Songs of the list that failed since downloads last started.
    public int Failed(string id) => TracksOf(id).Count(track => failures.ContainsKey(track.Id));
    /// Songs of the list skipped because there is nothing to download.
    public int Skipped(string id) => TracksOf(id).Count(track => Manifest.Unavailable.ContainsKey(track.Id));
    /// Whether songs of the list are being read now.
    public bool IsDownloading(string id) => TracksOf(id).Any(track => active.ContainsKey(track.Id));
    /// Whether the list was paused by hand.
    public bool IsPaused(string id) => Manifest.PausedLists.Contains(id);

    /// Whether nothing is left to do for the list until asked again: every song is on disk, skipped
    /// (no recording to download) or failed. A paused list, or one stopped by YouTube's bot check before
    /// all its songs were tried, is not finished.
    public bool IsFinished(string id) => Manifest.Collection(id) is { } list && !IsPaused(id) && list.Tracks.All(track =>
        track.Kind != MusicKind.Track || track.IsLocalFile || Manifest.Tracks.ContainsKey(track.Id) || Manifest.Unavailable.ContainsKey(track.Id)
        || failures.ContainsKey(track.Id));

    /// A song of a list that is not downloaded, and why: skipped for want of a recording to download, rather
    /// than a download that failed.
    public sealed record Problem(Music Music, bool Skipped, string Reason);

    /// The list's songs that were skipped or failed, in list order, each with why.
    public List<Problem> Problems(string id) => TracksOf(id).DistinctBy(track => track.Id).Select(track =>
        Manifest.Unavailable.ContainsKey(track.Id) ? new Problem(track, true, "YouTube Music has no recording of this song.")
        : failures.TryGetValue(track.Id, out var reason) ? new Problem(track, false, reason) : null).OfType<Problem>().ToList();

    /// The list's songs being read now, in list order, with how far each has got.
    public List<(Music Music, double Share)> Reading(string id) =>
        TracksOf(id).DistinctBy(track => track.Id).Where(track => active.ContainsKey(track.Id)).Select(track => (track, active[track.Id])).ToList();

    /// The file a song plays from without the network, and the video its audio came from.
    public (string Path, string? VideoId)? Local(string trackId)
    {
        if (!Manifest.Tracks.TryGetValue(trackId, out var track)) return null;
        var path = Path.Combine(Folder, track.File);
        return File.Exists(path) ? (path, track.VideoId) : null;
    }

    /// Whether the song is on this PC, as the manifest knows it: cheap enough for every row of a list.
    public bool IsDownloaded(string trackId) => trackId.StartsWith(LocalFileIds.Track) || Manifest.Tracks.ContainsKey(trackId);

    /// How far the song's download has got, while it is being read.
    public double? Share(string trackId) => Active.TryGetValue(trackId, out var share) ? share : null;

    // Changes

    /// Adds a copy of a file already on disk as the download of [track], as kept by [list]. For tests that
    /// play downloads without the network.
    internal void Adopt(string source, Music track, Music list)
    {
        var name = TrackDownloader.FileName(track.Id) + Path.GetExtension(source);
        File.Copy(source, Path.Combine(Folder, name), true);
        manifest.Peek.Tracks[track.Id] = new(name, new FileInfo(source).Length);
        var tracks = manifest.Peek.Collection(list.Id)?.Tracks ?? [];
        Keep(list, tracks.Contains(track) ? tracks : [.. tracks, track]);
    }

    /// Keeps [item]'s songs on this PC from now on.
    public void Keep(Music item, IReadOnlyList<Music> tracks)
    {
        var lists = manifest.Peek.Collections;
        var at = lists.FindIndex(list => list.Id == item.Id);
        if (at >= 0) lists[at] = new(item, tracks); else lists.Add(new(item, tracks));
        manifest.Peek.PausedLists.Remove(item.Id);
        failures.Clear();
        paused.Value = null;
        Changed();
    }

    /// A newer copy of a kept list: its new songs are fetched, songs taken out are let go. Lists not
    /// kept are left alone.
    public void Update(Music item, IReadOnlyList<Music> tracks)
    {
        var lists = manifest.Peek.Collections;
        var at = lists.FindIndex(list => list.Id == item.Id);
        if (at < 0 || lists[at].Item == item && lists[at].Tracks.SequenceEqual(tracks)) return;
        lists[at] = new(item, tracks);
        Changed();
    }

    /// Stops keeping a list; songs no other kept list holds are deleted.
    public void Remove(string id)
    {
        manifest.Peek.Collections.RemoveAll(list => list.Id == id);
        manifest.Peek.PausedLists.Remove(id);
        Changed();
    }

    /// Stops reading the list's songs: those on disk stay, the rest wait until it is resumed. Songs
    /// another list still downloads go on.
    public void Pause(string id)
    {
        if (manifest.Peek.Collection(id) is not null && manifest.Peek.PausedLists.Add(id)) Changed();
    }

    /// Goes on with a list paused by hand, or after YouTube's bot check stopped every download.
    public void Resume(string id)
    {
        manifest.Peek.PausedLists.Remove(id);
        paused.Value = null;
        Changed();
    }

    /// Tries the list's skipped and failed songs again, and goes on with it if it was paused.
    public void Retry(string id)
    {
        if (manifest.Peek.Collection(id) is not { } list) return;
        foreach (var track in list.Tracks)
        {
            failures.Remove(track.Id);
            manifest.Peek.Unavailable.Remove(track.Id);
        }
        Resume(id);
    }

    /// Tries the songs that failed again, and goes on after a pause.
    public void RetryAll()
    {
        failures.Clear();
        manifest.Peek.Unavailable.Clear();
        paused.Value = null;
        Changed();
    }

    public void RemoveAll()
    {
        manifest.Peek.Collections.Clear();
        manifest.Peek.PausedLists.Clear();
        Changed();
    }

    private void Changed()
    {
        // Songs no longer asked for, from a list paused or no longer kept, are not read on. Their partial
        // files are deleted on the way out.
        var missing = manifest.Peek.Missing.Select(track => track.Id).ToHashSet();
        foreach (var id in workers.Keys.Where(id => !missing.Contains(id)).ToList())
        {
            workers[id].Cancel();
            workers.Remove(id);
            active.Remove(id);
        }
        foreach (var id in manifest.Peek.Unreferenced)
            if (manifest.Peek.Tracks.Remove(id, out var track)) AppFiles.TryDelete(Path.Combine(Folder, track.File));
        Save();
        Schedule();
        manifest.Touch();
    }

    private void Save()
    {
        unsaved = 0;
        AppFiles.Write(file, manifest.Peek);
    }

    // Work

    /// Starts reading missing songs, as many at a time as allowed.
    private void Schedule()
    {
        if (paused.Peek is not null || workers.Count >= Concurrent) return;
        foreach (var music in manifest.Peek.Missing.Where(track => !workers.ContainsKey(track.Id) && !failures.ContainsKey(track.Id)).Take(Concurrent - workers.Count))
        {
            var stop = workers[music.Id] = new();
            Run(music, stop.Token);
        }
    }

    private async void Run(Music music, CancellationToken cancel)
    {
        var id = music.Id;
        active[id] = 0;
        manifest.Touch();
        var noted = 0.0;
        try
        {
            var track = await fetch(music, Folder, share =>
            {
                // A hundredth at a time is enough to see.
                if (share - noted < 0.01) return;
                noted = share;
                Reaction.Post(() =>
                {
                    if (cancel.IsCancellationRequested || !active.ContainsKey(id)) return;
                    active[id] = share;
                    manifest.Touch();
                });
            }, cancel);
            if (manifest.Peek.Wanted.Any(wanted => wanted.Id == id))
            {
                manifest.Peek.Tracks[id] = track;
                if (++unsaved >= 5) Save();
            }
            // The list let go of it while it was on its way.
            else AppFiles.TryDelete(Path.Combine(Folder, track.File));
        }
        // Stopped on purpose: not a failure.
        catch when (cancel.IsCancellationRequested) { }
        catch (Exception error)
        {
            // Every failure is noted, so the song is not asked for again at once.
            Log.Note("download failed: " + error.Message);
            if (error is NoRecording) { manifest.Peek.Unavailable[id] = error.Message; Save(); }
            else failures[id] = error.Message;
            if ((error as YouTubeFailure)?.Status == YouTubeFailure.BotCheck)
                paused.Value = "YouTube asked to confirm this connection is not a bot, so downloads are paused. They go on the next time you start one.";
        }
        // A worker stopped on purpose was let go of already; a new one may hold its place.
        if (!cancel.IsCancellationRequested)
        {
            active.Remove(id);
            workers.Remove(id);
            if (workers.Count == 0 || manifest.Peek.Missing.Count == 0) Save();
            Schedule();
        }
        manifest.Touch();
    }
}
