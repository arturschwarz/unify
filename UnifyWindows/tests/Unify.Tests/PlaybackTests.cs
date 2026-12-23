namespace Unify.Tests;

/// Songs played through the PC's sound device, silently: the decoded signal is measured from the start,
/// after seeks and across transitions. The songs are AAC files made here.
public class PlaybackTests : FolderTest
{
    private static readonly Music Album = Playlist("local:playlist:playback-tests", "Tones");

    private Music[] Tones(params double[] seconds) => seconds.Select((length, at) =>
    {
        var song = Track("ytm:track:tone-" + at, "Tone", (int)length);
        Downloads.Shared.Adopt(Make.Tone(In(at + ".m4a"), 440 + 110 * at, length), song, Album);
        return song;
    }).ToArray();

    private static Task With(Func<Player, Task> body) => Ui.Run(async () =>
    {
        var player = Player.Shared;
        var mode = player.RepeatMode;
        player.Volume = 0;
        try { await body(player); }
        finally
        {
            player.Pause();
            player.RepeatMode = mode;
            Prefs.Crossfade.Value = 0;
            Downloads.Shared.Remove(Album.Id);
        }
    });

    [Fact]
    public Task DownloadedSongsPlayAfterASeekAndIntoTheNext() => With(async player =>
    {
        var songs = Tones(20, 20);
        player.Play(songs, 0, Album);
        await Sound.Playing(player, songs[0]);
        Assert.InRange(player.Duration, 19.8, 20.2);
        await Sound.Heard(player, "from the start");
        player.Seek(12);
        Assert.True(player.Position >= 12);
        await Sound.Heard(player, "after a seek");
        Assert.InRange(player.Position, 12.5, 15);
        player.Pause();
        await Task.Delay(300);
        player.Meter.Take();
        var held = player.Position;
        await Task.Delay(500);
        Assert.InRange(player.Position - held, -0.01, 0.01);
        Assert.Equal(0, player.Meter.Take().Samples);
        player.TogglePlayPause();
        await Sound.Heard(player, "after a pause");
        player.Seek(player.Duration - 2);
        await Sound.Playing(player, songs[1]);
        await Sound.Heard(player, "after the first ran into the second");
        player.Previous();
        await Sound.Playing(player, songs[0]);
        // The queue's end: it stops there, and Play starts the last song again.
        player.Jump(1);
        await Sound.Playing(player, songs[1]);
        player.Seek(18);
        await Sound.Until(() => !player.IsPlaying, "the queue ends");
        player.TogglePlayPause();
        await Sound.Playing(player, songs[1]);
        Assert.True(player.Position < 10);
        await Sound.Heard(player, "played again after the end");
    });

    [Fact]
    public Task RepeatOneAndRepeatAllKeepTheSoundGoing() => With(async player =>
    {
        var songs = Tones(15, 15);
        player.RepeatMode = RepeatMode.One;
        player.Play(songs, 1);
        await Sound.Playing(player, songs[1]);
        player.Seek(13);
        await Sound.Until(() => player.Position > 13.2, "the seek");
        await Sound.Until(() => player.Position is > 0.5 and < 5, "the song starts over");
        await Sound.Heard(player, "Repeat One");
        Assert.Equal(songs[1], player.Current);
        player.RepeatMode = RepeatMode.All;
        player.Seek(13);
        await Sound.Playing(player, songs[0]);
        await Sound.Heard(player, "Repeat All, back at the first song");
    });

    [Fact]
    public Task CrossfadeHandsOverBeforeTheEndWithSoundThroughout() => With(async player =>
    {
        var songs = Tones(20, 20);
        Prefs.Crossfade.Value = 4;
        player.Play(songs, 0);
        await Sound.Playing(player, songs[0]);
        player.Seek(12);
        var clock = System.Diagnostics.Stopwatch.StartNew();
        await Sound.Until(() => player.Current == songs[1], "the next song takes over");
        Assert.InRange(clock.Elapsed.TotalSeconds, 3, 5.5);
        Assert.True(player.Crossfading);
        await Sound.Heard(player, "while both songs play");
        await Sound.Until(() => !player.Crossfading, "the first song fades out");
        await Sound.Heard(player, "after the crossfade");
        Assert.True(player.IsPlaying && player.Position > 4);
    });

