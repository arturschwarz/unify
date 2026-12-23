using System.Text;
using System.Text.Json;

namespace Unify.Tests;

/// The library features kept on this PC, checked with hand-built files and values.
public class LibraryTests : FolderTest
{
    // CSV

    /// The bytes the Android app's `PlaylistCsv.export` writes for these tracks.
    private const string AndroidExport = "playlist,source,id,title,artists,album,duration_ms,image_url,url\r\n"
        + "\"Mix, été\",spotify,spotify:track:4uLU6hMCjMI75M1A2tKUQC,\"Never, \"\"Gonna\"\"\",Rick Astley,Whenever,213000,https://i.scdn.co/image/ab67616d0000b273abc,https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC\r\n"
        + "\"Mix, été\",youtube_music,ytm:track:dQw4w9WgXcQ,\"Line\nbreak\",Artist,,212000,,https://music.youtube.com/watch?v=dQw4w9WgXcQ\r\n"
        + "\"Mix, été\",soundcloud,sc:track:12345,Cloud,Someone,,,,\r\n"
        + "\"Mix, été\",local,local:track:12,Local,Me,,,,content://media/external/audio/media/12\r\n"
        + "\"Mix, été\",spotify,spotify:local:Artist:Album:Title:180,Title,Artist,,180000,,\r\n";

    [Fact]
    public void ImportsTheAndroidExportAndWritesTheSame()
    {
        var imported = PlaylistCsv.Read(Encoding.UTF8.GetBytes(AndroidExport), "fallback");
        Assert.Equal("Mix, été", imported.Name);
        Assert.Equal(["spotify:track:4uLU6hMCjMI75M1A2tKUQC", "ytm:track:dQw4w9WgXcQ", "sc:track:12345"], imported.Tracks.Ids());
        Assert.Equal(2, imported.Skipped);
        Assert.Equal(new Music("spotify:track:4uLU6hMCjMI75M1A2tKUQC", "Never, \"Gonna\"", "Rick Astley", MusicKind.Track, "https://i.scdn.co/image/ab67616d0000b273abc", 213_000, "Whenever"), imported.Tracks[0]);
        Assert.Equal("Line\nbreak", imported.Tracks[1].Title);
        var written = PlaylistCsv.Write(imported.Name, imported.Tracks);
        Assert.Equal(string.Join("\r\n", AndroidExport.Split("\r\n").Take(4)) + "\r\n", written);
        var again = PlaylistCsv.Read(written, "x");
        Assert.Equal(imported.Tracks, again.Tracks);
        Assert.Equal(0, again.Skipped);
    }

    [Fact]
    public void ExportLinksAudioFilesToWhereTheyAre()
    {
        var written = PlaylistCsv.Write("Mine", [new("file:track:abc", " Demo ", "Me", MusicKind.Track, DurationMs: 1000)], _ => "/Users/me/Music/Demo Song.m4a");
        Assert.Equal("Mine,local,file:track:abc,\" Demo \",Me,,1000,,file:///Users/me/Music/Demo%20Song.m4a", written.Split("\r\n")[1]);
    }

    [Fact]
    public void ImportReadsOtherLineEndingsAndRefusesForeignFiles()
    {
        var unix = PlaylistCsv.Read("\uFEFFTitle,ID,image_url\nSong,ytm:track:abc,http://insecure/a.jpg\n\n", "File name");
        Assert.Equal("File name", unix.Name);
        Assert.Null(Assert.Single(unix.Tracks).ImageUrl);
        Assert.Equal([["a", "b"], ["c", "d\r\ne"]], PlaylistCsv.Parse("a,b\r\nc,\"d\r\ne\"\r\n"));
        Assert.Equal("This file is not an exported playlist.", Assert.ThrowsAny<Exception>(() => PlaylistCsv.Read("name,artist\nA,B\n", "x")).Message);
        Assert.ThrowsAny<Exception>(() => PlaylistCsv.Read("", "x"));
        Assert.ThrowsAny<Exception>(() => PlaylistCsv.Read("id,title\nspotify:album:x,Album\nsc:track:nope,Bad\nytm:track:,Empty\n", "x"));
        Assert.ThrowsAny<Exception>(() => PlaylistCsv.Read([0xff, 0xfe, 0x00], "x"));
    }

    // Local playlists

