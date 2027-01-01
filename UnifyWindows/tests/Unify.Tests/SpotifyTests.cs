using System.Buffers.Binary;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;

namespace Unify.Tests;

/// Contracts checked with hand-built messages (doubles). Nothing here talks to Spotify.
public class SpotifyTests
{
    private static byte[] Proto(Action<ProtoWriter> build) => ProtoWriter.Build(build);
    private static byte[] Gid(byte last) { var gid = new byte[16]; gid[15] = last; return gid; }
    private const string Song = "spotify:track:4uLU6hMCjMI75M1A2tKUQC";

    [Fact]
    public void ProtoRoundTrip()
    {
        var decoded = new Proto(Proto(m => m.Int(1, 3).Int(2, -2).String(3, "hello").Message(4, i => i.String(1, "inner")).Message(4, i => i.String(1, "second")).Bool(5, true)));
        Assert.Equal(3, decoded.Number(1));
        Assert.Equal(-2, decoded.Number(2));
        Assert.Equal("hello", decoded.Text(3));
        Assert.Equal(["inner", "second"], decoded.Messages(4).Select(i => i.Text(1)));
        Assert.Equal(1, decoded.Number(5));
        Assert.Throws<ProtoException>(() => new Proto([0x0a, 0x05, 0x61]));
    }

    [Theory, InlineData(0, 0), InlineData(1, -1), InlineData(2, 1), InlineData(808, 404), InlineData(807, -404)]
    public void ZigZag(int wire, long value) => Assert.Equal(value, Unify.Proto.UnZigZag((ulong)wire));

    [Fact]
    public void GidBase62RoundTrip()
    {
        Assert.Equal("spotify:track:0000000000000000000001", SpotifyIds.Uri("track", Gid(1)));
        Assert.Null(SpotifyIds.Uri("track", new byte[15]));
        for (var round = 0; round < 50; round++)
        {
            var gid = RandomNumberGenerator.GetBytes(16);
            var id = SpotifyIds.Uri("track", gid)!.Split(':')[2];
            Assert.Equal(22, id.Length);
            var value = id.Aggregate(BigInteger.Zero, (sum, letter) => sum * 62 + SpotifyIds.Base62.IndexOf(letter));
            Assert.Equal(new BigInteger(gid, isUnsigned: true, isBigEndian: true), value);
        }
    }

    [Fact]
    public void AddingSongsIsOneDeltaOnTheRevisionRead()
    {
        var now = Make.At(1_765_000_000.5);
        byte[] revision = [0, 0, 0, 7, 0xAB, 0xCD];
        string[] uris = [Song, "spotify:track:0eGsygTp906u18L0Oimnem", Song];
        var changes = new Proto(SpotifyWrites.ListChanges(revision, [SpotifyWrites.Add(uris, now)], "listener", now));
        Assert.Equal(revision, changes.Bytes(1));
        var delta = Assert.Single(changes.Messages(2));
        Assert.Equal(revision, delta.Bytes(1));
        Assert.Equal("listener", delta.Message(4)!.Text(1));
        Assert.Equal(1_765_000_000_500, delta.Message(4)!.Number(2));
        var op = Assert.Single(delta.Messages(2));
        Assert.Equal(2, op.Number(1));
        var add = op.Message(2)!;
        Assert.Equal(1, add.Number(4));
        Assert.Null(add.Number(5));
        Assert.Equal(uris, add.Messages(2).Select(item => item.Text(1)));
        Assert.Equal(1_765_000_000_500, add.Messages(2)[0].Message(2)!.Number(2));

        var without = new Proto(SpotifyWrites.ListChanges(null, [], "listener", now));
        Assert.Null(without.Bytes(1));
        Assert.Null(without.Messages(2)[0].Bytes(1));
    }

    [Fact]
    public void ALikeIsOneItemOfTheCollection()
    {
        var now = Make.At(1_765_000_000.9);
        var like = new Proto(SpotifyWrites.Collection("listener", Song, true, now));
        Assert.Equal("listener", like.Text(1));
        Assert.Equal("collection", like.Text(2));
        var item = Assert.Single(like.Messages(3));
        Assert.Equal(Song, item.Text(1));
        Assert.Equal(1_765_000_000, item.Number(2));
        Assert.Null(item.Number(3));
        Assert.Equal(1, new Proto(SpotifyWrites.Collection("listener", Song, false, now)).Messages(3)[0].Number(3));
    }

