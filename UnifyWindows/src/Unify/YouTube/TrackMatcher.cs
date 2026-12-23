using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Unify;

/// What is known of a track that has to be found on YouTube Music.
public sealed record MatchQuery(string Key, string Title, string Artists, int DurationMs, string Album = "");

/// Finds the YouTube Music recording of a track known by title, artists and duration: every Spotify
/// track plays through its match. Matches are kept on the PC, so a track is looked up once.
public static class TrackMatcher
{
    private const double Accepted = 0.55, Confident = 0.8, MinTitle = 0.45, SongBonus = 0.05, AlbumBonus = 0.05, VersionPenalty = 0.25;
    private static readonly string[] VersionWords =
    [
        "live", "remix", "acoustic", "instrumental", "karaoke", "cover", "sped", "slowed", "nightcore",
        "8d", "reverb", "demo", "lyrics", "reaction", "tutorial", "lesson", "edit", "extended",
    ];
    private const string Parentheticals = @"[(\[][^)\]]*[)\]]";

    private static readonly Lock Gate = new();
    private static Dictionary<string, string>? store;
    private static string StoreFile => AppFiles.PathOf("matches.json");
    private static Dictionary<string, string> Store => store ??= AppFiles.Read<Dictionary<string, string>>(StoreFile) ?? [];

    public static string? Known(string key) { lock (Gate) return Store.GetValueOrDefault(key); }

    private static void Remember(string key, string videoId)
    {
        lock (Gate) { Store[key] = videoId; AppFiles.Write(StoreFile, Store); }
    }

    public static void Forget(string key)
    {
        lock (Gate) if (Store.Remove(key)) AppFiles.Write(StoreFile, Store);
    }

    /// Searches the songs shelf, then the videos shelf when no song is a confident match. Null when the
    /// searches worked and found nothing that matches; a search that failed throws instead, since it
    /// says nothing about whether a recording exists (the song is tried again rather than skipped).
    public static async Task<string?> Resolve(MatchQuery query)
    {
        if (Known(query.Key) is { } known) return known;
        var text = $"{CoreTitle(query.Title)} {query.Artists.Split(',')[0].Trim()}".Trim();
        List<Music> songs;
        try { songs = await YouTubeMusic.Shared.SearchSongs(text).ConfigureAwait(false); }
        catch (Exception error) { throw SearchFailure(error); }
        var chosen = BestMatch(query, songs, []);
        if (chosen is null || chosen.Value.Score < Confident)
        {
            try { chosen = BestMatch(query, songs, await YouTubeMusic.Shared.SearchVideos(text).ConfigureAwait(false)); }
            // A song found already will do; without one, nothing is known.
            catch (Exception error) { if (chosen is null) throw SearchFailure(error); }
        }
        if (chosen is not { } match || !match.Music.Id.StartsWith(YouTubeIds.Track)) return null;
        var videoId = match.Music.Id[YouTubeIds.Track.Length..];
        Remember(query.Key, videoId);
        return videoId;
    }

    /// Why no match could be looked for, keeping YouTube's status (a bot check pauses downloads).
    private static Exception SearchFailure(Exception error) => error is OperationCanceledException ? error
        : new YouTubeFailure("YouTube Music could not be searched for this song: " + error.Message, (error as YouTubeFailure)?.Status);

    /// The candidate with the highest score, if it reaches the accepted score. Songs get a small advantage.
    public static (Music Music, double Score)? BestMatch(MatchQuery query, IEnumerable<Music> songs, IEnumerable<Music> videos) =>
        songs.Select(music => (Music: music, Score: Score(query, music) + SongBonus)).Concat(videos.Select(music => (Music: music, Score: Score(query, music))))
            .Where(candidate => candidate.Score >= Accepted).OrderByDescending(candidate => candidate.Score)
            .Select(candidate => ((Music, double)?)candidate).FirstOrDefault();

    /// 0…1: title (45 %), artist (35 %) and duration (20 %), minus versions the original is not.
    public static double Score(MatchQuery query, Music candidate)
    {
        var title = TitleSimilarity(query.Title, candidate.Title);
        if (title < MinTitle) return 0;
        var total = 0.45 * title + 0.35 * ArtistSimilarity(query.Artists, candidate.Subtitle, candidate.Title)
            + 0.20 * DurationSimilarity(query.DurationMs, candidate.DurationMs);
        var wanted = Normalize(query.Title + " " + query.Album);
        var found = Normalize(candidate.Title);
        foreach (var word in VersionWords)
            if (ContainsWord(found, word) && !ContainsWord(wanted, word)) total -= VersionPenalty;
        if (query.DurationMs > 0 && candidate.DurationMs > 0 && Math.Abs(query.DurationMs - candidate.DurationMs) > 60_000) total -= 0.2;
        if (query.Album.Length > 0 && Normalize(query.Album) == Normalize(candidate.Album)) total += AlbumBonus;
        return Math.Clamp(total, 0, 1);
    }

