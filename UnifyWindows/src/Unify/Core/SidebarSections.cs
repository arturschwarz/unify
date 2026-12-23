namespace Unify;

/// The sidebar's movable sections. Home stays on top; these follow in the order chosen.
public enum SidebarSection { Spotify, YoutubeMusic, SoundCloud, Local, Files }

public enum Direction { Up, Down }

public static class SidebarSections
{
    public static readonly IReadOnlyList<SidebarSection> All = Enum.GetValues<SidebarSection>();

    public static string Title(this SidebarSection section) => section switch
    {
        SidebarSection.Spotify => "Spotify",
        SidebarSection.YoutubeMusic => "YouTube Music",
        SidebarSection.SoundCloud => "SoundCloud",
        SidebarSection.Local => "Local Playlists",
        _ => "Local Audio Files",
    };

    /// The saved order with every section present once: unknown names are dropped, and sections the saved
    /// order does not know (added by an update) go last in their default place.
    public static IReadOnlyList<SidebarSection> Arranged(IEnumerable<string> saved) =>
        saved.Select(name => Enum.TryParse<SidebarSection>(name, true, out var section) && Enum.IsDefined(section) ? section : (SidebarSection?)null)
            .OfType<SidebarSection>().Concat(All).Distinct().ToList();

    /// [order] with [section] swapped past its neighbour among the sections shown, so a move is always
    /// visible even when sections between are hidden (an account not signed in).
    public static IReadOnlyList<SidebarSection> Moving(SidebarSection section, Direction direction, IReadOnlyList<SidebarSection> order,
        IReadOnlySet<SidebarSection> shown)
    {
        var result = order.ToList();
        var index = result.IndexOf(section);
        if (index < 0) return order;
        var step = direction == Direction.Up ? -1 : 1;
        var target = index + step;
        while (target >= 0 && target < result.Count && !shown.Contains(result[target])) target += step;
        if (target < 0 || target >= result.Count) return order;
        (result[index], result[target]) = (result[target], result[index]);
        return result;
    }

    /// [order] with [section] first or last.
    public static IReadOnlyList<SidebarSection> MovingTo(SidebarSection section, Direction edge, IReadOnlyList<SidebarSection> order)
    {
        var others = order.Where(other => other != section);
        return (edge == Direction.Up ? others.Prepend(section) : others.Append(section)).ToList();
    }

    /// [order] with [section] at place [index] among the sections shown; the hidden ones keep their places
    /// among the others.
    public static IReadOnlyList<SidebarSection> Placing(SidebarSection section, int index, IReadOnlyList<SidebarSection> order,
        IReadOnlySet<SidebarSection> shown)
    {
        var result = order.Where(other => other != section).ToList();
        var others = result.Where(shown.Contains).ToList();
        if (index < others.Count) result.Insert(result.IndexOf(others[index]), section);
        else if (others.Count > 0) result.Insert(result.IndexOf(others[^1]) + 1, section);
        else result.Add(section);
        return result;
    }
}
