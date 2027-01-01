using System.Diagnostics;
using Avalonia.Threading;

namespace Unify;

/// The queue and the voice that plays it. On the UI thread.
public sealed class Player
{
    public static readonly Player Shared = new(AppFiles.Testing ? null : Path.Combine(AppFiles.CacheFolder("Playback"), "last-played.json"));

    private readonly State<IReadOnlyList<Music>> queue = new([]);
    private readonly State<int?> index = new(null);
    private readonly State<bool> isPlaying = new(false), isLoading = new(false), hasMusicVideo = new(false);
    private readonly State<double> position = new(0), duration = new(0);
    private readonly State<string?> message = new(null), videoId = new(null);
    private readonly State<bool?> videoChoice = new(null);
    private readonly State<IReadOnlyList<int>?> shuffleOrder = new(null);
    private readonly State<int> queued = new(0), seekCount = new(0);
    private readonly State<double> volume = new(Settings.Shared.Get("player.volume", 0.8));
    private readonly State<string?> outputDevice = new(Settings.Shared.Get<string>("player.outputDevice"));
    private readonly State<RepeatMode> repeatMode = new(Settings.Shared.Get("player.repeat", RepeatMode.Off));

    public IReadOnlyList<Music> Queue => queue.Value;
    public int? Index => index.Value;
    public bool IsPlaying => isPlaying.Value;
    public bool IsLoading => isLoading.Value;
    public double Position => position.Value;
    public double Duration => duration.Value;
    public string? Message => message.Value;
    /// The YouTube video the current track's audio comes from: at once for a YouTube Music track,
    /// once the audio is loaded for a match.
    public string? VideoId => videoId.Value;
    /// Whether that video has a music video. Asked as the track loads, not when the large player
    /// opens, so that the player slides in with its video button already in place.
    public bool HasMusicVideo => hasMusicVideo.Value;
    /// Video or cover as chosen on the large player for this track; null follows the setting.
    public bool? VideoChoice { get => videoChoice.Value; set => videoChoice.Value = value; }
    /// Counts the times playback was moved to another place in a song.
    public int SeekCount => seekCount.Value;
    /// The playlist the queue was started from, when it was one.
    public Music? Context { get; private set; }
    /// Called once for each track heard long enough to count, with the playlist it was played from.
    public Action<Music, Music?>? OnListened;
    /// Called each time a song starts: chosen, the next one, or crossfaded into.
    public Action? OnTrackStarted;
    /// The songs of the list the queue was started from, in the order its page shows them now; null
    /// when the list is not known without a request. Turning shuffle off plays the queue in this order.
    public Func<Music, IReadOnlyList<Music>?>? ListedOrder;

    /// From 0 to 1. How loud that is follows the ear rather than the number.
    public double Volume
    {
        get => volume.Value;
        set
        {
            volume.Value = Math.Clamp(value, 0, 1);
            // On Sonos it is the room's volume, and this PC's own is kept for when the music comes back.
            if (sonos is not null)
            {
                sonos.SetVolume(volume.Peek);
                return;
            }
            // During a crossfade the fade sets the voices' volumes, from this one.
            if (fading is null && Voice is not null) Voice.Volume = (float)volume.Peek;
            Settings.Shared.Set("player.volume", volume.Peek);
        }
    }

    /// The output device Unify plays through, by its name; null follows Windows' sound settings.
    /// Only Unify's sound goes there. A device that is gone is let go of (see `AudioOutputs`).
    public string? OutputDevice
    {
        get => outputDevice.Value;
        set
        {
            outputDevice.Value = value;
            Settings.Shared.Set("player.outputDevice", value);
            AudioOut.Shared.Device = value;
        }
    }

    public RepeatMode RepeatMode
    {
        get => repeatMode.Value;
        set { repeatMode.Value = value; Settings.Shared.Set("player.repeat", value); LineUp(); }
    }