    [Fact]
    public void LocalPlaylistsAreKeptOnDisk()
    {
        var store = new LocalPlaylists(In("p.json"));
        var added = store.Add("Essentials", [Track("ytm:track:a"), Track("ytm:track:b")]);
        Assert.Equal((MusicSource.Local, "2 songs"), (added.Music.Source, added.Music.Subtitle));
        store.Add([Track("ytm:track:b"), Track("spotify:track:c"), Track("spotify:track:c")], added.Id);
        Assert.Equal(["ytm:track:a", "ytm:track:b", "spotify:track:c"], store.Playlist(added.Id)!.Tracks.Ids());
        store.Remove(["ytm:track:a", "sc:track:9"], added.Id);
        Assert.Equal(["ytm:track:b", "spotify:track:c"], new LocalPlaylists(In("p.json")).Playlist(added.Id)!.Tracks.Ids());
        store.Remove(added.Id);
        Assert.Empty(new LocalPlaylists(In("p.json")).All);
        File.WriteAllText(In("p.json"), "not json");
        new LocalPlaylists(In("p.json")).Add("New", []);
        Assert.Equal("not json", File.ReadAllText(In("p.json.unreadable")));
    }

    [Fact]
    public Task RemovingRowsFollowsThePagesOrder() => Ui.Run(() =>
    {
        var model = NewModel();
        var id = model.Local.Add("Essentials", [Track("a", "Max"), Track("b", "Zed"), Track("a", "Max"), Track("c", "Ann")]).Id;
        string[] Now() => model.Local.Playlist(id)!.Tracks.Ids();
        var page = SidebarItem.Of(model.Local.Playlist(id)!.Music);
        // The second "a" only: the first copy stays.
        model.RemoveRows([2], id);
        Assert.Equal(["a", "b", "c"], Now());
        model.SetOrder(TrackOrder.By(TrackColumn.Artist, true), page);
        Assert.Equal(["c", "a", "b"], model.CachedList(page)!.Ordered(model.Order(page)).Ids());
        model.RemoveRows([1], id);
        Assert.Equal(["b", "c"], Now());
        model.SetOrder(TrackOrder.RecentlyAdded, page);
        model.RemoveRows([0], id);
        Assert.Equal(["b"], Now());
        model.SetOrder(TrackOrder.Original, page);
        Assert.Equal(page, SidebarItem.Of(model.Local.Playlist(id)!.Music));
    });

    [Fact]
    public Task RemovingSongsFoundBySearchTakesOutThoseSongs() => Ui.Run(() =>
    {
        var model = NewModel();
        Music[] songs = [new("ytm:track:a", "Café del Mar", "Energy 52", MusicKind.Track), new("ytm:track:b", "Blinding Lights", "The Weeknd", MusicKind.Track, Album: "After Hours"), new("ytm:track:c", "Save Your Tears", "The Weeknd", MusicKind.Track, Album: "After Hours")];
        Assert.Equal([0, 1, 2], TrackSearch.Places(songs, "  "));
        Assert.Equal([0], TrackSearch.Places(songs, "cafe"));
        Assert.Equal([1, 2], TrackSearch.Places(songs, "WEEKND"));
        Assert.Equal([1, 2], TrackSearch.Places(songs, "after hours"));
        Assert.Equal([2], TrackSearch.Places(songs, "weeknd tears"));
        Assert.Empty(TrackSearch.Places(songs, "nothing like this"));
        var playlist = model.CreateLocalPlaylist("Mix", songs, opening: false);
        var page = SidebarItem.Of(playlist.Music);
        model.SetOrder(TrackOrder.Reversed, page);
        var ordered = model.CachedList(page)!.Ordered(model.Order(page));
        model.RemoveRows([TrackSearch.Places(ordered, "blinding")[0]], playlist.Id);
        Assert.Equal(["Café del Mar", "Save Your Tears"], model.Local.Playlist(playlist.Id)!.Tracks.Titles());
        model.SetOrder(TrackOrder.Original, page);
    });

    // Pages

    [Fact]
    public Task BackReturnsToEachPageLeftAndPassesOverPagesGone() => Ui.Run(() =>
    {
        var model = NewModel();
        var mix = model.Local.Add("Mix", [Track("a")]);
        var gone = model.Local.Add("Gone", [Track("b")]);
        Assert.False(model.CanGoBack);
        model.Open(SidebarItem.Of(mix.Music));
        model.Open(SidebarItem.Of(gone.Music));
        model.Open(SidebarItem.Search);
        model.OpenArtist("Adele", Track("c"));
        model.Open(SidebarItem.Of(new ArtistRef("adele")));
        model.GoBack();
        Assert.Equal(SidebarItem.Search, model.Selection);
        model.RemoveLocalPlaylist(gone.Id);
        model.GoBack();
        Assert.Equal(SidebarItem.Of(mix.Music), model.Selection);
        model.GoBack();
        Assert.Equal(SidebarItem.Home, model.Selection);
        Assert.False(model.CanGoBack);
        model.GoBack();
        Assert.Equal(SidebarItem.Home, model.Selection);
    });

