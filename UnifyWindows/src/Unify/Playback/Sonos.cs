using System.Net;
using System.Net.Http.Headers;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Avalonia.Threading;

namespace Unify;

/// A Sonos room, or several that play as one. [Members] are the speakers in it: one's id stays the same as rooms
/// are grouped and ungrouped.
public sealed record SonosRoom(string Id, string Name, IReadOnlyList<string>? Members = null)
{
    public bool Holds(string speaker) => Id == speaker || Members?.Contains(speaker) == true;
}

/// The rooms, and the version to ask for changes with.
public sealed record SonosRooms(IReadOnlyList<SonosRoom> Rooms, string? Version = null);

/// What the Sonos server says of a room: its volume, and what Unify plays there. [State] is loading, playing,
/// paused, ended, failed, or released: something else plays there now.
public sealed record SonosState(int Volume, string? Session = null, string? Item = null, string? State = null, double? Position = null, double? Duration = null);

/// A song as the server is told of it: [Id] is this place in the queue, [Audio] the file it plays.
public sealed record SonosItem(string Id, string Audio, string Title, string Artist, string Album, string Artwork, double Duration)
{
    public static SonosItem Of(string id, string audio, Music music) => new(id, audio, music.Title, music.Subtitle, music.Album, music.ImageUrl ?? "", music.DurationMs / 1000.0);
}

public sealed record SonosCommand(string? Session = null, IReadOnlyList<SonosItem>? Items = null, double? Position = null, int? Volume = null);

/// What plays in a room, as `SonosPlayback` uses it: the server, or a double in tests.
public interface ISonosHost
{
    Task<SonosState> State(string room);
    /// `play`, `upcoming`, `seek`, `pause`, `resume`, `stop` or `volume`.
    Task<SonosState> Tell(string command, string room, SonosCommand body);
    /// Stops what plays before the app is gone.
    void StopNow(string room, string session);
}

/// The server at home that plays on the Sonos speakers (UnifySonos in this repository), over HTTP.
public sealed record SonosServer(Uri Base) : ISonosHost
{
    public const int DefaultPort = 8674;

    private sealed record Refusal(string Error);

    /// Straight to the house's own network: no proxy, and no redirects elsewhere.
    private static readonly HttpClient Client = new(new SocketsHttpHandler { UseCookies = false, AllowAutoRedirect = false, UseProxy = false, ConnectTimeout = TimeSpan.FromSeconds(5) })
        { Timeout = Timeout.InfiniteTimeSpan };

    /// A server by its address, with a port or `http://` or without.
    public static SonosServer? Parse(string text)
    {
        text = text.Trim();
        if (text.Length == 0 || text.Any(char.IsWhiteSpace)) return null;
        var full = text.Contains("://") ? text : "http://" + text;
        if (!Uri.TryCreate(full, UriKind.Absolute, out var url) || url.Scheme is not ("http" or "https") || url.Host.Length == 0) return null;
        // Uri does not tell a port of 80 that was typed from one that was not.
        var typed = System.Text.RegularExpressions.Regex.IsMatch(full, @"^[a-z]+://[^/?#]*:\d+([/?#]|$)", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
        return new(new UriBuilder(url.Scheme, url.Host, url.Scheme == "http" && !typed ? DefaultPort : url.Port).Uri);
    }

    /// A server by what it says of itself on the network: only an address at home is believed.
    public static SonosServer? Announced(string text) =>
        System.Text.RegularExpressions.Regex.IsMatch(text, @"^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)[0-9.]+:[0-9]+\z") ? Parse(text) : null;

    /// The rooms now; or, given the version last told, once they are others (or after 25 seconds the same).
    public async Task<SonosRooms> Rooms(string? known = null) => Read<SonosRooms>(await Send(HttpMethod.Get,
        "v1/rooms" + (known is null ? "" : "?known=" + Uri.EscapeDataString(known)), patience: TimeSpan.FromSeconds(40)).ConfigureAwait(false));

    public async Task<SonosState> State(string room) => Read<SonosState>(await Send(HttpMethod.Get, "v1/rooms/" + room).ConfigureAwait(false));

    public async Task<SonosState> Tell(string command, string room, SonosCommand body) =>
        Read<SonosState>(await Send(HttpMethod.Post, $"v1/rooms/{room}/{command}", Json(body)).ConfigureAwait(false));

    public async Task<bool> Has(string audio)
    {
        try { await Send(HttpMethod.Head, "v1/audio/" + audio).ConfigureAwait(false); return true; }
        catch (HttpFailure failure) when (failure.Status == 404) { return false; }
    }

    /// A long song takes its time to arrive and be prepared.
    public async Task Upload(string file, string audio)
    {
        await using var source = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1 << 16, true);
        await Send(HttpMethod.Put, "v1/audio/" + audio, new StreamContent(source), TimeSpan.FromMinutes(30)).ConfigureAwait(false);
    }