    public static double TitleSimilarity(string wanted, string found)
    {
        var a = Normalize(CoreTitle(wanted));
        if (a.Length == 0) return 0;
        // A video title often wraps the song title: "Artist - Title (Official Video)".
        var bare = Regex.Replace(found, Parentheticals, " ");
        var dash = bare.IndexOf(" - ", StringComparison.Ordinal);
        var best = 0.0;
        foreach (var b in new[] { CoreTitle(found), bare, dash < 0 ? "" : bare[(dash + 3)..] }.Select(Normalize).Where(form => form.Length > 0).Distinct())
        {
            if (a == b) return 1;
            var edit = 1 - (double)Levenshtein(a, b) / Math.Max(a.Length, b.Length);
            best = Math.Max(Math.Max(best, TokenSimilarity(a, b)), Math.Max(edit, ContainsWord(b, a) ? 0.9 : 0));
        }
        return best;
    }

    public static double ArtistSimilarity(string wanted, string found, string foundTitle)
    {
        var names = wanted.Split([",", "&", " feat.", " ft.", " x "], StringSplitOptions.None).Select(Normalize).Where(name => name.Length > 0).ToList();
        if (names.Count == 0) return 0.5;
        var primary = names[0];
        var channel = Normalize(Regex.Replace(found, "vevo|- topic|official", " ", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant));
        var haystack = $"{channel} {Normalize(foundTitle)}";
        if (channel.Length > 0 && (channel == primary || ContainsWord(haystack, primary) || channel.Replace(" ", "") == primary.Replace(" ", ""))) return 1;
        if (names.Any(name => ContainsWord(haystack, name))) return 0.8;
        return TokenSimilarity(primary, channel) * 0.8;
    }

    public static double DurationSimilarity(int wanted, int found)
    {
        if (wanted <= 0 || found <= 0) return 0.5;
        var seconds = Math.Abs(wanted - found) / 1000.0;
        return seconds <= 2 ? 1 : seconds >= 30 ? 0 : 1 - (seconds - 2) / 28;
    }

    public static string Normalize(string text)
    {
        var plain = new StringBuilder();
        foreach (var letter in text.ToLowerInvariant().Normalize(NormalizationForm.FormD))
            if (CharUnicodeInfo.GetUnicodeCategory(letter) != UnicodeCategory.NonSpacingMark) plain.Append(letter);
        return Regex.Replace(plain.ToString().Normalize(NormalizationForm.FormC).Replace("&", " and "), @"[^\p{L}\p{N}]+", " ").Trim();
    }

    /// "Song - Remastered 2011", "Song (feat. X)" and "Song [Live]" all compare as "Song".
    public static string CoreTitle(string text)
    {
        var core = Regex.Replace(text, Parentheticals, " ");
        core = Regex.Replace(core, @"\s+-\s+.*$", " ");
        core = Regex.Replace(core, @"\s(feat|ft)\.?\s.*$", " ", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant).Trim();
        return core.Length == 0 ? text : core;
    }

    private static bool ContainsWord(string text, string word) => word.Length > 0 && $" {text} ".Contains($" {word} ", StringComparison.Ordinal);

    private static double TokenSimilarity(string a, string b)
    {
        var first = a.Split(' ', StringSplitOptions.RemoveEmptyEntries).ToHashSet();
        var second = b.Split(' ', StringSplitOptions.RemoveEmptyEntries).ToHashSet();
        return first.Count == 0 || second.Count == 0 ? 0 : (double)first.Intersect(second).Count() / first.Union(second).Count();
    }

    private static int Levenshtein(string a, string b)
    {
        var previous = Enumerable.Range(0, b.Length + 1).ToArray();
        for (var i = 1; i <= a.Length; i++)
        {
            var current = new int[b.Length + 1];
            current[0] = i;
            for (var j = 1; j <= b.Length; j++)
                current[j] = Math.Min(Math.Min(current[j - 1], previous[j]) + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
            previous = current;
        }
        return previous[b.Length];
    }
}