    [Fact]
    public Task BackFromTheSearchClearsIt() => Ui.Run(() =>
    {
        var model = NewModel();
        var mix = model.Local.Add("Mix", [Track("a")]);
        model.Open(SidebarItem.Of(mix.Music));
        model.SearchQuery = "adele";
        model.Open(SidebarItem.Search);
        model.OpenArtist("Adele", Track("b"));
        model.GoBack();
        Assert.Equal((SidebarItem.Search, "adele", 0), (model.Selection, model.SearchQuery, model.SearchResets));
        model.GoBack();
        Assert.Equal((SidebarItem.Of(mix.Music), "", 1), (model.Selection, model.SearchQuery, model.SearchResets));
    });

    [Fact]
    public Task PlaylistsAreMadeRenamedAndOpened() => Ui.Run(() =>
    {
        var model = NewModel();
        var named = model.CreateLocalPlaylist("  Road Trip ");
        Assert.Equal("Road Trip", named.Name);
        Assert.Equal(SidebarItem.Of(named.Music), model.Selection);
        Assert.Equal("New Playlist", model.CreateLocalPlaylist(" ").Name);
        model.RenameLocalPlaylist(named.Id, "  Summer  ");
        model.RenameLocalPlaylist(named.Id, "   ");
        Assert.Equal("Summer", new LocalPlaylists(In("playlists.json")).Playlist(named.Id)!.Name);
        var before = model.Selection;
        Assert.Equal(["a", "b"], model.CreateLocalPlaylist("Mix", [Track("a"), Track("b"), Track("a")], opening: false).Tracks.Ids());
        Assert.Equal(before, model.Selection);
    });

    [Fact]
    public Task ImportingFiles() => Ui.Run(async () =>
    {
        var model = NewModel();
        File.WriteAllText(In("Mix.csv"), AndroidExport);
        File.WriteAllText(In("other.csv"), "a,b\n1,2\n");
        model.ImportPlaylists([In("Mix.csv")]);
        var playlist = Assert.Single(model.Local.All);
        var page = SidebarItem.Of(playlist.Music);
        Assert.Equal(page, model.Selection);
        Assert.Equal("Imported With Exceptions", model.Notice?.Title);
        Assert.Equal(playlist.Tracks, (await model.TrackListOf(page)).Tracks);
        Assert.Equal(playlist.Music, model.ContextFor(page));
        Assert.True(model.CanOpen(playlist.Music));
        model.RemoveLocalPlaylist(playlist.Id);
        Assert.Equal(SidebarItem.Home, model.Selection);
        Assert.False(model.CanOpen(playlist.Music));
        model.ImportPlaylists([In("other.csv")]);
        Assert.Equal(new Notice("Import Failed", "other.csv: This file is not an exported playlist."), model.Notice);
    });

    [Fact]
    public Task PagesOfPlaylistsAndArtists() => Ui.Run(() =>
    {
        var model = NewModel();
        Assert.Equal(SidebarItem.SpotifyLiked, model.PageFor(Playlist("spotify:liked")));
        Assert.Equal(SidebarItem.SoundCloudLikes, model.PageFor(Playlist("sc:likes")));
        Assert.Equal(SidebarItem.Of(new ArtistRef("Adele")), model.PageFor(new("history:artist:adele", "Adele", "", MusicKind.Artist)));
        var spotify = model.PageFor(new("spotify:artist:4dpARuHxo51G3z768sgnrY", "Adele", "Artist", MusicKind.Artist));
        Assert.Equal(SidebarItem.Of(new ArtistRef("adele")), spotify);
        Assert.Equal("spotify:artist:4dpARuHxo51G3z768sgnrY", spotify.Artist!.SpotifyId);
        Assert.False(SidebarItem.Home.IsCollection);
        Assert.True(SidebarItem.SpotifyLiked.IsCollection);
        bool Mix(string title, string owner) => HomePicks.IsSpotifyMix(new("spotify:playlist:x", title, "", MusicKind.Playlist, Owner: owner));
        Assert.True(Mix("Daily Mix 1", "spotify") && Mix("Discover Weekly", "spotify"));
        Assert.False(Mix("Today's Top Hits", "spotify") || Mix("My Mix", "someone"));
        Assert.Equal(["Good Morning", "Good Afternoon", "Good Evening"], new[] { 8, 13, 2 }.Select(HomePicks.Greeting));
    });

