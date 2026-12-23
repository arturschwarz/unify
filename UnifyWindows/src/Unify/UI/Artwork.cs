using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;

namespace Unify;

/// A cover: one picture, or four album covers in a grid (composed into one picture, see
/// `ArtworkStore`). A picture already loaded anywhere in the app is drawn at once.
public sealed class Artwork : Border
{
    private readonly Image image = new() { Stretch = Stretch.UniformToFill };
    private readonly Control placeholder;
    private IReadOnlyList<string> urls = [];
    private int generation;

    public static double RadiusFor(double size) => Math.Max(3, size / 16);

    /// [size] NaN fills the room there is; [near] is then about how large it will be.
    public Artwork(double size, double? radius = null, string? icon = "note", double near = 160)
    {
        var side = double.IsNaN(size) ? near : size;
        if (!double.IsNaN(size)) this.Size(size, size);
        placeholder = UI.Layers(UI.Box(null, Look.TextAt(0.1)), icon is null ? null : new Icon(icon, side / 3, Look.Secondary));
        CornerRadius = new(radius ?? RadiusFor(side));
        ClipToBounds = true;
        RenderOptions.SetBitmapInterpolationMode(image, BitmapInterpolationMode.HighQuality);
        Child = UI.Layers(placeholder, image);
    }

    public Artwork(string? url, double size, double? radius = null) : this(size, radius) => Url = url;
    public Artwork(IReadOnlyList<string> urls, double size, double? radius = null) : this(size, radius) => Urls = urls;

    public string? Url { set => Urls = value is null ? [] : [value]; }

    public IReadOnlyList<string> Urls
    {
        set
        {
            if (urls.SequenceEqual(value)) return;
            urls = value;
            Load();
        }
    }

    private async void Load()
    {
        var attempt = ++generation;
        var store = ArtworkStore.Shared;
        var four = urls.Count >= 4 ? urls.Take(4).ToList() : null;
        Show(urls.Count == 0 ? null : four is not null ? store.CachedComposite(four) : store.Cached(urls[0]));
        if (urls.Count == 0 || image.Source is not null) return;
        var found = four is not null ? await store.Composite(four) : await store.Image(urls[0]);
        if (attempt == generation && found is not null) Show(found);
    }

    private void Show(Bitmap? bitmap)
    {
        image.Source = bitmap;
        placeholder.IsVisible = bitmap is null;
    }
}

/// A symbol on a gradient, sized like a cover, for lists without artwork of their own.
public static class SymbolTile
{
    public const double Sidebar = 32;

    public static Border Make(string icon, IBrush ground, double size = Sidebar, IBrush? glyph = null) =>
        UI.Box(new Icon(icon, size * 0.46, glyph ?? Brushes.White), ground, Artwork.RadiusFor(size)).Size(size, size);

    public static Border SpotifyLiked(double size = Sidebar) => Make("heart.fill", Look.SpotifyTile, size);
    public static Border SoundCloudLikes(double size = Sidebar) => Make("heart.fill", Look.SoundCloudTile, size);
    /// A Local Audio Files folder: a folder for one added from this PC, a note for Added Files.
    public static Border Folder(string id, double size = Sidebar) => Make(id == LocalFileIds.AddedFiles ? "note" : "folder.fill", Look.LimeTile, size, Look.OnAccent);
}

/// The services' marks and colours. The logos are Simple Icons' (CC0) one-colour marks; the marks belong to
/// their owners.
public static class SourceIcon
{
    private static readonly IBrush Grey = Look.Brush(0x6B6B6B);

    /// A round grey mark of where a song or playlist comes from, with the service's logo or a symbol for this
    /// PC in white: one colour for all, so it sits quietly on any cover.
    public static Control Make(MusicSource source, double size) => (source switch
    {
        // Round already: they make the disc themselves, over white a little smaller, so no edge of it shows.
        MusicSource.Spotify or MusicSource.YoutubeMusic => UI.Layers(UI.Box(null, Brushes.White, size).Pad(size * 0.04, size * 0.04), new Icon(Logo(source), size / 1.25, Grey)),
        MusicSource.SoundCloud => UI.Layers(UI.Box(null, Grey, size), new Icon(Logo(source), size * 0.6 / 1.25, Brushes.White)),
        MusicSource.Local => UI.Layers(UI.Box(null, Grey, size), new Icon("list", size * 0.5, Brushes.White)),
        _ => UI.Layers(UI.Box(null, Grey, size), new Icon("laptop", size * 0.48, Brushes.White)),
    }).Size(size, size);

    private static string Logo(MusicSource source) => source switch { MusicSource.Spotify => "logo.spotify", MusicSource.YoutubeMusic => "logo.youtube", _ => "logo.soundcloud" };

    /// A service's logo in its own colours, with what shows through its cut-outs.
    public static Control Coloured(MusicSource source, double size)
    {
        var (colour, through) = source switch
        {
            MusicSource.Spotify => (0x1ED760u, Brushes.Black), MusicSource.YoutubeMusic => (0xFF0000u, Brushes.White), _ => (0xFF5500u, (IBrush?)null),
        };
        return UI.Layers(through is null ? null : UI.Box(null, through, size).Pad(size * 0.04, size * 0.04), new Icon(Logo(source), size / 1.25, Look.Brush(colour))).Size(size, size);
    }

    /// [source]'s mark in the top right corner of [cover], [size] wide, inside it with a margin to its edges.
    public static Panel Badged(Control cover, MusicSource? source, double size) => UI.Layers(cover, source is { } known ? Badge(known, size) : null);

    public static Control Badge(MusicSource source, double artwork)
    {
        var size = Math.Clamp(artwork * 0.28, 11, 24);
        var margin = Math.Max(3, artwork * 0.06);
        return new Border
        {
            Child = Make(source, size), CornerRadius = new(size / 2), BoxShadow = new(new BoxShadow { Blur = 3, OffsetY = 0.5, Color = Look.Rgb(0, 0.35) }),
            Margin = new(0, margin, margin, 0), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
        }.Tip(source.Label());
    }
}