    public void StopNow(string room, string session)
    {
        try
        {
            using var timer = new CancellationTokenSource(TimeSpan.FromSeconds(2));
            using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(Base, $"v1/rooms/{room}/stop")) { Content = Json(new(session)) };
            Client.Send(request, timer.Token).Dispose();
        }
        catch (Exception error) { Log.Note("sonos: not stopped: " + error.Message); }
    }

    private static T Read<T>(string text) => JsonSerializer.Deserialize<T>(text, AppFiles.Json) ?? throw new HttpFailure("The Sonos server gave no answer.");

    private static ByteArrayContent Json(SonosCommand body) =>
        new(JsonSerializer.SerializeToUtf8Bytes(body, AppFiles.Json)) { Headers = { ContentType = new MediaTypeHeaderValue("application/json") } };

    private async Task<string> Send(HttpMethod method, string path, HttpContent? body = null, TimeSpan? patience = null)
    {
        using var timer = new CancellationTokenSource(patience ?? TimeSpan.FromSeconds(15));
        try
        {
            using var request = new HttpRequestMessage(method, new Uri(Base, path)) { Content = body };
            using var response = await Client.SendAsync(request, timer.Token).ConfigureAwait(false);
            var text = await response.Content.ReadAsStringAsync(timer.Token).ConfigureAwait(false);
            if (response.IsSuccessStatusCode) return text;
            string? reason = null;
            try { reason = JsonSerializer.Deserialize<Refusal>(text, AppFiles.Json)?.Error; } catch (JsonException) { }
            throw new HttpFailure(reason ?? $"The Sonos server answered with an error ({(int)response.StatusCode}).", (int)response.StatusCode);
        }
        catch (Exception error) when (error is HttpRequestException or OperationCanceledException or IOException)
        {
            throw new HttpFailure("The Sonos server does not answer.");
        }
    }
}

/// A song's audio as a file for the server, under a name that stays the same for the same recording, so that
/// one handed over before (by any of the house's devices) is not sent again.
public static class SonosAudio
{
    /// Makes sure the server has the song, and gives the name it has it under.
    public static async Task<string> HandOver(Music music, SonosServer server)
    {
        if (music.IsLocalFile)
        {
            var path = LocalFiles.Shared.PathOf(music.Id) ?? throw new Failure($"The file of “{music.Title}” is no longer on this PC.");
            var info = new FileInfo(path);
            var file = Name(music.Id, info.Length, new DateTimeOffset(info.LastWriteTimeUtc).ToUnixTimeSeconds());
            if (!await server.Has(file)) await server.Upload(path, file);
            return file;
        }
        var local = Downloads.Shared.Local(music.Id);
        var name = music.Id.StartsWith(SoundCloudIds.Track) ? "sc-" + music.Id[SoundCloudIds.Track.Length..]
            : "yt-" + (local?.VideoId ?? await PlaybackSource.VideoOf(music) ?? throw new NoRecording(music.Title));
        if (await server.Has(name)) return name;
        if (local is { } kept)
        {
            await server.Upload(kept.Path, name);
            return name;
        }
        var folder = Path.Combine(AppFiles.CacheFolder("Sonos"), Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        try
        {
            var clock = System.Diagnostics.Stopwatch.StartNew();
            var track = await TrackDownloader.Download(music, folder, true, _ => { }, CancellationToken.None);
            var fetched = clock.Elapsed.TotalSeconds;
            await server.Upload(Path.Combine(folder, track.File), name);
            Log.Note(FormattableString.Invariant($"sonos: {name}: {track.Bytes} bytes, fetched in {fetched:0.0} s, handed over in {clock.Elapsed.TotalSeconds - fetched:0.0} s"));
            return name;
        }
        finally { try { Directory.Delete(folder, true); } catch (IOException) { } }
    }

    /// A file's name on the server: another one once the file has changed.
    public static string Name(string id, long bytes, long changed) =>
        "file-" + Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(FormattableString.Invariant($"{id}|{bytes}|{changed}"))).AsSpan(0, 16));
}