    [Fact]
    public Task TheLibraryIsKeptForTheNextLaunch() => Ui.Run(() =>
    {
        NewModel().SpotifyPlaylists = [Playlist("spotify:playlist:p")];
        Assert.Equal(["spotify:playlist:p"], NewModel().SpotifyPlaylists.Ids());
    });

    // Sorting

    [Fact]
    public void ListOrders()
    {
        var list = new TrackList(new[] { "a", "b", "c", "d", "e" }.Select(id => Track(id)).ToList(), [Make.At(10), Make.At(30), null, Make.At(30), Make.At(20)]);
        Assert.Equal(["b", "d", "e", "a", "c"], list.Ordered(TrackOrder.RecentlyAdded).Ids());
        Assert.Equal(["e", "d", "c", "b", "a"], list.Ordered(TrackOrder.Reversed).Ids());
        Music[] three = [Track("a"), Track("b"), Track("c")];
        Assert.Equal(["c", "b", "a"], new TrackList(three).Ordered(TrackOrder.RecentlyAdded).Ids());
        Assert.Equal(["a", "b", "c"], new TrackList(three, NewestFirst: true).Ordered(TrackOrder.RecentlyAdded).Ids());
        foreach (var order in TrackOrder.ListOrders.Concat(Enum.GetValues<TrackColumn>().SelectMany(column => new[] { TrackOrder.By(column, true), TrackOrder.By(column, false) })))
            Assert.Equal(order, TrackOrder.Parse(order.Name));
        Assert.Null(TrackOrder.Parse("tempo"));
    }

    [Fact]
    public void ColumnsSortBothWaysWithEqualAndMissingValuesInPlace()
    {
        var list = new TrackList([Track("b", "émile", 180) with { Title = "Track 10", Album = "X" }, Track("a", "Zoe", 0) with { Title = "track 9" },
            Track("c", "", 240) with { Title = "Album" }, Track("d", "émile", 180) with { Title = "Échelle" }]);
        string By(TrackColumn column, bool up) => string.Concat(list.Ordered(TrackOrder.By(column, up)).Ids());
        Assert.Equal(("cdab", "badc"), (By(TrackColumn.Title, true), By(TrackColumn.Title, false)));
        Assert.Equal(("bdac", "abdc"), (By(TrackColumn.Artist, true), By(TrackColumn.Artist, false)));
        Assert.Equal("bacd", By(TrackColumn.Album, false));
        Assert.Equal(("bdca", "cbda"), (By(TrackColumn.Duration, true), By(TrackColumn.Duration, false)));
    }

    // Listening history

    [Fact]
    public Task HistoryRanksTracksArtistsAndPlaylists() => Ui.Run(() =>
    {
        var history = new ListeningHistory(In("h.json"));
        Music mix = Playlist("ytm:playlist:PL1", "Mix"), road = Playlist("local:playlist:r", "Road");
        Music a = Track("ytm:track:a", "Daft Punk, Pharrell Williams"), b = Track("ytm:track:b", "Adele"), c = Track("ytm:track:c", "daft punk");
        (Music, Music?)[] plays = [(a, mix), (b, road), (a, mix), (b, null), (c, road), (a, mix)];
        for (var at = 0; at < plays.Length; at++) history.Record(plays[at].Item1, plays[at].Item2, Make.At((at + 1) * 1000));
        Assert.Equal([a.Id, c.Id, b.Id], history.RecentTracks(10).Ids());
        Assert.Equal([a.Id, b.Id, c.Id], history.TopTracks(10).Ids());
        Assert.Equal([a.Id, c.Id], history.TopTracks(10, Make.At(4_500)).Ids());
        Assert.Equal([a.Id], history.TopTracks(10, atLeast: 3).Ids());
        Assert.Equal([("Daft Punk", 4), ("Adele", 2)], history.TopArtists(10).Select(artist => (artist.Name, artist.Plays)));
        Assert.Equal([a.Id, c.Id], history.TracksBy("DAFT PUNK").Ids());
        Assert.Equal([mix.Id, road.Id], history.TopPlaylists(10).Ids());
        Assert.Equal([mix.Id, road.Id], history.RecentPlaylists(10).Ids());
        Assert.Equal(history.Plays, new ListeningHistory(In("h.json")).Plays);
        history.Clear();
        Assert.Empty(new ListeningHistory(In("h.json")).Plays);

        string[] credits = ["Daft Punk", "Daft Punk & Paul Williams", "Daft Punk feat. Julian Casablancas", "Simon & Garfunkel", "Simon & Garfunkel"];
        for (var at = 0; at < credits.Length; at++) history.Record(Track("ytm:track:" + at, credits[at]) with { ImageUrl = at == 0 ? "https://i.scdn.co/image/a" : null }, null, Make.At(at * 1000));
        Assert.Equal([("Daft Punk", 3, "https://i.scdn.co/image/a"), ("Simon & Garfunkel", 2, null)], history.TopArtists(5).Select(artist => (artist.Name, artist.Plays, artist.ImageUrl)));
    });

