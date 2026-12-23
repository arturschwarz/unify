namespace Unify;

/// An artist whose page is opened: by name, with what tells their Spotify artist apart from others of
/// that name where it is known.
public sealed record ArtistRef(string Name,
    /// Their Spotify artist URI, when the page is opened from a Spotify artist.
    string? SpotifyId = null,
    /// A Spotify track that credits them: its credits link the artist under this name.
    string? Track = null);

/// Songs on their way to a playlist, while the playlist is chosen.
public sealed record PlaylistAddition(IReadOnlyList<Music> Tracks);

/// Something to tell the user once.
public sealed record Notice(string Title, string Message);

public enum PageKind { Home, Search, Settings, Accounts, SpotifyLiked, SoundCloudLikes, LocalFolder, Playlist, Artist }

/// A page of the window. A playlist's page is the same page when its name or song count changes: the
/// sidebar keeps it highlighted and the page keeps its place.
public sealed class SidebarItem : IEquatable<SidebarItem>
{
    public PageKind Kind { get; }
    /// The folder of Local Audio Files: one added from this PC, or Added Files.
    public string? Folder { get; }
    public Music? Playlist { get; }
    public ArtistRef? Artist { get; }
    private readonly string identity;

    private SidebarItem(PageKind kind, string? folder = null, Music? playlist = null, ArtistRef? artist = null)
    {
        (Kind, Folder, Playlist, Artist) = (kind, folder, playlist, artist);
        identity = $"{kind}.{folder ?? playlist?.Id ?? artist?.Name.ToLowerInvariant()}";
    }

    public static readonly SidebarItem Home = new(PageKind.Home), Search = new(PageKind.Search), Settings = new(PageKind.Settings),
        Accounts = new(PageKind.Accounts), SpotifyLiked = new(PageKind.SpotifyLiked), SoundCloudLikes = new(PageKind.SoundCloudLikes);
    public static SidebarItem OfFolder(string id) => new(PageKind.LocalFolder, folder: id);
    public static SidebarItem Of(Music playlist) => new(PageKind.Playlist, playlist: playlist);
    public static SidebarItem Of(ArtistRef artist) => new(PageKind.Artist, artist: artist);

    /// Whether the page is a list of tracks that can be played as a whole.
    public bool IsCollection => Kind is PageKind.SpotifyLiked or PageKind.SoundCloudLikes or PageKind.LocalFolder or PageKind.Playlist or PageKind.Artist;

    /// The key a list is cached and downloaded under.
    public string? CacheKey => Kind switch
    {
        PageKind.SpotifyLiked => SpotifyCollectionIds.Liked,
        PageKind.SoundCloudLikes => SoundCloudIds.Likes,
        PageKind.Playlist => Playlist!.Id,
        PageKind.LocalFolder => Folder,
        _ => null,
    };

    public bool Equals(SidebarItem? other) => other is not null && identity == other.identity;
    public override bool Equals(object? other) => Equals(other as SidebarItem);
    public override int GetHashCode() => identity.GetHashCode();
}