/// Finds the Sonos server on the home network, which tells of itself over multicast DNS.
public static class SonosFinder
{
    private static readonly IPEndPoint Everyone = new(IPAddress.Parse("224.0.0.251"), 5353);

    /// The first server that answers within [seconds], asked for on every network this PC is in.
    public static async Task<SonosServer?> Find(double seconds = 3)
    {
        using var timer = new CancellationTokenSource(TimeSpan.FromSeconds(seconds));
        IPAddress[] own;
        try
        {
            own = NetworkInterface.GetAllNetworkInterfaces()
                .Where(card => card.OperationalStatus == OperationalStatus.Up && card.NetworkInterfaceType != NetworkInterfaceType.Loopback && card.SupportsMulticast)
                .SelectMany(card => card.GetIPProperties().UnicastAddresses).Select(address => address.Address)
                .Where(address => address.AddressFamily == AddressFamily.InterNetwork).ToArray();
        }
        catch (NetworkInformationException) { return null; }
        var asking = own.Select(address => Ask(address, timer.Token)).ToList();
        while (asking.Count > 0)
        {
            var done = await Task.WhenAny(asking).ConfigureAwait(false);
            asking.Remove(done);
            if (await done.ConfigureAwait(false) is not { } server) continue;
            timer.Cancel();
            return server;
        }
        return null;
    }

    private static async Task<SonosServer?> Ask(IPAddress own, CancellationToken stop)
    {
        try
        {
            using var socket = new UdpClient(new IPEndPoint(own, 0));
            socket.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, own.GetAddressBytes());
            await socket.SendAsync(Question, Everyone, stop).ConfigureAwait(false);
            while (true)
                if (Read((await socket.ReceiveAsync(stop).ConfigureAwait(false)).Buffer) is { } server) return server;
        }
        catch (Exception error) when (error is OperationCanceledException or SocketException) { return null; }
    }

    /// A DNS query for `_unify-sonos._tcp.local`, answered to the asker alone.
    public static readonly byte[] Question = [0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, .. Label("_unify-sonos"), .. Label("_tcp"), .. Label("local"), 0, 0, 12, 0x80, 1];

    private static byte[] Label(string text) => [(byte)text.Length, .. Encoding.ASCII.GetBytes(text)];

    /// The address in an answer's TXT record; null for anything else.
    public static SonosServer? Read(byte[] packet)
    {
        int Number(int at) => packet[at] << 8 | packet[at + 1];
        int PastName(int at)
        {
            while (packet[at] != 0)
            {
                if ((packet[at] & 0xC0) != 0) return at + 2;
                at += 1 + packet[at];
            }
            return at + 1;
        }
        try
        {
            if (packet[2] < 0x80) return null;
            var at = 12;
            for (var left = Number(4); left > 0; left--) at = PastName(at) + 4;
            for (var left = Number(6) + Number(8) + Number(10); left > 0; left--)
            {
                at = PastName(at);
                var (kind, size) = (Number(at), Number(at + 8));
                at += 10;
                for (var text = at; kind == 16 && text < at + size; text += 1 + packet[text])
                {
                    var entry = Encoding.UTF8.GetString(packet, text + 1, packet[text]);
                    if (entry.StartsWith("address=") && SonosServer.Announced(entry["address=".Length..]) is { } server) return server;
                }
                at += size;
            }
        }
        catch (Exception error) when (error is IndexOutOfRangeException or ArgumentException) { }
        return null;
    }
}

/// The Sonos server on the home network, and the rooms it knows. On the UI thread.
public sealed class Sonos
{
    public static readonly Sonos Shared = new();