    /// With shuffle on, where each song of the queue stood before it was shuffled.
    public IReadOnlyList<int>? ShuffleOrder => shuffleOrder.Value;
    /// How many songs right after the current one were added with Add to Queue and are still to come.
    /// Songs added later go after them; the rest of the list follows them all.
    public int Queued => queued.Value;
    public bool IsShuffled => ShuffleOrder is not null;

    public Music? Current => Index is { } at && at < Queue.Count ? Queue[at] : null;
    /// Whether Next leads anywhere: to the next track, or back to the first with Repeat All.
    public bool HasNext => Index is { } at && RepeatMode.Following(at, Queue.Count, automatic: false) is not null;

    /// The voice of the current track, once it is loaded. A crossfade hands the current track to another
    /// voice, so whatever follows the audio asks for this each time rather than keeping it.
    public AudioVoice? Voice { get; private set; }
    public SignalMeter Meter { get; } = new();

    /// Plays the queue in a Sonos room instead of a voice, while one is chosen.
    private SonosPlayback? sonos;
    /// The Sonos room chosen, as it was then.
    private readonly State<SonosRoom?> chosenRoom = new(null);
    /// The Sonos room the music plays in, with those grouped with it now; null for this PC.
    public SonosRoom? SonosRoom => chosenRoom.Value is { } chosen ? Sonos.Shared.Rooms.FirstOrDefault(room => room.Holds(chosen.Id)) ?? chosen : null;
    /// This PC's volume while the slider has the room's.
    private double volumeHere;
    /// Whether the current song is loaded, here or in the Sonos room, and not only shown.
    private bool IsLoaded => sonos?.Loaded ?? Voice is not null;

    private sealed record Standby(int Index, Music Music, AudioVoice Voice, string? VideoId);

    /// The next track, made ready in a voice of its own as the current one nears its end.
    private Standby? standby;
    /// The next track as last made ready or tried: one that cannot be prepared is not asked for again.
    private (int Index, Music Music)? standbyTried;
    private int preparing;
    /// The track fading out under the next one.
    private AudioVoice? fading;
    /// Where the restored song starts when Play loads it: the point it stopped at when the app quit,
    /// or wherever the slider was moved to since.
    private (int Index, double Seconds)? resumeAt;
    /// Where the last played song is kept between launches; null under tests.
    private readonly string? resumeFile;
    private readonly DispatcherTimer timer;
    private int generation, seeks;
    private bool listened, seeking;

