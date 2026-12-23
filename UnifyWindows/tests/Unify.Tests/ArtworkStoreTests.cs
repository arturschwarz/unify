using System.Collections.Concurrent;
using SkiaSharp;

namespace Unify.Tests;

/// The cover art cache, with pictures made here and a stand-in for the network.
public class ArtworkStoreTests : FolderTest
{
    private readonly ConcurrentQueue<string> asked = new();

    private ArtworkStore Store(Dictionary<string, byte[]> pictures) => new(In("art"), url => { asked.Enqueue(url); return Task.FromResult(pictures.GetValueOrDefault(url)); });

    private static byte[] Png(byte red, int side = 64)
    {
        using var surface = SKSurface.Create(new SKImageInfo(side, side));
        surface.Canvas.Clear(new SKColor(red, 50, 100));
        using var image = surface.Snapshot();
        return image.Encode().ToArray();
    }

    [Fact]
    public Task PicturesAreKeptOnceAndSurviveARestart() => Ui.Run(async () =>
    {
        var picture = Png(230);
        var store = Store(new() { ["https://a.example/cover.jpg"] = picture, ["https://b.example/same.jpg"] = picture });
        var first = await store.Image("https://a.example/cover.jpg");
        Assert.NotNull(first);
        Assert.Same(first, await store.Image("https://b.example/same.jpg"));
        Assert.Single(Directory.GetFiles(In("art", "blobs")));
        Assert.Same(first, store.Cached("https://a.example/cover.jpg"));
        await store.Image("https://a.example/cover.jpg");
        Assert.Equal(2, asked.Count);
        asked.Clear();
        Assert.NotNull(await Store([]).Image("https://a.example/cover.jpg"));
        Assert.Empty(asked);
        Assert.Equal(ArtworkStore.MaxPixels, (await Store(new() { ["https://a.example/huge.png"] = Png(9, 2000) }).Image("https://a.example/huge.png"))!.PixelSize.Width);
    });

    [Fact]
    public Task AFourPictureCoverIsComposedOnceFromItsParts() => Ui.Run(async () =>
    {
        var urls = Enumerable.Range(0, 4).Select(at => $"https://a.example/{at}.jpg").ToArray();
        var pictures = urls.Select((url, at) => (url, Png((byte)(at * 60)))).ToDictionary(pair => pair.url, pair => pair.Item2);
        var store = Store(pictures);
        Assert.Null(store.CachedComposite(urls));
        var cover = await store.Composite(urls);
        Assert.Equal(ArtworkStore.MaxPixels, cover!.PixelSize.Width);
        Assert.Same(cover, store.CachedComposite(urls));
        Assert.Same(cover, await store.Composite(urls));
        Assert.Equal(4, asked.Count);
        asked.Clear();
        Assert.NotNull(await Store([]).Composite(urls));
        Assert.Empty(asked);
        Assert.Null(await Store([]).Composite([.. urls[..3], "https://a.example/missing.jpg"]));
    });

    [Fact]
    public void TheLeastRecentlyUsedPicturesGoFirst()
    {
        string[] names = ["old", "middle", "new"];
        foreach (var name in names)
        {
            File.WriteAllBytes(In(name), new byte[100]);
            var at = DateTime.UnixEpoch.AddSeconds(Array.IndexOf(names, name) * 1000);
            File.SetLastWriteTimeUtc(In(name), at);
            File.SetLastAccessTimeUtc(In(name), at);
        }
        ArtworkStore.Prune(Folder, 250, 150);
        Assert.Equal(["new"], Directory.GetFiles(Folder).Select(Path.GetFileName));
    }
}
