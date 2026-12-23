namespace Unify.Tests;

/// Audio files from this PC: read with their tags, counted as downloaded, added to local playlists and
/// played from where they are.
public class LocalFilesTests : FolderTest
{
    private LocalFiles Library() => new(In("library"));
    private string Tone(string name, double seconds = 1) => Make.Tone(In(name + ".m4a"), 440, seconds);

    public override void Dispose()
    {
        Ui.Run(() =>
        {
            foreach (var folder in LocalFiles.Shared.Folders.ToList()) LocalFiles.Shared.RemoveFolder(folder.Id);
            LocalFiles.Shared.Remove(LocalFiles.Shared.All.Select(file => file.Music.Id).ToHashSet());
        }).Wait();
        base.Dispose();
    }

    [Fact]
    public Task FilesAreReadWithTheirTagsAndCover() => Ui.Run(async () =>
    {
        Make.FFmpeg(["-f", "lavfi", "-i", "color=c=red:size=64x64:d=1", "-frames:v", "1", In("cover.png")]);
        Make.FFmpeg(["-i", Tone("plain", 3), "-i", In("cover.png"), "-map", "0:a", "-map", "1:v", "-c", "copy", "-disposition:v", "attached_pic",
            "-metadata", "title=Sine Song", "-metadata", "artist=Test Artist", "-metadata", "album=Test Album", In("tagged.m4a")]);
        var files = Library();
        var added = await files.Add([In("tagged.m4a"), Tone("My Recording", 2)]);
        Assert.Empty(added.Skipped);
        Assert.Empty(added.Folders);
        var (track, plain) = (added.Tracks[0], added.Tracks[1]);
        Assert.Equal(added.Tracks.Ids().Order(), files.FilesIn(LocalFileIds.AddedFiles).Select(file => file.Music.Id).Order());
        Assert.Equal((MusicSource.File, "Sine Song", "Test Artist", "Test Album"), (track.Source, track.Title, track.Subtitle, track.Album));
        Assert.InRange(track.DurationMs, 2900, 3100);
        Assert.NotNull(await ArtworkStore.Shared.Image(track.ImageUrl!));
        Assert.Equal(("My Recording", "", null), (plain.Title, plain.Subtitle, plain.ImageUrl));
    });

    [Fact]
    public Task FoldersAreAddedSearchedAgainAndRemoved() => Ui.Run(async () =>
    {
        foreach (var name in new[] { "Album/02 Second", "Album/01 First", "Album/Disc 2/01 Deeper" }) Tone(name);
        File.WriteAllText(In("Album", "notes.txt"), "notes");
        File.WriteAllText(In("Album", "broken.mp3"), "not audio");
        var files = Library();
        var loose = Assert.Single((await files.Add([In("Album", "02 Second.m4a")])).Tracks);
        Assert.Single(files.FilesIn(LocalFileIds.AddedFiles));
        var added = await files.Add([In("Album")]);
        var id = Assert.Single(added.Folders);
        Assert.Equal("Album", files.Name(id));
        string[] Listed() => files.FilesIn(id).Select(file => file.Music.Title).ToArray();
        // In the order found: the song added on its own before keeps its place.
        Assert.Equal(["02 Second", "01 First", "01 Deeper"], Listed());
        Assert.Equal(["broken.mp3"], added.Skipped);
        Assert.Empty(files.FilesIn(LocalFileIds.AddedFiles));
        Assert.Contains(files.FilesIn(id), file => file.Music.Id == loose.Id);
        Assert.Equal([id], (await files.Add([In("Album")])).Folders);
        Assert.Equal((1, 3), (files.Folders.Count, files.All.Count));
        Assert.Equal(files.All, Library().All);

        File.Delete(In("Album", "01 First.m4a"));
        Tone("Album/03 New");
        Assert.Single(await files.Rescan(id));
        Assert.Equal(["02 Second", "01 Deeper", "03 New"], Listed());
        // A folder that cannot be found (a disk not connected) keeps its songs.
        Directory.Move(In("Album"), In("Away"));
        Assert.Empty(await files.Rescan(id));
        Assert.Equal(3, files.RemoveFolder(id).Count);
        Assert.Empty(files.All);
        Assert.True(File.Exists(In("Away", "02 Second.m4a")));
    });