    [Fact]
    public void UrisAndImages()
    {
        Assert.Equal("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M", SpotifyIds.Canonical("spotify:user:someone:playlist:37i9dQZF1DXcBWIGoYBM5M"));
        Assert.Null(SpotifyIds.Canonical("spotify:episode:37i9dQZF1DXcBWIGoYBM5M"));
        Assert.Null(SpotifyIds.Canonical("spotify:track:short"));
        var id = new string('a', 24);
        Assert.Equal("https://i.scdn.co/image/ab67616d0000b273" + id, SpotifyIds.LargestImage("https://i.scdn.co/image/ab67616d00004851" + id));
    }

    [Fact]
    public async Task HashcashSolutionMeetsTheCondition()
    {
        var prefix = RandomNumberGenerator.GetBytes(16);
        var context = Encoding.UTF8.GetBytes("login-context");
        var suffix = await Hashcash.Solve(context, prefix, 10);
        Assert.Equal(16, suffix.Length);
        // Checked apart from the solver: trailing zero bits of the digest's last 8 bytes.
        var digest = SHA1.HashData([.. prefix, .. suffix]);
        Assert.True(BitOperations.TrailingZeroCount(BinaryPrimitives.ReadUInt64BigEndian(digest.AsSpan(12))) >= 10);
        // The suffix starts with seed + counter and ends with the counter.
        var seed = BinaryPrimitives.ReadUInt64BigEndian(SHA1.HashData(context).AsSpan(12));
        Assert.Equal(unchecked(seed + BinaryPrimitives.ReadUInt64BigEndian(suffix.AsSpan(8))), BinaryPrimitives.ReadUInt64BigEndian(suffix));
    }

    [Fact]
    public void RootlistSkipsFoldersAndRemovedPlaylists()
    {
        const string kept = "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M";
        var page = SpotifyDecoding.RootlistPage(Proto(list => list.Int(2, 3).Message(5, contents => contents.Int(1, 0)
            .Message(3, i => i.String(1, "spotify:start-group:abc:Folder")).Message(3, i => i.String(1, kept)).Message(3, i => i.String(1, "spotify:playlist:1111111111111111111111"))
            .Message(4, _ => { }).Message(4, meta => meta.Message(2, a => a.String(1, "Road trip")).Int(3, 42).String(5, "owner")).Message(4, meta => meta.Int(9, 808)))));
        var item = Assert.Single(page.Items);
        Assert.Equal((kept, "Road trip", "42 songs", "owner"), (item.Id, item.Title, item.Subtitle, item.Owner));
        Assert.Equal(3, page.RawCount);
        Assert.False(page.HasMore);
    }

    [Fact]
    public void PlaylistRowsCarryWhenTheyWereAdded()
    {
        const string first = "spotify:track:0000000000000000000007", second = "spotify:track:0000000000000000000008";
        var page = SpotifyDecoding.PlaylistPage(Proto(list => list.Int(2, 3).Message(5, contents => contents
            .Message(3, i => i.String(1, first).Message(2, a => a.Int(2, 1_700_000_000_123)))
            .Message(3, i => i.String(1, "spotify:episode:0000000000000000000009")).Message(3, i => i.String(1, second)))));
        Assert.Equal([(first, (DateTimeOffset?)Make.At(1_700_000_000.123)), (second, null)], page.Entries);
    }

    [Fact]
    public void TrackMetadataAndCredits()
    {
        var cover = Enumerable.Repeat((byte)0xab, 20).ToArray();
        var track = new Proto(Proto(t => t.Bytes(1, Gid(7)).String(2, "Song")
            .Message(3, album => album.Bytes(1, Gid(9)).String(2, "Record").Message(17, group => group.Message(1, image => image.Bytes(1, cover).Int(3, 1280))))
            .Message(4, a => a.Bytes(1, Gid(1)).String(2, "Tyler, The Creator")).Message(4, a => a.String(2, "Without an ID")).Message(4, a => a.Bytes(1, Gid(2)).String(2, "Kali Uchis"))
            .Int(7, 2 * 215_000)));
        var music = SpotifyDecoding.Track(track)!;
        Assert.Equal("spotify:track:0000000000000000000007", music.Id);
        Assert.Equal("Tyler, The Creator, Without an ID, Kali Uchis", music.Subtitle);
        Assert.Equal(("Record", 215_000), (music.Album, music.DurationMs));
        Assert.Equal("https://i.scdn.co/image/" + Convert.ToHexStringLower(cover), music.ImageUrl);
        Assert.Equal([("spotify:artist:0000000000000000000001", "Tyler, The Creator"), ("spotify:artist:0000000000000000000002", "Kali Uchis")], SpotifyDecoding.TrackArtists(track));
    }

