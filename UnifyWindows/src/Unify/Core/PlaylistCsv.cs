using System.Text;

namespace Unify;

/// The CSV files the Android and Mac apps write with "Export as CSV": a header row, then one row per track
/// with its playlist, source, id, title, artists, album, duration, picture and link. The id is the track's
/// reference in its source. Unify reads them and writes them the same way, so any app opens the others'.
public static class PlaylistCsv
{
    private static readonly string[] Header = ["playlist", "source", "id", "title", "artists", "album", "duration_ms", "image_url", "url"];

    /// [tracks] as the playlist [name]: rows end in CRLF, and a field is quoted where it holds a comma, a
    /// quote or a line break, or begins or ends with a space. [filePath] gives where an audio file is.
    public static string Write(string name, IEnumerable<Music> tracks, Func<Music, string?>? filePath = null)
    {
        var text = new StringBuilder(Row(Header));
        foreach (var track in tracks)
            text.Append(Row([name, SourceName(track.Source), track.Id, track.Title, track.Subtitle, track.Album,
                track.DurationMs > 0 ? track.DurationMs.ToString() : "", track.ImageUrl ?? "", Link(track, filePath)]));
        return text.ToString();
    }

    private static string SourceName(MusicSource source) => source switch
    {
        MusicSource.Spotify => "spotify",
        MusicSource.YoutubeMusic => "youtube_music",
        MusicSource.SoundCloud => "soundcloud",
        _ => "local",
    };

    private static string Link(Music track, Func<Music, string?>? filePath)
    {
        if (track.Id.StartsWith("spotify:track:")) return "https://open.spotify.com/track/" + track.Id["spotify:track:".Length..];
        if (track.Id.StartsWith(YouTubeIds.Track)) return "https://music.youtube.com/watch?v=" + track.Id[YouTubeIds.Track.Length..];
        return track.IsLocalFile && filePath?.Invoke(track) is { } path ? new Uri(path).AbsoluteUri : "";
    }

    private static string Row(IEnumerable<string> values) => string.Join(",", values.Select(value =>
        value.AsSpan().ContainsAny(",\"\n\r") || value != value.Trim(' ', '\t') ? "\"" + value.Replace("\"", "\"\"") + "\"" : value)) + "\r\n";

    /// [Skipped] counts rows left out: files on the phone, add-on tracks and rows without a usable id.
    public sealed record Imported(string Name, IReadOnlyList<Music> Tracks, int Skipped);

    public static Imported Read(byte[] data, string fallbackName)
    {
        string text;
        try { text = new UTF8Encoding(false, true).GetString(data); } catch { throw new Failure("The file is not UTF-8 text."); }
        return Read(text, fallbackName);
    }

    public static Imported Read(string text, string fallbackName)
    {
        var rows = Parse(text.TrimStart('\uFEFF')).Where(row => row.Any(field => field.Trim().Length > 0)).ToList();
        if (rows.Count == 0) throw new Failure("The file is empty.");
        var header = rows[0].Select(name => name.Trim().ToLowerInvariant()).ToList();
        if (!header.Contains("id")) throw new Failure("This file is not an exported playlist.");

        string Value(IReadOnlyList<string> row, string column)
        {
            var index = header.IndexOf(column);
            return index >= 0 && index < row.Count ? row[index].Trim() : "";
        }

        var body = rows.Skip(1).ToList();
        var tracks = body.Where(row => IsPlayable(Value(row, "id"))).Select(row =>
        {
            var (id, title, image) = (Value(row, "id"), Value(row, "title"), Value(row, "image_url"));
            return new Music(id, title.Length == 0 ? id.Split(':')[^1] : title, Value(row, "artists"), MusicKind.Track,
                image.StartsWith("https://") ? image : null, Math.Max(0, int.TryParse(Value(row, "duration_ms"), out var ms) ? ms : 0), Value(row, "album"));
        }).ToList();
        if (tracks.Count == 0) throw new Failure("None of the songs in this file can be played on the PC.");
        var name = body.Select(row => Value(row, "playlist")).FirstOrDefault(found => found.Length > 0) ?? fallbackName;
        return new Imported(name, tracks, body.Count - tracks.Count);
    }

    /// Whether the PC can play the track an id names.
    private static bool IsPlayable(string id)
    {
        foreach (var prefix in new[] { "spotify:track:", YouTubeIds.Track }) if (id.StartsWith(prefix)) return id.Length > prefix.Length;
        return id.StartsWith(SoundCloudIds.Track) && long.TryParse(id[SoundCloudIds.Track.Length..], out _);
    }

    /// RFC 4180: quoted fields may hold commas, quotes and line breaks.
    public static List<List<string>> Parse(string text)
    {
        var rows = new List<List<string>>();
        var row = new List<string>();
        var field = new StringBuilder();
        var quoted = false;
        void EndField() { row.Add(field.ToString()); field.Clear(); }
        for (var index = 0; index < text.Length; index++)
        {
            var c = text[index];
            if (quoted)
            {
                if (c != '"') field.Append(c);
                else if (index + 1 < text.Length && text[index + 1] == '"') { field.Append(c); index++; }
                else quoted = false;
                continue;
            }
            switch (c)
            {
                case '"': quoted = true; break;
                case ',': EndField(); break;
                case '\r': break;
                case '\n': EndField(); rows.Add(row); row = []; break;
                default: field.Append(c); break;
            }
        }
        if (field.Length > 0 || row.Count > 0) { EndField(); rows.Add(row); }
        return rows;
    }
}
