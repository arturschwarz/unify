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
    private const double Accepted = 0.6, Confident = 0.93, MinTitle = 0.6, SongBonus = 0.05, AlbumBonus = 0.05, VersionPenalty = 0.25;
    private static readonly string[] VersionWords =
    [
        "live", "remix", "acoustic", "instrumental", "karaoke", "cover", "sped", "slowed", "nightcore",
        "8d", "reverb", "demo", "lyrics", "reaction", "tutorial", "lesson", "edit", "extended",
    ];
    /// Two recordings this close in length are taken for the same version.
    private const int SameLengthMs = 5000;
    /// The words that name another recording: a track that carries one is not matched by the original.
    private static readonly string[] RecordingWords =
        ["live", "remix", "acoustic", "instrumental", "karaoke", "cover", "sped", "slowed", "nightcore", "8d", "demo", "extended"];
    /// What stands between artists, also as YouTube Music writes "and" in other languages.
    private const string ArtistSeparators = @",|&|;|/|\s(?:feat\.?|ft\.?|featuring|with|x|vs\.?|and|und|et|y|e|og|och|en)\s";
    /// What divides an upload's title: "Artist - Title", "Artist | Title", "Title (feat. Artist)".
    private const string TitleSeparators = @"[()\[\]|""“”]|\s[^\p{L}\p{N}\s]+\s";
    private const RegexOptions AnyCase = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
    private const string Parentheticals = @"[(\[][^)\]]*[)\]]";

    private static readonly Lock Gate = new();
    private static Dictionary<string, string>? store;
    /// Named anew when the matching changes, so that songs are looked up again: older matches could be another artist's song.
    private static string StoreFile => AppFiles.PathOf("matches-2.json");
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

    /// Searches the songs shelf for the title and all artists, then for the title and the first artist, then
    /// the videos shelf, until a match is certain. Null when the searches worked and found nothing that
    /// matches; a search that failed throws instead, since it says nothing about whether a recording
    /// exists (the song is tried again rather than skipped).
    public static async Task<string?> Resolve(MatchQuery query)
    {
        if (Known(query.Key) is { } known) return known;
        var texts = SearchTexts(query);
        List<Music> songs = [], videos = [];
        Exception? failure = null;
        (Music Music, double Score)? chosen = null;
        async Task Look(List<Music> shelf, Func<string, Task<List<Music>>> search, string text)
        {
            try { shelf.AddRange(await search(text).ConfigureAwait(false)); }
            catch (Exception error) when (error is not OperationCanceledException) { failure ??= error; }
            chosen = BestMatch(query, songs, videos);
        }
        foreach (var text in texts)
        {
            if (IsCertain(query, chosen)) break;
            await Look(songs, YouTubeMusic.Shared.SearchSongs, text).ConfigureAwait(false);
            // YouTube Music that does not answer is not asked again and again.
            if (failure is not null && songs.Count == 0) throw SearchFailure(failure);
        }
        if (!IsCertain(query, chosen)) await Look(videos, YouTubeMusic.Shared.SearchVideos, texts[0]).ConfigureAwait(false);
        if (chosen is null && failure is null && texts.Count > 1)
            await Look(videos, YouTubeMusic.Shared.SearchVideos, texts[1]).ConfigureAwait(false);
        // A song found already will do; without one, nothing is known.
        if (chosen is null && failure is not null) throw SearchFailure(failure);
        if (chosen is not { } match || !match.Music.Id.StartsWith(YouTubeIds.Track)) return null;
        var videoId = match.Music.Id[YouTubeIds.Track.Length..];
        // Kept only when every search answered: the one that failed may have had the better recording.
        if (failure is null) Remember(query.Key, videoId);
        return videoId;
    }

    /// What to search for: the title with all artists, which finds songs whose first artist has a common
    /// name, then with the first one alone. A remix or live recording is searched for as such.
    public static List<string> SearchTexts(MatchQuery query)
    {
        var artists = query.Artists.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
        var core = CoreTitle(query.Title);
        var normalized = Normalize(query.Title);
        var full = RecordingWords.Any(word => ContainsWord(normalized, word)) ? Regex.Replace(query.Title, @"[()\[\]]", " ") : core;
        return new[] { $"{full} {string.Join(' ', artists.Take(3))}".Trim(), $"{core} {artists.FirstOrDefault()}".Trim() }.Distinct().ToList();
    }

    /// Whether title, artists and length agree so well that no further search is needed.
    public static bool IsCertain(MatchQuery query, (Music Music, double Score)? match) =>
        match is { } found && found.Score >= Confident
        && (query.DurationMs <= 0 || Math.Abs(query.DurationMs - found.Music.DurationMs) <= SameLengthMs);

    /// Why no match could be looked for, keeping YouTube's status (a bot check pauses downloads).
    private static Exception SearchFailure(Exception error) => error is OperationCanceledException ? error
        : new YouTubeFailure("YouTube Music could not be searched for this song: " + error.Message, (error as YouTubeFailure)?.Status);

    /// The candidate with the highest score, if it reaches the accepted score. Songs get a small advantage.
    public static (Music Music, double Score)? BestMatch(MatchQuery query, IEnumerable<Music> songs, IEnumerable<Music> videos) =>
        songs.Select(music => (Music: music, Score: Score(query, music) + SongBonus)).Concat(videos.Select(music => (Music: music, Score: Score(query, music))))
            .Where(candidate => candidate.Score >= Accepted).OrderByDescending(candidate => candidate.Score)
            .Select(candidate => ((Music, double)?)candidate).FirstOrDefault();

    /// Title (45 %), artist (35 %) and duration (20 %), about 0…1, minus versions the original is not and
    /// songs by someone else.
    public static double Score(MatchQuery query, Music candidate)
    {
        var title = TitleSimilarity(query.Title, candidate.Title);
        if (title < MinTitle) return 0;
        var artist = ArtistSimilarity(query.Artists, candidate.Subtitle, candidate.Title, query.Title);
        var total = 0.45 * title + 0.35 * artist + 0.20 * DurationSimilarity(query.DurationMs, candidate.DurationMs);
        var timed = query.DurationMs > 0 && candidate.DurationMs > 0;
        var apart = timed ? Math.Abs(query.DurationMs - candidate.DurationMs) : 0;
        var sameLength = timed && apart <= SameLengthMs;
        string wantedTitle = Normalize(query.Title), wantedAlbum = Normalize(query.Album);
        string foundTitle = Normalize(candidate.Title), foundAlbum = Normalize(candidate.Album);
        foreach (var word in VersionWords)
        {
            if (!ContainsWord(foundTitle, word) || ContainsWord($"{wantedTitle} {wantedAlbum}", word)) continue;
            // "Edit" and "Extended" speak of the length, which says it better.
            if (sameLength && word is ("edit" or "extended")) continue;
            total -= VersionPenalty;
        }
        var versions = RecordingWords.Where(word => ContainsWord(wantedTitle, word)).ToList();
        foreach (var word in versions)
            if (!ContainsWord($"{foundTitle} {foundAlbum}", word) && !(sameLength && word == "extended")) total -= VersionPenalty;
        // Which remix it is stands in the rest of the title: "Song - Someone Remix".
        if (versions.Count > 0)
        {
            var words = wantedTitle.Split(' ').ToHashSet();
            var missing = words.Except($"{foundTitle} {Normalize(candidate.Subtitle)}".Split(' ')).Count();
            total -= 0.3 * missing / words.Count;
        }
        if (apart > 60_000) total -= 0.2;
        if (title < 0.85 && apart > 10_000) total -= 0.2;
        var sameAlbum = wantedAlbum.Length > 0 && wantedAlbum == foundAlbum;
        if (sameAlbum) total += AlbumBonus;
        // The same title by someone else is another song. Only the album can vouch for a name written
        // differently, and not that of a single, which is called like the song.
        var vouched = sameAlbum && wantedAlbum != Normalize(CoreTitle(query.Title)) && apart <= 3000;
        if (artist < 0.7 && !vouched) total -= 0.3;
        return Math.Max(total, 0);
    }

    public static double TitleSimilarity(string wanted, string found)
    {
        var a = Normalize(CoreTitle(wanted));
        if (a.Length == 0) return 0;
        // A video title often wraps the song title: "Artist - Title (Official Video)".
        var best = 0.0;
        foreach (var b in Parts(found, TitleSeparators).Prepend(Regex.Replace(found, Parentheticals, " ")).Prepend(CoreTitle(found)).Select(Normalize).Where(form => form.Length > 0))
        {
            if (Compact(a) == Compact(b)) return 1;
            var edit = 1 - (double)Levenshtein(a, b) / Math.Max(a.Length, b.Length);
            best = Math.Max(Math.Max(best, TokenSimilarity(a, b)), Math.Max(edit, ContainsWord(b, a) ? 0.7 : 0));
        }
        return best;
    }

    /// 1 when all artists are credited, a little less when only some are. A name that merely occurs in
    /// another one ("Alexander" in "Alex Alexander") counts for little.
    public static double ArtistSimilarity(string wanted, string found, string foundTitle, string wantedTitle = "")
    {
        var names = ArtistNames(wanted);
        if (names.Count == 0) return 0.5;
        var channel = Regex.Replace(found, "vevo|- topic|official", " ", AnyCase);
        // An upload names the artists in its title. The song's own title there is no artist.
        var title = Compact(Normalize(CoreTitle(wantedTitle)));
        var credited = Parts(foundTitle, TitleSeparators).SelectMany(part => ArtistNames(Regex.Replace(part, @"\b(feat|ft|by)\b\.?", ",", AnyCase)))
            .Where(name => name != title).Concat(ArtistNames(channel)).ToHashSet();
        var words = Parts(wanted, ArtistSeparators).Select(Normalize).Where(name => name.Length > 0).ToList();
        var normalizedChannel = Normalize(channel);
        if (names.All(credited.Contains)) return 1;
        if (words.Count > 1 && words.All(name => ContainsWord(normalizedChannel, name))) return 1;
        if (credited.Contains(names[0])) return 0.9;
        if (names.Any(credited.Contains)) return 0.75;
        var haystack = $"{normalizedChannel} {Normalize(foundTitle)}";
        if (words.Any(name => ContainsWord(haystack, name))) return 0.4;
        return TokenSimilarity(Normalize(wanted), normalizedChannel) * 0.4;
    }

    /// The artists a line credits, each written so that spacing and a leading "The" do not count.
    private static List<string> ArtistNames(string text) =>
        Parts(text, ArtistSeparators).Select(name => Compact(Regex.Replace(Normalize(name), "^the ", ""))).Where(name => name.Length > 0).ToList();

    private static string[] Parts(string text, string separators) => Regex.Replace(text, separators, "\n", AnyCase).Split('\n');

    private static string Compact(string text) => text.Replace(" ", "");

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