    [Fact]
    public void ArtistSectionsTakeTheRegionsTopTracksAndTheReleaseGroups()
    {
        ProtoWriter One(ProtoWriter w, byte gid) => w.Message(1, i => i.Bytes(1, Gid(gid)));
        var artist = new Proto(Proto(a => a.Bytes(1, Gid(1)).String(2, "Artist")
            .Message(4, top => top.String(1, "US").Message(2, i => i.Bytes(1, Gid(10))))
            .Message(4, top => top.String(1, "DE").Message(2, i => i.Bytes(1, Gid(11))).Message(2, i => i.Bytes(1, Gid(12))))
            .Message(5, group => One(One(group, 20), 21)).Message(5, group => One(group, 22)).Message(6, group => One(group, 30))));
        var german = SpotifyDecoding.ArtistSectionsOf(artist, "de");
        Assert.Equal(["b", "c"], german.TopTracks.Select(uri => uri[^1..]));
        Assert.Equal(["k", "l", "m"], german.Albums.Select(uri => uri[^1..]));
        Assert.Equal(["spotify:album:000000000000000000000u"], german.Singles);
        Assert.Equal(["spotify:track:000000000000000000000a"], SpotifyDecoding.ArtistSectionsOf(artist, "FR").TopTracks);
        Assert.Equal(["spotify:track:000000000000000000000a"], SpotifyDecoding.ArtistSectionsOf(artist, null).TopTracks);
    }

    [Fact]
    public void ArtistPageExtensionsAndAlbumDiscs()
    {
        const string track = "spotify:track:0000000000000000000007", album = "spotify:album:0000000000000000000009";
        Assert.Equal([track], SpotifyDecoding.TopPlayables(new(Proto(s => s.Message(1, list => list.Message(1, i => i.String(1, track))
            .Message(1, i => i.String(1, "spotify:episode:0000000000000000000008")).Message(1, i => i.String(1, "not a uri")))))));
        Assert.Equal([album], SpotifyDecoding.PopularReleases(new(Proto(s => s.Message(1, i => i.String(1, album)).Message(1, i => i.String(1, track))))));
        var discs = new Proto(Proto(a => a.Bytes(1, Gid(9)).Message(11, d => d.Int(1, 1).Message(3, t => t.Bytes(1, Gid(1))).Message(3, t => t.Bytes(1, Gid(2)))).Message(11, d => d.Int(1, 2).Message(3, t => t.Bytes(1, Gid(3))))));
        Assert.Equal(["1", "2", "3"], SpotifyDecoding.AlbumTrackUris(discs).Select(uri => uri[^1..]));
    }

    [Fact]
    public void MonthlyListenersAndReleaseYears()
    {
        Assert.Equal(27_382, SpotifyDecoding.MonthlyListeners(Make.Json("""{"monthlyListeners":27382}""")));
        Assert.Null(SpotifyDecoding.MonthlyListeners(Make.Json("""{"monthlyListeners":0}""")));
        Assert.Null(SpotifyDecoding.MonthlyListeners(Make.Json("""{"artistGid":"abc"}""")));
        Music Album(string id, string year) => new("spotify:album:" + id, id, "Artist", MusicKind.Album, Note: year);
        Music[] albums = [Album("a", "2019"), Album("b", ""), Album("c", "2023"), Album("d", "2019")];
        Assert.Equal(["c", "a", "d", "b"], SpotifyDecoding.NewestFirst(albums).Titles());
        Assert.Equal("2019", SpotifyDecoding.Release(albums[0]).Subtitle);
        Assert.Equal("Artist", SpotifyDecoding.Release(albums[1]).Subtitle);
    }