    private readonly State<IReadOnlyList<SonosRoom>> rooms = new([]);
    private int looking;
    /// Whether the server did not answer when last asked.
    private bool lost;
    /// What the server calls the rooms as last told.
    private string? version;

    public IReadOnlyList<SonosRoom> Rooms => rooms.Value;
    /// The server that told the network of itself.
    public SonosServer? Server { get; private set; }

    /// Follows the rooms: the server tells of speakers being grouped and ungrouped as it happens.
    public async void Look()
    {
        var attempt = ++looking;
        while (attempt == looking)
        {
            // Asked again while there is none, or the one found is gone: it may have a new address.
            if (Server is null || lost)
            {
                var announced = await SonosFinder.Find();
                if (attempt != looking) return;
                if (announced is not null)
                {
                    if (announced != Server) version = null;
                    Server = announced;
                }
            }
            if (Server is { } server) try
            {
                var found = await server.Rooms(version);
                if (attempt != looking) return;
                if (found.Version is null || found.Version != version) rooms.Value = found.Rooms;
                version = found.Version;
                lost = false;
            }
            catch (Exception)
            {
                if (attempt != looking) return;
                lost = true;
            }
            await Task.Delay(TimeSpan.FromSeconds(Server is null ? 30 : lost ? 5 : version is null ? 30 : 0));
        }
    }
}

/// Plays the queue in a Sonos room: hands the songs over and passes on what the room does. The queue stays the
/// player's. Requests go out one after another, so the last command stands. On the UI thread. [second] is how
/// long a second lasts: tests have shorter ones.
public sealed class SonosPlayback(SonosRoom room, ISonosHost server, Func<Music, Task<string>> handOver, double second = 1)
{
    /// A song handed over, and its place in the player's queue.
    public sealed record Entry(string Id, int Index, Music Music);

    /// The songs after the current one that wait on the server.
    public const int Ahead = 3;
    /// Questions without an answer before it is said.
    private const int Patience = 4;

    public SonosRoom Room => room;
    /// Whether a song was put on in the room and is still Unify's there.
    public bool Loaded { get; private set; }
    public string Session { get; private set; } = "";
    public Entry? Current { get; private set; }
    /// What the room does, asked every second while a song is on; and its volume from 0 to 1, when it is not being set.
    public Action<SonosState, double?>? OnState;
    /// The server could not be reached for a while, or can be again (null).
    public Action<string?>? OnTrouble;

    private List<Entry> entries = [];
    private readonly Dictionary<string, Task<string>> handing = [];
    private readonly SemaphoreSlim line = new(1);
    /// Counts the commands given, so an answer from before the latest one is not taken for what it did.
    private int given;
    private int filling, failures;
    private int? volumeWanted;
    private long volumeSet = long.MinValue / 2;
    private bool left;

    private TimeSpan Seconds(double count) => TimeSpan.FromSeconds(count * second);

    public async void Start()
    {
        while (!left)
        {
            await Ask();
            await Task.Delay(Seconds(Loaded ? 1 : 4));
        }
    }

    /// Puts [music] on, once it is handed over. Null when another song was asked for meanwhile.
    public async Task<SonosState?> Play(Music music, int index, double position, Func<bool> isWanted)
    {
        filling++;
        entries = [];
        Loaded = false;
        var audio = await Hand(music);
        if (!isWanted()) return null;
        var entry = new Entry(Guid.NewGuid().ToString(), index, music);
        var session = Guid.NewGuid().ToString();
        (Current, Session) = (entry, session);
        var (state, _) = await Send("play", new(session, [SonosItem.Of(entry.Id, audio, music)], position));
        if (Session != session) return null;
        Loaded = true;
        return state;
    }