    [Fact]
    public Task ARestoredSongWaitsPausedThenPlaysFromWhereItStopped() => With(async player =>
    {
        var songs = Tones(20, 20);
        AppFiles.Write(In("last.json"), new PlaybackResume(songs, 1, 73.5, Album));
        var saved = PlaybackResume.Read(In("last.json"))!;
        Assert.Equal(songs, saved.Queue);
        Assert.Equal((1, 73.5, Album), (saved.Index, saved.Position, saved.Context));
        AppFiles.Write(In("last.json"), new PlaybackResume(songs, 5, 1, null));
        Assert.Null(PlaybackResume.Read(In("last.json")));

        player.Restore(new(songs, 0, 12, Album));
        Assert.Equal((songs[0], 12, false), (player.Current, player.Position, player.IsPlaying));
        Assert.Null(player.Voice);
        Assert.Equal(12, player.ResumeState()!.Position);
        player.TogglePlayPause();
        await Sound.Playing(player, songs[0]);
        Assert.InRange(player.Voice!.Position, 11.9, 14);
        await Sound.Heard(player, "resumed at 12 s");
        Assert.InRange(player.ResumeState()!.Position - player.Voice.Position, -0.3, 0.3);

        // The slider moved before Play moves the start.
        player.Restore(new(songs, 1, 3, null));
        player.Seek(15);
        Assert.Null(player.Voice);
        player.TogglePlayPause();
        await Sound.Playing(player, songs[1]);
        Assert.True(player.Voice!.Position >= 14.9);
        await Sound.Heard(player, "resumed at the slider's 15 s");
    });

    [Fact]
    public Task TheEqualizerRunsInPlaybackAndListensAreCounted() => With(async player =>
    {
        var songs = Tones(20);
        var heard = new List<(Music, Music?)>();
        player.OnListened = (track, context) => heard.Add((track, context));
        player.Play(songs, 0, Album);
        await Sound.Playing(player, songs[0]);
        await Sound.Heard(player, "flat");
        player.Meter.Take();
        await Task.Delay(700);
        var flat = player.Meter.Take().Rms;
        try
        {
            // 440 Hz lies in the 500 Hz band.
            Equalizer.Shared.SetGain(-12, 4);
            Equalizer.Shared.Enabled = true;
            await Task.Delay(500);
            player.Meter.Take();
            await Task.Delay(700);
            Assert.InRange(player.Meter.Take().Rms / flat, 0.2, 0.45);
        }
        finally { Equalizer.Shared.Enabled = false; Equalizer.Shared.Apply(EqualizerPreset.Flat); }
        player.Seek(9.5);
        await Sound.Until(() => heard.Count > 0, "ten seconds count as heard", 5);
        Assert.Equal((songs[0], Album), Assert.Single(heard));
        player.OnListened = null;
    });

    [Fact]
    public Task OutputDevices() => Ui.Run(() =>
    {
        AudioOutputs.Shared.Refresh();
        var devices = AudioOutputs.Shared.Devices;
        Assert.Equal(devices.Count, devices.Select(device => device.Name).Distinct().Count());
        Player.Shared.OutputDevice = "a device that is not there";
        AudioOutputs.Shared.Refresh();
        Assert.Null(Player.Shared.OutputDevice);
    });

    /// A picture decoded beside a clock: it starts, follows, keeps up after seeks and moves back.
    [Fact]
    public async Task APictureFollowsTheClock()
    {
        Make.FFmpeg(["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30:duration=20", "-vf", "pad=640:480:0:60", "-c:v", "libx264", "-g", "60", "-pix_fmt", "yuv420p", In("v.mp4")]);
        await Ui.Run(async () =>
        {
            var start = 0.0;
            var clock = System.Diagnostics.Stopwatch.StartNew();
            double Now() => start + clock.Elapsed.TotalSeconds;
            var ready = false;
            Avalonia.Rect? lit = null;
            using var reader = new VideoReader(new Bytes(File.ReadAllBytes(In("v.mp4"))), Now);
            reader.Ready += () => ready = true;
            reader.Measured += part => lit ??= part;
            await Sound.Until(() => ready, "the first frame");
            Assert.InRange(reader.Aspect, 1.3, 1.34);
            foreach (var place in new[] { 0.0, 14, 3 })
            {
                start = place;
                clock.Restart();
                await Sound.Until(() => reader.Current() is { } frame && Math.Abs(frame.Time - Now()) < 0.12, $"in step at {place} s");
                var shown = new HashSet<double>();
                for (var at = 0; at < 50; at++)
                {
                    var frame = reader.Current()!;
                    Assert.InRange(frame.Time - Now(), -0.2, 0.05);
                    shown.Add(frame.Time);
                    await Task.Delay(20);
                }
                Assert.True(shown.Count > 20, $"{shown.Count} frames in a second from {place} s");
            }
            Assert.Equal((0.125, 0.875), (Math.Round(lit!.Value.Y, 2) is 0.12 or 0.13 ? 0.125 : lit.Value.Y, Math.Round(lit.Value.Bottom, 2) is 0.87 or 0.88 ? 0.875 : lit.Value.Bottom));
        });
    }

    private sealed class Bytes(byte[] data) : ByteSource
    {
        public override long Length => data.Length;
        public override int Read(long offset, Span<byte> buffer, CancellationToken cancel)
        {
            var count = (int)Math.Clamp(data.Length - offset, 0, buffer.Length);
            data.AsSpan((int)offset, count).CopyTo(buffer);
            return count;
        }
    }
}