    [Fact]
    public void NamesAndCredits()
    {
        Assert.Equal(SpotifyDecoding.NameKey("BEYONCE"), SpotifyDecoding.NameKey(" Beyoncé "));
        Assert.NotEqual(SpotifyDecoding.NameKey("Adele"), SpotifyDecoding.NameKey("Adeles"));
        Assert.Equal(["sadance", "N!GHT"], new Music("spotify:track:1", "Song", "sadance, N!GHT", MusicKind.Track).ArtistNames);
        Assert.Equal(["Simon & Garfunkel, Live"], new Music("ytm:track:1", "Song", "Simon & Garfunkel, Live", MusicKind.Track).ArtistNames);
        Assert.Empty(new Music("file:track:1", "Song", " ", MusicKind.Track).ArtistNames);
        Assert.Empty(new Music("spotify:album:1", "Album", "A, B", MusicKind.Album).ArtistNames);
    }

    [Fact]
    public void MetadataExtensionsSkipRefusedEntities()
    {
        const string good = "spotify:track:0000000000000000000007";
        var found = SpotifyDecoding.MetadataExtensions(Proto(r => r.Message(2, array => array.Message(1, h => h.Int(1, 200))
            .Message(3, e => e.Message(1, h => h.Int(1, 200)).String(2, good).Message(3, v => v.Bytes(2, [1, 2, 3])))
            .Message(3, e => e.Message(1, h => h.Int(1, 404)).String(2, "spotify:track:0000000000000000000008").Message(3, v => v.Bytes(2, [4]))))));
        Assert.Equal([1, 2, 3], Assert.Single(found).Value);
        Assert.True(found.ContainsKey(good));
    }

    [Fact]
    public void ProfileReadsDisplayNameAndPicture()
    {
        var profile = SpotifyDecoding.Profile(Make.Json("""{"profile":{"name":"Alex","image_url":"https://i.scdn.co/image/ab6775700000ee85aa"}}"""), "examplelistener");
        Assert.Equal("Alex", profile.DisplayName);
        Assert.StartsWith("https://i.scdn.co/", profile.ImageUrl);
        var other = SpotifyDecoding.Profile(Make.Json("""{"display_name":"  ","name":"Julia","images":[{"url":"https://evil.example/a.jpg"},{"url":"https://i.scdn.co/image/b"}]}"""), "julia");
        Assert.Equal(("Julia", "https://i.scdn.co/image/b"), (other.DisplayName, other.ImageUrl));
        Assert.Null(SpotifyDecoding.Profile([], "x").DisplayName);
    }

    [Fact]
    public void PlaylistCoverIsAGridOfFourAlbumsOrTheFirstOne()
    {
        Music Of(string? image) => new("spotify:track:1", "", "", MusicKind.Track, image);
        Music[] three = [Of("a"), Of("a"), Of(null), Of("b"), Of("c")];
        Assert.Equal(["a"], MusicText.PlaylistCover(three));
        Assert.Equal(["a", "b", "c", "d"], MusicText.PlaylistCover([.. three, Of("b"), Of("d"), Of("e")]));
        Assert.Empty(MusicText.PlaylistCover([]));
    }

    [Fact]
    public void SearchFindsPublicPlaylists()
    {
        var albums = "abcd".Select(letter => new string(letter, 40)).ToList();
        var found = Assert.Single(SpotifyDecoding.Search(Proto(r => r
            .Message(1, hit => hit.String(1, "spotify:playlist:37i9dQZF1DXbTxeAdrVG2l").String(2, "90s Party").String(3, "spotify:mosaic:" + string.Join(":", albums)).Message(7, p => p.Int(3, 150))))));
        Assert.Equal((MusicKind.Playlist, "90s Party", "150 songs", "https://mosaic.scdn.co/640/" + string.Concat(albums)), (found.Kind, found.Title, found.Subtitle, found.ImageUrl));
    }

    [Fact]
    public void SearchLeavesOutVideoEntries()
    {
        var results = SpotifyDecoding.Search(Proto(r => r
            .Message(1, hit => hit.String(1, "spotify:track:0000000000000000000007").String(2, "Audio").Message(5, t => t.Message(4, a => a.String(2, "Singer")).Message(18, d => d.Int(1, 200))))
            .Message(1, hit => hit.String(1, "spotify:track:0000000000000000000008").String(2, "Video").Message(5, t => t.Int(14, 3)))));
        var only = Assert.Single(results);
        Assert.Equal(("Audio", "Singer", 200_000), (only.Title, only.Subtitle, only.DurationMs));
    }
}