    /// Hands over the songs that follow, in order, each lined up as soon as it is there. One that cannot be had
    /// ends the line: the player deals with it when it gets there.
    public async void LineUp(IReadOnlyList<(int Index, Music Music)> songs)
    {
        var attempt = ++filling;
        if (!Loaded || Current is not { } first) return;
        entries = [first];
        var session = Session;
        var items = new List<SonosItem>();
        try
        {
            foreach (var (index, music) in songs.Take(Ahead))
            {
                string audio;
                try { audio = await Hand(music); }
                catch (Exception error) { Log.Note("sonos: not lined up: " + error.Message); break; }
                if (attempt != filling) return;
                var entry = new Entry(Guid.NewGuid().ToString(), index, music);
                items.Add(SonosItem.Of(entry.Id, audio, music));
                entries.Add(entry);
                await Send("upcoming", new(session, [.. items]));
                if (attempt != filling) return;
            }
            // The songs lined up before are not to follow any more, whatever comes now.
            if (items.Count == 0) await Send("upcoming", new(session, []));
        }
        catch (Exception error) { Log.Note("sonos: not lined up: " + error.Message); }
    }

    /// The song the room went on to, when it is one of those lined up.
    public Entry? Advance(string id)
    {
        var place = entries.FindIndex(entry => entry.Id == id);
        if (place < 0) return null;
        entries.RemoveRange(0, place);
        return Current = entries[0];
    }

    /// Quiet, before another song is put on.
    public void Hush() => LetGo("pause");
    /// Lets go of the song.
    public void Stop() => LetGo("stop");

    private void LetGo(string command)
    {
        filling++;
        if (!Loaded) return;
        Loaded = false;
        Tell(command);
    }

    public void Pause() => Tell("pause");
    public void Resume() => Tell("resume");
    public void Seek(double position) => Tell("seek", position);

    /// The song there is no longer Unify's.
    public void Lost()
    {
        filling++;
        Loaded = false;
    }

    /// Ends following the room.
    public void Leave()
    {
        left = true;
        OnState = null;
        OnTrouble = null;
        Stop();
    }

    /// Stops the song before the app quits.
    public void Quit()
    {
        if (!Loaded) return;
        Lost();
        server.StopNow(room.Id, Session);
    }

    /// Sets the room's volume; while a slider is dragged, only as often as the speaker follows.
    public async void SetVolume(double volume)
    {
        volumeSet = Environment.TickCount64;
        var waiting = volumeWanted is not null;
        volumeWanted = (int)Math.Round(Math.Clamp(volume, 0, 1) * 100);
        if (waiting) return;
        while (volumeWanted is { } wanted)
        {
            try { await server.Tell("volume", room.Id, new(Volume: wanted)); }
            catch (Exception error) { Log.Note("sonos: volume: " + error.Message); }
            if (volumeWanted == wanted) volumeWanted = null;
        }
        volumeSet = Environment.TickCount64;
    }

    private async void Tell(string command, double? position = null)
    {
        try
        {
            var (state, latest) = await Send(command, new(Session, Position: position));
            if (latest) Report(state);
        }
        catch (HttpFailure failure) when (failure.Status == 409)
        {
            if (Loaded) OnState?.Invoke(new(0, Session, State: "released"), null);
        }
        catch (Exception error) { OnTrouble?.Invoke(error.Message); }
    }

    /// Sends one request after those before it; also tells whether no other was given meanwhile.
    private async Task<(SonosState State, bool Latest)> Send(string command, SonosCommand body)
    {
        var number = ++given;
        await line.WaitAsync();
        try
        {
            var state = await server.Tell(command, room.Id, body);
            return (state, number == given);
        }
        finally { line.Release(); }
    }

    private async Task Ask()
    {
        var number = given;
        await line.WaitAsync();
        SonosState state;
        try { state = await server.State(room.Id); }
        catch (Exception error)
        {
            if (++failures == Patience) OnTrouble?.Invoke(error.Message);
            return;
        }
        finally { line.Release(); }
        if (failures >= Patience) OnTrouble?.Invoke(null);
        failures = 0;
        if (number == given) Report(state);
    }

    private void Report(SonosState state)
    {
        var settled = volumeWanted is null && Environment.TickCount64 - volumeSet > 2000 * second;
        OnState?.Invoke(state, settled ? state.Volume / 100.0 : null);
    }

    /// The song on the server, handed over once however often it is asked for.
    private async Task<string> Hand(Music music)
    {
        if (handing.TryGetValue(music.Id, out var running)) return await running;
        var task = handing[music.Id] = handOver(music);
        try { return await task; }
        finally { handing.Remove(music.Id); }
    }
}
