using System.Globalization;

namespace Unify;

/// A column of the songs table a list can be sorted by.
public enum TrackColumn { Title, Artist, Album, Source, Duration }

/// How a playlist's tracks are listed and played: in an order of the list itself, or by a column.
public sealed record TrackOrder(string Name, TrackColumn? Column = null, bool Ascending = true)
{
    public static readonly TrackOrder Original = new("original"), RecentlyAdded = new("recentlyAdded"), Reversed = new("reversed");
    /// The orders of the list itself, before the column sorts.
    public static readonly IReadOnlyList<TrackOrder> ListOrders = [Original, RecentlyAdded, Reversed];

    /// A column's order, saved as "title" or "title-descending".
    public static TrackOrder By(TrackColumn column, bool ascending) =>
        new(column.ToString().ToLowerInvariant() + (ascending ? "" : "-descending"), column, ascending);

    public static TrackOrder? Parse(string? name) =>
        ListOrders.Concat(Enum.GetValues<TrackColumn>().SelectMany(column => new[] { By(column, true), By(column, false) }))
            .FirstOrDefault(order => order.Name == name);

    public string Label => Column is { } column ? $"{column.Label()}, {(Ascending ? "Ascending" : "Descending")}"
        : this == Original ? "Playlist Order" : this == RecentlyAdded ? "Recently Added" : "Reverse Order";
}

/// A playlist's tracks in the service's own order, with when each was added where the service says.
public sealed record TrackList(IReadOnlyList<Music> Tracks, IReadOnlyList<DateTimeOffset?>? AddedAt = null, bool NewestFirst = false)
{
    public static readonly TrackList Empty = new([]);

    /// Whether every track has its place in the dates.
    public bool Dated => AddedAt is { Count: > 0 } && AddedAt.Count == Tracks.Count;

    /// The tracks in [order]. Without any dates, "recently added" goes by the service's order.
    public IReadOnlyList<Music> Ordered(TrackOrder order) => order == TrackOrder.Original ? Tracks : Places(order).Select(place => Tracks[place]).ToList();

    /// Where each track listed in [order] is in the service's order.
    public IReadOnlyList<int> Places(TrackOrder order)
    {
        var places = Enumerable.Range(0, Tracks.Count).ToList();
        if (order.Column is { } column)
        {
            // Words compare as Explorer does (case, accents and numbers in them); songs without the value go
            // last either way, and equal ones keep the list's order.
            places.Sort((first, second) =>
            {
                var (a, b) = (Tracks[first], Tracks[second]);
                bool noA, noB;
                int result;
                if (column == TrackColumn.Duration)
                {
                    (noA, noB) = (a.DurationMs == 0, b.DurationMs == 0);
                    result = a.DurationMs.CompareTo(b.DurationMs);
                }
                else
                {
                    var (x, y) = (Text(a, column), Text(b, column));
                    (noA, noB) = (x.Length == 0, y.Length == 0);
                    result = Natural.Compare(x, y);
                }
                if (noA != noB) return noA ? 1 : -1;
                return result == 0 ? first.CompareTo(second) : order.Ascending ? result : -result;
            });
            return places;
        }
        if (order == TrackOrder.Reversed) places.Reverse();
        else if (order == TrackOrder.RecentlyAdded)
        {
            // Tracks added together keep their order; undated ones go last.
            if (Dated && AddedAt!.Any(date => date is not null))
                return places.OrderByDescending(place => AddedAt![place] ?? DateTimeOffset.MinValue).ThenBy(place => place).ToList();
            if (!NewestFirst) places.Reverse();
        }
        return places;
    }

    /// What the songs table shows of [track] in [column].
    public static string Text(Music track, TrackColumn column) => column switch
    {
        TrackColumn.Title => track.Title,
        TrackColumn.Artist => track.Subtitle,
        TrackColumn.Album => track.Album,
        TrackColumn.Source => track.Source.Label(),
        _ => track.Duration,
    };
}

public static class TrackColumns
{
    public static string Label(this TrackColumn column) => column == TrackColumn.Duration ? "Time" : column.ToString();
}

/// Text compared as a person sorts it: ignoring case, and "Track 2" before "Track 10".
public static class Natural
{
    public static int Compare(string a, string b) =>
        CultureInfo.CurrentCulture.CompareInfo.Compare(a, b, CompareOptions.IgnoreCase | CompareOptions.NumericOrdering);
}

/// Searching within a list of tracks.
public static class TrackSearch
{
    /// The places in [tracks] of those whose title, artist or album hold every word of [query], ignoring
    /// case and accents; all of them for an empty query.
    public static IReadOnlyList<int> Places(IReadOnlyList<Music> tracks, string query)
    {
        var words = query.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        var all = Enumerable.Range(0, tracks.Count);
        if (words.Length == 0) return all.ToList();
        return all.Where(index =>
        {
            var text = $"{tracks[index].Title} {tracks[index].Subtitle} {tracks[index].Album}";
            return words.All(word => Contains(text, word));
        }).ToList();
    }

    public static bool Contains(string text, string word) =>
        CultureInfo.InvariantCulture.CompareInfo.IndexOf(text, word, CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) >= 0;
}
