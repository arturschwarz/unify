using System.Text.Json.Serialization;

namespace Unify;

/// A playlist kept on this PC.
public sealed record LocalPlaylist(string Id, string Name, IReadOnlyList<Music> Tracks)
{
    public bool Contains(Music track) => Tracks.Any(other => other.Id == track.Id);

    /// The playlist as the sidebar and pages show it.
    [JsonIgnore] public Music Music => new(Id, Name, Format.SongCount(Tracks.Count), MusicKind.Playlist);
}

/// The playlists made in Unify or imported from CSV files, newest last. They exist only on this PC.
public sealed class LocalPlaylists
{
    private readonly State<IReadOnlyList<LocalPlaylist>> all;
    private readonly string file;

    /// Told the playlists after every change, once saved.
    public Action<IReadOnlyList<LocalPlaylist>>? OnSave;

    public LocalPlaylists(string file)
    {
        this.file = file;
        all = new(AppFiles.Read<List<LocalPlaylist>>(file) ?? []);
    }

    public IReadOnlyList<LocalPlaylist> All => all.Value;

    public LocalPlaylist? Playlist(string id) => All.FirstOrDefault(playlist => playlist.Id == id);

    public LocalPlaylist Add(string name, IReadOnlyList<Music> tracks)
    {
        var playlist = new LocalPlaylist(LocalIds.Playlist + Guid.NewGuid(), name, tracks);
        Save(all.Peek.Append(playlist));
        return playlist;
    }

    public void Remove(string id) => Save(all.Peek.Where(playlist => playlist.Id != id));

    /// Gives the playlist a new name. A blank name changes nothing.
    public void Rename(string id, string name)
    {
        name = name.Trim();
        Change(id, playlist => name.Length == 0 || playlist.Name == name ? playlist : playlist with { Name = name });
    }

    /// Puts [tracks] at the end of the playlist, in order, leaving out those it already has.
    public void Add(IEnumerable<Music> tracks, string id) => Change(id, playlist =>
    {
        var present = playlist.Tracks.Select(track => track.Id).ToHashSet();
        var added = tracks.Where(track => track.Kind == MusicKind.Track && present.Add(track.Id)).ToList();
        return added.Count == 0 ? playlist : playlist with { Tracks = [.. playlist.Tracks, .. added] };
    });

    /// Takes every copy of the tracks out of the playlist.
    public void Remove(IEnumerable<string> trackIds, string id)
    {
        var gone = trackIds.ToHashSet();
        Keep(id, (track, _) => !gone.Contains(track.Id));
    }

    /// Takes out the rows chosen in the playlist's own page, one copy each: a song listed twice keeps the
    /// copy that was not chosen. [positions] count in the playlist's order.
    public void RemoveAt(IReadOnlySet<int> positions, string id) => Keep(id, (_, position) => !positions.Contains(position));

    private void Keep(string id, Func<Music, int, bool> kept) => Change(id, playlist =>
    {
        var tracks = playlist.Tracks.Where(kept).ToList();
        return tracks.Count == playlist.Tracks.Count ? playlist : playlist with { Tracks = tracks };
    });

    private void Change(string id, Func<LocalPlaylist, LocalPlaylist> change)
    {
        var changed = all.Peek.Select(playlist => playlist.Id == id ? change(playlist) : playlist).ToList();
        if (changed.Zip(all.Peek).Any(pair => !ReferenceEquals(pair.First, pair.Second))) Save(changed);
    }

    private void Save(IEnumerable<LocalPlaylist> playlists)
    {
        all.Value = playlists.ToList();
        AppFiles.Write(file, all.Peek);
        OnSave?.Invoke(all.Peek);
    }
}
