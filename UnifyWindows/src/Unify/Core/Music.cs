using System.Collections.Immutable;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace Unify;

public enum MusicKind { Track, Album, Playlist, Artist }

/// Where an item comes from. Spotify items are metadata only: their audio is the YouTube Music match.
public enum MusicSource
{
    Spotify, YoutubeMusic, SoundCloud,
    /// A playlist kept on this PC (made here or imported); its tracks keep their own services.
    Local,
    /// An audio file on this PC, added to Local Audio Files.
    File,
}

public static class YouTubeIds
{
    public const string Prefix = "ytm:", Track = "ytm:track:", Playlist = "ytm:playlist:", Artist = "ytm:artist:";
}

public static class LocalFileIds
{
    public const string Prefix = "file:", Track = "file:track:";
    /// An added folder, as a list the sidebar, the player and the history name.
    public const string Folder = "file:folder:";
    /// The files added on their own rather than with a folder.
    public const string AddedFiles = "file:folder:added";
}

public static class LocalIds { public const string Prefix = "local:", Playlist = "local:playlist:"; }
public static class SpotifyCollectionIds { public const string Liked = "spotify:liked"; }
public static class SoundCloudIds { public const string Prefix = "sc:", Track = "sc:track:", Playlist = "sc:playlist:", Likes = "sc:likes"; }

/// One track, playlist, album or artist, whatever its service. The id carries the service:
/// `spotify:track:…`, `ytm:track:…`, `ytm:playlist:…`, `sc:track:…`, `sc:playlist:…`, `local:playlist:…`,
/// `file:track:…` (an audio file on this PC).
public sealed record Music(
    string Id, string Title, string Subtitle, MusicKind Kind, [property: JsonPropertyName("imageURL")] string? ImageUrl = null,
    int DurationMs = 0, string Album = "", string Note = "", string? Owner = null)
{
    [JsonIgnore] public MusicSource Source => SourceOf(Id);

    public static MusicSource SourceOf(string id) =>
        id.StartsWith(LocalFileIds.Prefix, StringComparison.Ordinal) ? MusicSource.File
        : id.StartsWith(LocalIds.Prefix, StringComparison.Ordinal) ? MusicSource.Local
        : id.StartsWith(SoundCloudIds.Prefix, StringComparison.Ordinal) ? MusicSource.SoundCloud
        : id.StartsWith(YouTubeIds.Prefix, StringComparison.Ordinal) ? MusicSource.YoutubeMusic
        : MusicSource.Spotify;

    [JsonIgnore] public string Duration => Format.Duration(DurationMs);

    /// An audio file on this PC: it plays from there and always counts as downloaded.
    [JsonIgnore] public bool IsLocalFile => Id.StartsWith(LocalFileIds.Track, StringComparison.Ordinal);

    /// The artists a track credits, each with a page of their own. Spotify lists its credits joined by
    /// commas; the other services and audio files give one credit, kept whole.
    [JsonIgnore]
    public IReadOnlyList<string> ArtistNames =>
        Kind != MusicKind.Track || Subtitle.Trim().Length == 0 ? []
        : Source != MusicSource.Spotify ? [Subtitle.Trim()]
        : Subtitle.Split(", ").Select(name => name.Trim()).Where(name => name.Length > 0).ToList();
}

public static class MusicText
{
    public static string Label(this MusicSource source) => source switch
    {
        MusicSource.Spotify => "Spotify",
        MusicSource.YoutubeMusic => "YouTube Music",
        MusicSource.SoundCloud => "SoundCloud",
        MusicSource.Local => "Local Playlist",
        _ => "Local File",
    };

    /// The cover of a playlist without a picture of its own, as Spotify draws it: the first four different
    /// album covers of its tracks in a grid, or the first cover when there are fewer.
    public static IReadOnlyList<string> PlaylistCover(IEnumerable<Music> tracks)
    {
        var covers = tracks.Select(track => track.ImageUrl).OfType<string>().Distinct().Take(4).ToList();
        return covers.Count == 4 ? covers : covers.Take(1).ToList();
    }
}

public static class Format
{
    public static string Duration(long ms)
    {
        if (ms <= 0) return "";
        var seconds = ms / 1000;
        return seconds >= 3600 ? $"{seconds / 3600}:{seconds / 60 % 60:00}:{seconds % 60:00}" : $"{seconds / 60}:{seconds % 60:00}";
    }

    public static string SongCount(int count) => count == 1 ? "1 song" : $"{count} songs";

    /// A size as Windows Explorer writes it, in powers of 1024.
    public static string Bytes(long bytes)
    {
        string[] units = ["bytes", "KB", "MB", "GB", "TB"];
        double size = bytes;
        var unit = 0;
        while (size >= 1024 && unit < units.Length - 1) { size /= 1024; unit++; }
        return unit == 0 ? $"{bytes} bytes" : size >= 100 ? $"{size:0} {units[unit]}" : size >= 10 ? $"{size:0.0} {units[unit]}" : $"{size:0.00} {units[unit]}";
    }
}

public static class TextMatching
{
    /// The first match of [pattern] and its capture groups (index 0 is the whole match).
    public static string[]? FirstMatch(this string text, string pattern, RegexOptions options = RegexOptions.None)
    {
        var match = Regex.Match(text, pattern, options | RegexOptions.CultureInvariant);
        return match.Success ? match.Groups.Cast<Group>().Select(group => group.Value).ToArray() : null;
    }

    public static bool Matches(this string text, string pattern) => Regex.IsMatch(text, $@"\A(?:{pattern})\z", RegexOptions.CultureInvariant);

    public static ImmutableArray<T> Arr<T>(this IEnumerable<T> items) => [.. items];
}