    public Player(string? resumeFile = null)
    {
        this.resumeFile = resumeFile;
        AudioOut.Shared.Device = outputDevice.Peek;
        timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(0.25) };
        timer.Tick += (_, _) => Tick();
        if (resumeFile is not null && PlaybackResume.Read(resumeFile) is { } saved) Restore(saved);
    }

    // Picking up where it stopped

    /// The song playing (or paused) now and where it is, for the next launch; null with nothing queued.
    public PlaybackResume? ResumeState()
    {
        if (Index is not { } at || at >= Queue.Count) return null;
        var seconds = Voice?.Position ?? (resumeAt is { } resume && resume.Index == at ? resume.Seconds : Position);
        return new(Queue, at, Math.Max(0, seconds), Context, ShuffleOrder, Queued > 0 ? Queued : null);
    }

    /// Shows [saved]'s song paused where it stopped, without loading it: Play does that. Whatever
    /// played before stops.
    public void Restore(PlaybackResume saved)
    {
        if (saved.Current() is not { } music) return;
        generation++;
        sonos?.Stop();
        Leave();
        isLoading.Value = false;
        queue.Value = saved.Queue;
        index.Value = saved.Index;
        Context = saved.Context;
        shuffleOrder.Value = saved.ShuffleOrder is { } order && QueueShuffle.IsValid(order, saved.Queue.Count) ? order : null;
        queued.Value = Math.Clamp(saved.Queued ?? 0, 0, saved.Queue.Count - saved.Index - 1);
        duration.Value = music.DurationMs / 1000.0;
        position.Value = duration.Peek > 0 ? Math.Min(saved.Position, duration.Peek) : saved.Position;
        resumeAt = (saved.Index, position.Peek);
    }

    /// Keeps the song and where it stopped, or forgets them when nothing is queued.
    public void SaveResume()
    {
        if (resumeFile is null) return;
        if (ResumeState() is { } state) AppFiles.Write(resumeFile, state);
        else AppFiles.TryDelete(resumeFile);
    }

    // Controls

    /// Plays [tracks] from [start]; [shuffled] plays them in a random order instead, from a random
    /// song, with shuffle on so that turning it off brings the order back.
    public void Play(IReadOnlyList<Music> tracks, int start, Music? context = null, bool shuffled = false)
    {
        var playable = tracks.Where(track => track.Kind == MusicKind.Track).ToList();
        if (playable.Count == 0) return;
        Context = context;
        queued.Value = 0;
        if (shuffled)
        {
            var order = QueueShuffle.Order(playable.Count, Random.Shared.Next(playable.Count));
            queue.Value = QueueShuffle.Apply(order, playable)!;
            shuffleOrder.Value = order;
            Load(0);
            return;
        }
        // The very place chosen: a song can be in a list twice.
        var place = start >= 0 && start < tracks.Count && tracks[start].Kind == MusicKind.Track ? tracks.Take(start).Count(track => track.Kind == MusicKind.Track) : 0;
        queue.Value = playable;
        shuffleOrder.Value = null;
        Load(place);
    }

    /// Turns shuffle on or off for the queue playing. On, the current song stays and the others
    /// follow it at random; off, the queue goes back to the order its list's page shows now (or to
    /// the order it was started in, when that list is not known), still at the current song.
    public void ToggleShuffle()
    {
        if (Index is not { } at || at >= Queue.Count) return;
        // The songs added with Add to Queue stay right after the current one either way.
        var added = Enumerable.Range(at + 1, Math.Min(Queued, Queue.Count - at - 1)).ToList();
        int now;
        if (ShuffleOrder is { } order)
        {
            if (QueueShuffle.Unshuffle(Queue, order) is not { } original) return;
            var kept = added.Select(place => order[place]).ToList();
            var arranged = Context is not null && ListedOrder?.Invoke(Context) is { } listed
                ? QueueShuffle.Arrangement(original, listed) : Enumerable.Range(0, original.Count).ToList();
            arranged.RemoveAll(kept.Contains);
            now = arranged.IndexOf(order[at]);
            if (now < 0) return;
            arranged.InsertRange(now + 1, kept);
            queue.Value = arranged.Select(place => original[place]).ToList();
            shuffleOrder.Value = null;
        }
        else
        {
            if (Queue.Count <= 1) return;
            var shuffled = QueueShuffle.Order(Queue.Count, at, added);
            queue.Value = QueueShuffle.Apply(shuffled, Queue)!;
            shuffleOrder.Value = shuffled;
            now = 0;
        }
        // The song plays on; only its place in the queue changes, and with it what comes next.
        if (resumeAt is { } resume && resume.Index == at) resumeAt = (now, resume.Seconds);
        index.Value = now;
        DropStandby();
        LineUp();
    }

    /// Plays [songs] after the current one, after those added before them, and before the rest of the
    /// list. With nothing queued they become the queue, waiting for Play.
    public void AddToQueue(IEnumerable<Music> songs)
    {
        var tracks = songs.Where(song => song.Kind == MusicKind.Track).ToList();
        if (tracks.Count == 0) return;
        if (Index is not { } at || at >= Queue.Count)
        {
            Restore(new(tracks, 0, 0, null));
            return;
        }
        var place = Math.Min(at + 1 + Queued, Queue.Count);
        // Shuffled, they stand at the end of the order the list had: turning shuffle off keeps
        // them after the current song all the same.
        if (ShuffleOrder is { } order)
            shuffleOrder.Value = [.. order.Take(place), .. Enumerable.Range(order.Count, tracks.Count), .. order.Skip(place)];
        queue.Value = [.. Queue.Take(place), .. tracks, .. Queue.Skip(place)];
        queued.Value += tracks.Count;
        // A next song made ready for a crossfade is no longer the next one.
        DropStandby();
        LineUp();
    }

    /// The songs added with Add to Queue still waiting when playback moves from [index] to [position]: counted
    /// down as playback moves on to them; going anywhere else leaves none of them waiting next.
    public static int QueuedAfter(int queued, int index, int position) => position == index ? queued : position == index + 1 ? Math.Max(queued - 1, 0) : 0;

    /// Plays the song restored from the last launch, from where it stopped. Nothing happens if a
    /// song is already loaded or loading, or nothing was restored.
    public void PlayRestored()
    {
        if (!IsLoaded && !IsLoading && Index is { } at && at < Queue.Count) Load(at);
    }

    public void TogglePlayPause()
    {
        if (IsPlaying || (sonos is not null && IsLoading)) Pause(); else Resume();
    }

    public void Resume()
    {
        if (!IsLoaded) { PlayRestored(); return; }
        if (sonos is not null)
        {
            SetPlaying(true);
            sonos.Resume();
            return;
        }
        // A song that failed or played to the end of the queue starts again.
        if (failed) { Load(Index!.Value, position.Peek); return; }
        if (finished) { finished = false; Seek(0); }
        Voice!.Play();
        isPlaying.Value = true;
        timer.Start();
    }

    public void Pause()
    {
        if (sonos is not null)
        {
            if (sonos.Loaded) sonos.Pause();
            else if (IsLoading)
            {
                // Not put on yet: it is not, once it is handed over.
                generation++;
                isLoading.Value = false;
                resumeAt = (Index!.Value, position.Peek);
            }
            SetPlaying(false);
            return;
        }
        EndCrossfade();
        Voice?.Pause();
        isPlaying.Value = false;
    }

    private bool failed, finished;

    public void Next()
    {
        if (Index is { } at && RepeatMode.Following(at, Queue.Count, automatic: false) is { } following) Load(following);
    }

    public void CycleRepeat() => RepeatMode = RepeatMode.Cycled();

    /// Past the first three seconds, back to the start of the song; otherwise the song before.
    public void Previous()
    {
        if (Index is not { } at) return;
        if (Position > 3 || at == 0) Seek(0); else Load(at - 1);
    }

    public void Seek(double seconds)
    {
        if (!IsLoaded)
        {
            // Not loaded, or on its way: it starts from there.
            if (Index is not { } at) return;
            resumeAt = (at, seconds);
            position.Value = seconds;
            return;
        }
        if (sonos is not null)
        {
            position.Value = seconds;
            seekCount.Value++;
            sonos.Seek(seconds);
            return;
        }
        EndCrossfade();
        finished = false;
        var attempt = ++seeks;
        seeking = true;
        position.Value = seconds;
        seekCount.Value++;
        // A later seek or a new track supersedes this one.
        Voice!.Seek(seconds, () => Reaction.Post(() => { if (attempt == seeks) seeking = false; }));
    }

    public void Jump(int place) { if (place >= 0 && place < Queue.Count) Load(place); }

    // Loading

    /// Lets go of the song playing and everything known of it.
    private void Leave()
    {
        seeks++;
        seeking = failed = finished = listened = false;
        resumeAt = null;
        message.Value = null;
        videoId.Value = null;
        hasMusicVideo.Value = false;
        videoChoice.Value = null;
        EndCrossfade();
        DropStandby();
        Voice?.Dispose();
        Voice = null;
        isPlaying.Value = false;
    }

    private async void Load(int place, double? from = null)
    {
        var attempt = ++generation;
        if (resumeAt is { } resume && resume.Index == place) from ??= resume.Seconds;
        Leave();
        if (Index is { } before) queued.Value = QueuedAfter(Queued, before, place);
        index.Value = place;
        var music = Queue[place];
        position.Value = from ?? 0;
        duration.Value = music.DurationMs / 1000.0;
        isLoading.Value = true;
        if (from is { } start && sonos is null) resumeAt = (place, start);
        OnTrackStarted?.Invoke();
        if (sonos is { } room)
        {
            LoadOn(room, music, place, from ?? 0, attempt);
            return;
        }
        // A YouTube Music track's video is the track itself: known before its audio is, so the
        // picture can load alongside.
        if (music.Id.StartsWith(YouTubeIds.Track)) Learn(music.Id[YouTubeIds.Track.Length..], attempt);
        try
        {
            var prepared = await PlaybackSource.Prepare(music);
            if (attempt != generation)
            {
                prepared.Dispose();
                return;
            }
            if (prepared.VideoId is { } id && id != videoId.Peek) Learn(id, attempt);
            isLoading.Value = false;
            Take(prepared.Voice(Meter));
            Voice!.Volume = (float)Volume;
            if (resumeAt is { } wanted && wanted.Index == place && wanted.Seconds >= 1) Seek(wanted.Seconds);
            resumeAt = null;
            Voice.Play();
            isPlaying.Value = true;
        }
        catch (Exception error) { NotPlayable(error, place, attempt); }
    }

    private async void NotPlayable(Exception error, int place, int attempt)
    {
        if (attempt != generation) return;
        isLoading.Value = false;
        if (sonos is not null) SetPlaying(false);
        message.Value = error.Message;
        Log.Note("not playable: " + error.Message);
        // An unplayable track is skipped. Not when YouTube refuses this connection: the next tracks would be
        // refused too, each at the cost of more requests. Nor when it is the Sonos server that fails, which is no
        // fault of the song. Only forward: with Repeat All, a queue of tracks that all fail would go round for ever.
        if (place + 1 >= Queue.Count || (error as YouTubeFailure)?.Status == YouTubeFailure.BotCheck || (sonos is not null && error is HttpFailure)) return;
        await Task.Delay(1500);
        if (attempt == generation) Next();
    }

    // Sonos

    /// Plays in a Sonos room from now on, or on this PC again (null). The song goes on there from where it is,
    /// or stays paused.
    public void PlayOn(SonosRoom? room)
    {
        if (room?.Id == SonosRoom?.Id) return;
        if (room is null) MoveTo(null);
        else if (Sonos.Shared.Server is { } server) MoveTo(new(room, server, music => SonosAudio.HandOver(music, server)));
    }

    public void MoveTo(SonosPlayback? playback)
    {
        var state = ResumeState();
        var goesOn = IsPlaying || IsLoading;
        if (sonos is null) volumeHere = volume.Peek;
        sonos?.Leave();
        // The song leaves the voice, or the room before.
        if (state is not null) Restore(state); else Leave();
        sonos = playback;
        chosenRoom.Value = playback?.Room;
        if (playback is null)
        {
            volume.Value = volumeHere;
            Platform.KeepsRunning = false;
        }
        else
        {
            playback.OnState = Follow;
            playback.OnTrouble = trouble =>
            {
                message.Value = trouble;
                if (trouble is not null) SetPlaying(false);
            };
            playback.Start();
        }
        if (goesOn && Index is { } at) Load(at);
    }

    /// Stops the Sonos room as Unify quits: nothing would hand it the songs that follow.
    public void LeaveSonos() => sonos?.Quit();

    private async void LoadOn(SonosPlayback room, Music music, int place, double start, int attempt)
    {
        // Quiet at once, as on this PC: the next song may take a moment to be handed over.
        room.Hush();
        SetPlaying(false);
        try
        {
            if (await room.Play(music, place, start, () => attempt == generation && room == sonos) is not { } state) return;
            // Paused, or another song chosen, just as it was put on.
            if (attempt != generation || room != sonos)
            {
                room.Hush();
                return;
            }
            isLoading.Value = false;
            SetPlaying(true);
            Follow(state, null);
            // The slider can have been moved while the song was on its way.
            if (resumeAt is { } wanted && wanted.Index == place)
            {
                resumeAt = null;
                Seek(wanted.Seconds);
            }
            LineUp();
        }
        catch (Exception error)
        {
            if (room == sonos) NotPlayable(error, place, attempt);
        }
    }

    /// Hands the Sonos room the songs that follow the current one.
    private void LineUp()
    {
        if (sonos is not { Loaded: true } || Index is not { } place) return;
        var songs = new List<(int, Music)>();
        while (songs.Count < SonosPlayback.Ahead && RepeatMode.Following(place, Queue.Count, automatic: true) is { } following)
        {
            place = following;
            songs.Add((place, Queue[place]));
        }
        sonos.LineUp(songs);
    }

    /// Takes over what the Sonos room does: also when it was paused, or its volume changed, from elsewhere.
    private void Follow(SonosState state, double? loudness)
    {
        if (sonos is null) return;
        if (loudness is { } loud) volume.Value = loud;
        if (!sonos.Loaded) return;
        if (state.Session != sonos.Session || state.State is null or "released")
        {
            // Something else plays there now; Play takes the room back.
            sonos.Lost();
            if (Index is { } at) resumeAt = (at, position.Peek);
            SetPlaying(false);
            return;
        }
        if (state.Item is { } item && item != sonos.Current?.Id)
        {
            // A song lined up before the queue changed has started meanwhile: the right one instead.
            if (sonos.Advance(item) is not { } entry || entry.Index >= Queue.Count || Queue[entry.Index] != entry.Music)
            {
                TrackEnded();
                return;
            }
            queued.Value = QueuedAfter(Queued, Index!.Value, entry.Index);
            index.Value = entry.Index;
            message.Value = null;
            listened = false;
            videoChoice.Value = null;
            position.Value = 0;
            duration.Value = entry.Music.DurationMs / 1000.0;
            seekCount.Value++;
            OnTrackStarted?.Invoke();
            LineUp();
        }
        if (state.Duration is > 0) duration.Value = state.Duration.Value;
        if (state.Position is { } seconds)
        {
            // Moved from elsewhere.
            if (Math.Abs(seconds - position.Peek) > 3) seekCount.Value++;
            position.Value = seconds;
        }
        switch (state.State)
        {
            case "playing":
                SetPlaying(true);
                CountListening();
                break;
            case "paused": SetPlaying(false); break;
            case "ended":
                sonos.Lost();
                SetPlaying(false);
                TrackEnded();
                break;
            case "failed":
                sonos.Lost();
                SetPlaying(false);
                message.Value = "The Sonos speaker could not play this song.";
                break;
        }
    }

    private void SetPlaying(bool playing)
    {
        isPlaying.Value = playing;
        Platform.KeepsRunning = sonos is not null && (playing || isLoading.Peek);
    }

    /// Makes [voice] the current track's and follows it.
    private void Take(AudioVoice voice)
    {
        Voice = voice;
        voice.Ended += () => Reaction.Post(() => { if (voice == Voice) TrackEnded(); });
        voice.Failed += reason => Reaction.Post(() =>
        {
            if (voice != Voice) return;
            failed = true;
            isPlaying.Value = false;
            message.Value = "This track could not be played: " + reason;
        });
        timer.Start();
    }

    /// The track played to its end: the next one starts, the same one again, or playback stops.
    private void TrackEnded()
    {
        if (Index is not { } at || RepeatMode.Following(at, Queue.Count, automatic: true) is not { } following)
        {
            isPlaying.Value = false;
            finished = true;
            return;
        }
        if (following != at || sonos is not null) { Load(following); return; }
        // The same song plays again from its start, without loading it anew; it counts as heard again.
        listened = false;
        Seek(0);
        Voice!.Play();
    }

    private async void Learn(string id, int attempt)
    {
        videoId.Value = id;
        try
        {
            var found = await YouTubeMusic.Shared.HasMusicVideo(id);
            if (attempt == generation) hasMusicVideo.Value = found;
        }
        catch { }
    }

    private void Tick()
    {
        if (Voice is not { } voice) { timer.Stop(); return; }
        if (voice.Duration > 0) duration.Value = voice.Duration;
        if (!seeking) position.Value = voice.Position;
        ConsiderCrossfade();
        if (voice.Playing) CountListening();
        if (!isPlaying.Peek && !seeking && fading is null) timer.Stop();
    }

    private void CountListening()
    {
        if (listened || position.Peek < ListenThreshold(duration.Peek) || Current is not { } current) return;
        listened = true;
        OnListened?.Invoke(current, Context);
    }

    /// How far into a track it counts as heard: ten seconds, or half of a very short one.
    public static double ListenThreshold(double duration) => duration > 0 ? Math.Min(10, duration / 2) : 10;

    // Crossfade

    /// How many seconds the end of a song and the start of the next overlap, as set in Settings.
    public static double CrossfadeSeconds => Math.Clamp(Settings.Shared.Get<double>(Preferences.Crossfade), 0, 12);

    /// Near the end of a song that another follows: the next one is made ready in time, then faded
    /// in as this one fades out. Not for Repeat One, nor for a song too short to overlap.
    private void ConsiderCrossfade()
    {
        var overlap = CrossfadeSeconds;
        if (overlap <= 0 || fading is not null || seeking || IsLoading || Voice?.Playing != true || Index is not { } at
            || RepeatMode.Following(at, Queue.Count, automatic: true) is not { } following || following == at || Duration <= overlap * 2 + 2) return;
        var remaining = Duration - Position;
        if (remaining <= overlap + 20 && standbyTried != (following, Queue[following])) PrepareStandby(following);
        if (remaining <= overlap && standby is { } ready && ready.Index == following && ready.Music == Queue[following] && ready.Voice.Ready)
            StartCrossfade(ready, Math.Max(remaining, 0.5));
    }

    private async void PrepareStandby(int place)
    {
        var attempt = ++preparing;
        var music = Queue[place];
        standbyTried = (place, music);
        try
        {
            var prepared = await PlaybackSource.Prepare(music);
            if (attempt != preparing) { prepared.Dispose(); return; }
            standby?.Voice.Dispose();
            // Decoded from now on, it reads ahead while the current song plays on.
            standby = new(place, music, prepared.Voice(Meter), prepared.VideoId);
            standby.Voice.Volume = 0;
        }
        catch { }
    }

    private void DropStandby()
    {
        preparing++;
        standbyTried = null;
        standby?.Voice.Dispose();
        standby = null;
    }

    /// The next song becomes the current one at once, in its own voice, and the two are crossed
    /// over [seconds] with equal-power curves, so the sum stays as loud as either.
    private async void StartCrossfade(Standby next, double seconds)
    {
        standby = null;
        var outgoing = Voice!;
        Voice = null;
        var attempt = ++generation;
        Leave();
        fading = outgoing;
        queued.Value = QueuedAfter(Queued, Index!.Value, next.Index);
        index.Value = next.Index;
        position.Value = 0;
        duration.Value = next.Music.DurationMs / 1000.0;
        OnTrackStarted?.Invoke();
        if (next.VideoId is { } id) Learn(id, attempt);
        Take(next.Voice);
        next.Voice.Volume = 0;
        next.Voice.Play();
        isPlaying.Value = true;
        var clock = Stopwatch.StartNew();
        while (true)
        {
            await Task.Delay(30);
            if (fading != outgoing) return;
            var progress = Math.Min(clock.Elapsed.TotalSeconds / seconds, 1);
            next.Voice.Volume = (float)(volume.Peek * Math.Sin(progress * Math.PI / 2));
            outgoing.Volume = (float)(volume.Peek * Math.Cos(progress * Math.PI / 2));
            if (progress >= 1) break;
        }
        EndCrossfade();
    }

    /// Stops the song fading out, if one is, and gives the current one its full volume.
    private void EndCrossfade()
    {
        if (fading is null) return;
        fading.Dispose();
        fading = null;
        if (Voice is not null) Voice.Volume = (float)volume.Peek;
    }

    /// Whether two songs overlap right now.
    public bool Crossfading => fading is not null;
}