    [Fact]
    public Task FilesAndFoldersInTheModel() => Ui.Run(async () =>
    {
        var model = NewModel();
        var mix = model.CreateLocalPlaylist("Mix", opening: false);
        var tracks = await model.AddLocalFiles([Tone("Sunrise Over Café"), Tone("Two")], mix.Id);
        Assert.Equal(["Sunrise Over Café", "Two"], model.Local.Playlist(mix.Id)!.Tracks.Titles());
        Assert.Equal(2, model.CachedList(SidebarItem.OfFolder(LocalFileIds.AddedFiles))!.Tracks.Count);
        Assert.Equal(["Sunrise Over Café"], (await model.Search("sunrise cafe", new HashSet<MusicSource> { MusicSource.File })).Tracks.Titles());
        Assert.Empty((await model.Search("sunrise", new HashSet<MusicSource>())).Tracks);
        Assert.True(Downloads.Shared.IsDownloaded(tracks[0].Id));
        model.RemoveLocalFiles([tracks[0]]);
        Assert.Equal(["Two"], model.Local.Playlist(mix.Id)!.Tracks.Titles());
        Assert.True(File.Exists(In("Sunrise Over Café.m4a")));

        Tone("Shared/One");
        Tone("Shared/Three");
        tracks = await model.AddLocalFiles([In("Shared")]);
        var id = Assert.Single(LocalFiles.Shared.Folders).Id;
        Assert.Equal(SidebarItem.OfFolder(id), model.Selection);
        Assert.Equal(SidebarItem.OfFolder(id), model.PageFor(model.ContextFor(SidebarItem.OfFolder(id))!));
        model.Local.Add(tracks, mix.Id);
        File.Delete(In("Shared", "One.m4a"));
        await model.RescanLocalFolder(id);
        Assert.Equal(["Two", "Three"], model.Local.Playlist(mix.Id)!.Tracks.Titles());
        model.RemoveLocalFolder(id);
        Assert.Equal(["Two"], model.Local.Playlist(mix.Id)!.Tracks.Titles());
        Assert.Equal(SidebarItem.OfFolder(LocalFileIds.AddedFiles), model.Selection);

        var manifest = new DownloadManifest { Collections = { new(Playlist("local:playlist:p"), [tracks[0], Track("ytm:track:x")]) } };
        Assert.Equal(["ytm:track:x"], manifest.Missing.Ids());
        Assert.Equal((1, 2), manifest.Progress("local:playlist:p"));
    });

    /// The kinds of file people have: each is listed and gives sound after a seek.
    [Theory, InlineData("mp3", "libmp3lame"), InlineData("flac", "flac"), InlineData("wav", "pcm_s16le"), InlineData("ogg", "libvorbis"), InlineData("opus", "libopus"), InlineData("m4a", "alac"), InlineData("aiff", "pcm_s16be")]
    public Task EveryKindOfFilePlays(string extension, string codec) => Ui.Run(async () =>
    {
        try { Make.FFmpeg(["-i", Tone("source", 20), "-c:a", codec, In("song." + extension)]); }
        catch (Xunit.Sdk.XunitException error) when (error.Message.Contains("Unknown encoder")) { Console.WriteLine($"{codec}: not in this ffmpeg"); return; }
        var track = Assert.Single((await LocalFiles.Shared.Add([In("song." + extension)])).Tracks);
        Assert.InRange(track.DurationMs, 19_800, 20_200);
        var player = Player.Shared;
        player.Volume = 0;
        player.Play([track], 0);
        await Sound.Playing(player, track);
        player.Seek(12);
        await Sound.Heard(player, extension + " after a seek");
        Assert.InRange(player.Position, 12, 15);
        player.Pause();
    });

    [Fact]
    public Task AMissingFileSaysSo() => Ui.Run(async () =>
    {
        var track = Assert.Single((await LocalFiles.Shared.Add([Tone("Gone")])).Tracks);
        File.Delete(In("Gone.m4a"));
        Assert.Contains("no longer on this PC", (await Assert.ThrowsAnyAsync<Exception>(() => PlaybackSource.Prepare(track))).Message);
    });
}