    [Fact]
    public Task ARestartedSongIsNotCountedTwice() => Ui.Run(() =>
    {
        var history = new ListeningHistory(In("h.json"));
        var song = Track("ytm:track:a");
        history.Record(song, null, Make.At(1_000));
        history.Record(song, null, Make.At(1_100));
        Assert.Single(history.Plays);
        history.Record(song, null, Make.At(1_190));
        Assert.Equal(2, history.Plays.Count);
        Assert.Equal(new double[] { 10, 6, 10 }, new[] { 200.0, 12, 0 }.Select(Player.ListenThreshold));
    });

    // Sidebar sections

    [Fact]
    public void SidebarSectionsMove()
    {
        const SidebarSection spotify = SidebarSection.Spotify, youTube = SidebarSection.YoutubeMusic, cloud = SidebarSection.SoundCloud, local = SidebarSection.Local;
        Assert.Equal(SidebarSections.All, SidebarSections.Arranged([]));
        Assert.Equal([local, spotify, youTube, cloud, SidebarSection.Files], SidebarSections.Arranged(["local", "bogus", "local", "spotify"]));
        SidebarSection[] order = [spotify, youTube, cloud, local];
        HashSet<SidebarSection> shown = [spotify, cloud, local];
        Assert.Equal([cloud, youTube, spotify, local], SidebarSections.Moving(cloud, Direction.Up, order, shown));
        Assert.Equal(order, SidebarSections.Moving(spotify, Direction.Up, order, shown));
        Assert.Equal(order, SidebarSections.Moving(local, Direction.Down, order, shown));
        Assert.Equal([local, spotify, youTube, cloud], SidebarSections.MovingTo(local, Direction.Up, order));
        Assert.Equal([youTube, cloud, local, spotify], SidebarSections.MovingTo(spotify, Direction.Down, order));
        Assert.Equal([local, spotify, youTube, cloud], SidebarSections.Placing(local, 0, order, shown));
        Assert.Equal([youTube, cloud, spotify, local], SidebarSections.Placing(spotify, 1, order, shown));
        Assert.Equal([youTube, cloud, local, spotify], SidebarSections.Placing(spotify, 9, order, shown));
    }

    // Settings and secrets

    [Fact]
    public void SettingsAreKeptAndSecretsStayOut()
    {
        var settings = new Settings(() => In("s.json"));
        settings.Set("volume", 0.4);
        settings.Set("gone", "x");
        settings.Set<string>("gone", null);
        settings.Flush();
        var again = new Settings(() => In("s.json"));
        Assert.Equal(0.4, again.Get<double>("volume"));
        Assert.False(again.Has("gone"));
        Secrets.SaveJson(new() { ["token"] = "very-secret" }, "test.account");
        Assert.Equal("very-secret", Secrets.LoadJson("test.account").Str("token"));
        Secrets.Delete("test.account");
        Assert.Null(Secrets.Load("test.account"));
        Assert.DoesNotContain("very-secret", string.Concat(new YouTubeCredential("very-secret"), new SoundCloudTokens("very-secret")));
    }

    [Fact]
    public void CredentialsAreNotCarriedToAnotherHost()
    {
        bool Follows(string from, string to) => Http.Follows(new(from), new(to));
        const string media = "https://rr1---sn-a.googlevideo.com/videoplayback?x=1";
        Assert.True(Follows(media, "https://rr2---sn-b.googlevideo.com/videoplayback?y=2"));
        Assert.False(Follows(media, "https://example.com/"));
        Assert.False(Follows(media, "https://evilgooglevideo.com/"));
        Assert.False(Follows(media, "http://rr2---sn-b.googlevideo.com/"));
        Assert.False(Follows("https://music.youtube.com/youtubei/v1/player", media));
        Assert.True(Follows("https://music.youtube.com/a", "https://music.youtube.com/b"));
        Assert.False(Follows("https://music.youtube.com/a", "http://music.youtube.com/a"));
    }
}
