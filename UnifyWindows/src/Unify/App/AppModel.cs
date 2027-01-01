namespace Unify;

public enum SignInStage { Idle, Working, AwaitingCode, Failed }
public sealed record SpotifySignIn(SignInStage Stage, int CodeLength = 0, string Message = "")
{
    public static readonly SpotifySignIn Idle = new(SignInStage.Idle), Working = new(SignInStage.Working);
}

/// The accounts, the libraries they open and what each page shows. On the UI thread.
public sealed class AppModel
{
    private const int VisitedLimit = 100;
    private const string CoversKey = "library.playlistCovers", ProfileKey = "spotify.profile";
    /// How many artists a search shows at most.
    public const int SearchedArtists = 12;
    /// How many playlists of each service a search shows at most.
    public const int SearchedPlaylists = 12;

    // Pages

    private readonly State<SidebarItem> selection = new(SidebarItem.Home);
    private readonly State<List<SidebarItem>> visited = new([]);
    private bool goingBack;

    /// The page shown. Each page left is remembered, whether by the sidebar or a link, so Back returns to it.
    public SidebarItem Selection
    {
        get => selection.Value;
        set
        {
            var before = selection.Peek;
            if (value.Equals(before)) return;
            selection.Value = value;
            if (goingBack) return;
            visited.Peek.Add(before);
            if (visited.Peek.Count > VisitedLimit) visited.Peek.RemoveAt(0);
            visited.Touch();
        }
    }

    /// The pages left, the latest last.
    public IReadOnlyList<SidebarItem> Visited => visited.Value;

    /// Shows [item], leaving the large player if it is open.
    public void Open(SidebarItem item)
    {
        NowPlayingShown = false;
        Selection = item;
    }

    public bool CanGoBack => Visited.Any(IsOpenable);

    /// Returns to the page shown before this one, passing over pages gone since (a playlist removed, an
    /// account signed out). Going back from the search's results clears the search and folds the
    /// header's field back into its button.
    public void GoBack()
    {
        var leavingSearch = selection.Peek.Equals(SidebarItem.Search);
        while (visited.Peek.Count > 0)
        {
            var previous = visited.Peek[^1];
            visited.Peek.RemoveAt(visited.Peek.Count - 1);
            visited.Touch();
            if (!IsOpenable(previous) || previous.Equals(selection.Peek)) continue;
            goingBack = true;
            try { Open(previous); } finally { goingBack = false; }
            if (!leavingSearch) return;
            SearchQuery = "";
            searchResets.Value++;
            return;
        }
    }

    private bool IsOpenable(SidebarItem item) => item.Kind switch
    {
        PageKind.Playlist => CanOpen(item.Playlist!),
        PageKind.LocalFolder => item.Folder == LocalFileIds.AddedFiles || LocalFiles.Shared.Folder(item.Folder!) is not null,
        PageKind.SpotifyLiked => SpotifyUser is not null,
        PageKind.SoundCloudLikes => SoundCloudAccount is not null,
        _ => true,
    };

    // The large player

    private readonly State<bool> nowPlayingShown = new(false), nowPlayingOnScreen = new(false), videoFullScreen = new(false), trayPlayerShown = new(false);

    /// Whether the large player covers the window.
    public bool NowPlayingShown
    {
        get => nowPlayingShown.Value;
        set
        {
            nowPlayingShown.Value = value;
            if (value) nowPlayingOnScreen.Value = true;
            else videoFullScreen.Value = false;
        }
    }

    /// Whether any of the large player is in the window, its slide away included.
    public bool NowPlayingOnScreen { get => nowPlayingOnScreen.Value; set => nowPlayingOnScreen.Value = value; }
    /// Whether the music video fills the screen, with its own controls over it.
    public bool VideoFullScreen { get => videoFullScreen.Value; set => videoFullScreen.Value = value; }
    /// Whether the tray player is open, which plays the video behind its controls.
    public bool TrayPlayerShown { get => trayPlayerShown.Value; set => trayPlayerShown.Value = value; }
    /// The music video beside the audio, kept here so it can load before the large player opens.
    public MusicVideo Video { get; } = new();

    // Search

    private readonly State<string> searchQuery = new("");
    private readonly State<int> searchSubmissions = new(0), searchResets = new(0);

    /// The text of the header's search field, kept while other pages are shown.
    public string SearchQuery { get => searchQuery.Value; set => searchQuery.Value = value; }
    /// Counts Enter presses in the search field, each of which searches at once.
    public int SearchSubmissions { get => searchSubmissions.Value; set => searchSubmissions.Value = value; }
    /// Counts the times the search was cleared from elsewhere: the header's field closes each time.
    public int SearchResets => searchResets.Value;

    // Accounts and libraries

    private readonly State<string?> spotifyUser = new(null);
    private readonly State<SpotifyProfile?> spotifyProfile = new(Settings.Shared.Get<SpotifyProfile>(ProfileKey));
    private readonly State<YouTubeAccountInfo?> youTubeAccount = new(null);
    private readonly State<SoundCloudAccountInfo?> soundCloudAccount = new(null);
    private readonly State<IReadOnlyList<Music>> spotifyPlaylists = new([]), youTubePlaylists = new([]), soundCloudPlaylists = new([]);
    private readonly State<Dictionary<MusicSource, string>> libraryErrors = new([]);
    private readonly State<Dictionary<string, string[]>> playlistCovers = new(Settings.Shared.Get<Dictionary<string, string[]>>(CoversKey) ?? []);
    private readonly State<bool> loadingLibraries = new(false);
    private readonly State<SpotifySignIn> spotifySignIn = new(SpotifySignIn.Idle);

    public string? SpotifyUser { get => spotifyUser.Value; internal set => spotifyUser.Value = value; }
    /// The display name and picture of the Spotify user, kept between launches.
    public SpotifyProfile? SpotifyProfile { get => spotifyProfile.Value; internal set => spotifyProfile.Value = value; }
    public YouTubeAccountInfo? YouTubeAccountInfo { get => youTubeAccount.Value; internal set => youTubeAccount.Value = value; }
    public SoundCloudAccountInfo? SoundCloudAccount { get => soundCloudAccount.Value; internal set => soundCloudAccount.Value = value; }
    /// The accounts' playlists, kept between launches: the sidebar shows them at once, and without the
    /// network, so downloaded ones can be opened offline.
    public IReadOnlyList<Music> SpotifyPlaylists { get => spotifyPlaylists.Value; internal set { spotifyPlaylists.Value = value; SaveLibrary(); } }
    public IReadOnlyList<Music> YouTubePlaylists { get => youTubePlaylists.Value; internal set { youTubePlaylists.Value = value; SaveLibrary(); } }
    public IReadOnlyList<Music> SoundCloudPlaylists { get => soundCloudPlaylists.Value; internal set { soundCloudPlaylists.Value = value; SaveLibrary(); } }
    public string? LibraryError(MusicSource source) => libraryErrors.Value.GetValueOrDefault(source);
    public bool LoadingLibraries => loadingLibraries.Value;
    public SpotifySignIn SpotifySignIn { get => spotifySignIn.Value; private set => spotifySignIn.Value = value; }
    public bool HasAccount => SpotifyUser is not null || YouTubeAccountInfo is not null || SoundCloudAccount is not null;

    private sealed record LibrarySnapshot(IReadOnlyList<Music> Spotify, IReadOnlyList<Music> YoutubeMusic, IReadOnlyList<Music> SoundCloud);
    private readonly string libraryFile;
    private void SaveLibrary() => AppFiles.Write(libraryFile, new LibrarySnapshot(spotifyPlaylists.Peek, youTubePlaylists.Peek, soundCloudPlaylists.Peek));

    private TaskCompletionSource<string>? codeAsked;
    private readonly Dictionary<string, TrackList> trackCache = [];
    /// Moves on when a list read before is changed here (songs added to a service's playlist), so the
    /// pages that show it read it again.
    private readonly State<int> trackCacheEdits = new(0);
    /// Lists being read, so a page and a double-click on its sidebar row share one request.
    private readonly Dictionary<string, Task<TrackList>> trackLoads = [];

    public ListeningHistory History { get; }
    public LocalPlaylists Local { get; }
    public HomeFeed Home { get; } = new();

    // What is asked of the user: each shows a dialog over the window while it is set.

    private readonly State<bool> creatingPlaylist = new(false), onboarding = new(false);
    private readonly State<PlaylistAddition?> addingToPlaylist = new(null);
    private readonly State<Music?> playlistToRemove = new(null), playlistToRename = new(null), localFolderToRemove = new(null);
    private readonly State<IReadOnlyList<Music>?> localFilesToRemove = new(null);
    private readonly State<Notice?> notice = new(null);

    /// Whether the name of a new local playlist is being asked for.
    public bool CreatingPlaylist { get => creatingPlaylist.Value; set => creatingPlaylist.Value = value; }
    public PlaylistAddition? AddingToPlaylist { get => addingToPlaylist.Value; set => addingToPlaylist.Value = value; }
    public Music? PlaylistToRemove { get => playlistToRemove.Value; set => playlistToRemove.Value = value; }
    public Music? PlaylistToRename { get => playlistToRename.Value; set => playlistToRename.Value = value; }
    /// Local audio files whose removal from Unify is being confirmed.
    public IReadOnlyList<Music>? LocalFilesToRemove { get => localFilesToRemove.Value; set => localFilesToRemove.Value = value; }
    /// An added folder whose removal from Unify is being confirmed.
    public Music? LocalFolderToRemove { get => localFolderToRemove.Value; set => localFolderToRemove.Value = value; }
    public Notice? Notice { get => notice.Value; set => notice.Value = value; }
    /// Whether the introduction covers the window: at the first launch only.
    public bool Onboarding => onboarding.Value;

    public AppModel(ListeningHistory? history = null, LocalPlaylists? local = null, string? library = null)
    {
        History = history ?? new(AppFiles.PathOf("listening-history.json"));
        Local = local ?? new(AppFiles.PathOf("playlists.json"));
        libraryFile = library ?? AppFiles.PathOf("library.json");
        if (AppFiles.Read<LibrarySnapshot>(libraryFile) is { } saved)
        {
            spotifyPlaylists.Value = saved.Spotify ?? [];
            youTubePlaylists.Value = saved.YoutubeMusic ?? [];
            soundCloudPlaylists.Value = saved.SoundCloud ?? [];
        }
        sidebarSections = new(SidebarSections.Arranged(Settings.Shared.Get<string[]>(Preferences.SidebarSections) ?? []));
        Home.Taste = TasteArtists;
        // Someone with playlists, plays or files skips the introduction. Signed-in accounts are known only in `Start`.
        if (!Settings.Shared.Get(Preferences.OnboardingDone, false))
        {
            if (History.Plays.Count == 0 && Local.All.Count == 0 && LocalFiles.Shared.All.Count == 0) onboarding.Value = true;
            else Settings.Shared.Set(Preferences.OnboardingDone, true);
        }
        // A downloaded local playlist follows its playlist: new songs are fetched, removed ones let go.
        Local.OnSave = playlists =>
        {
            foreach (var kept in Downloads.Shared.Manifest.Collections.Where(list => list.Id.StartsWith(LocalIds.Playlist)).ToList())
            {
                if (playlists.FirstOrDefault(playlist => playlist.Id == kept.Id) is { } playlist) Downloads.Shared.Update(playlist.Music, playlist.Tracks);
                else Downloads.Shared.Remove(kept.Id);
            }
        };
    }

    private bool started;

    public async Task Start()
    {
        if (started) return;
        started = true;
        Player.Shared.OnListened = (track, context) => History.Record(track, context);
        Updater.Shared.Start();
        Player.Shared.OnTrackStarted = Updater.Shared.CheckSoon;
        Player.Shared.ListedOrder = context =>
        {
            var page = PageFor(context);
            return CachedList(page)?.Ordered(Order(page));
        };
        // Files put in the added folders since the last launch appear, deleted ones drop out.
        _ = RescanFolders();
        SpotifyUser = SpotifySession.Shared.Username;
        YouTubeAccountInfo = YouTubeAccount.Shared.Info;
        SoundCloudAccount = SoundCloud.Shared.Info;
        if (onboarding.Peek && HasAccount) FinishOnboarding();
        // Once the accounts are read, so a song from one of them can be opened.
        if (!onboarding.Peek && Prefs.ResumeAtLaunch.Value) Player.Shared.PlayRestored();
        _ = Home.Refresh();
        await RefreshLibraries();
    }

    private async Task RescanFolders()
    {
        foreach (var folder in LocalFiles.Shared.Folders) await RescanLocalFolder(folder.Id);
    }

    /// Closes the introduction for good, signed in or not.
    public void FinishOnboarding()
    {
        onboarding.Value = false;
        Settings.Shared.Set(Preferences.OnboardingDone, true);
    }

    /// Shows the introduction again, from Settings.
    public void ShowOnboarding()
    {
        NowPlayingShown = false;
        onboarding.Value = true;
    }

    public async Task RefreshLibraries()
    {
        loadingLibraries.Value = true;
        try { await Task.WhenAll(RefreshSpotify(), RefreshYouTube(), RefreshSoundCloud()); }
        finally { loadingLibraries.Value = false; }
        // Outside the library refresh, so the sidebar's progress does not wait for it.
        _ = RefreshDownloadedLists();
        _ = RefreshLikes();
    }

    // Likes

    private readonly State<HashSet<string>> likedIds = new([]);
    private readonly State<HashSet<MusicSource>> likesKnown = new([]);
    /// Songs whose like or unlike is on its way.
    private readonly HashSet<string> likesSending = [];

    /// Whether [music] can be liked here: a song of a service signed in, whose likes are known.
    public bool CanLike(Music music) => music.Kind == MusicKind.Track && likesKnown.Value.Contains(music.Source) && music.Source switch
    {
        MusicSource.Spotify => SpotifyUser is not null && music.Id.StartsWith("spotify:track:"),
        MusicSource.YoutubeMusic => YouTubeAccountInfo is not null && music.Id.StartsWith(YouTubeIds.Track),
        MusicSource.SoundCloud => SoundCloudAccount is not null && music.Id.StartsWith(SoundCloudIds.Track),
        _ => false,
    };

    public bool IsLiked(Music music) => likedIds.Value.Contains(music.Id);

    /// The name of the list a song's like puts it in.
    public static string LikesListName(MusicSource source) => source switch
    {
        MusicSource.Spotify => "Liked Songs", MusicSource.YoutubeMusic => "Liked Music", MusicSource.SoundCloud => "Likes", _ => "",
    };

    /// What [source]'s likes are, or that it has none to show.
    internal void SetLikes(MusicSource source, IEnumerable<string>? ids)
    {
        likedIds.Peek.RemoveWhere(id => Music.SourceOf(id) == source);
        if (ids is null) likesKnown.Peek.Remove(source);
        else
        {
            likedIds.Peek.UnionWith(ids);
            likesKnown.Peek.Add(source);
        }
        likedIds.Touch();
        likesKnown.Touch();
    }

    /// Reads the likes of every service signed in, together. A service that cannot be read keeps what was known.
    public async Task RefreshLikes()
    {
        async Task Read(MusicSource source, bool signedIn, Func<Task<IEnumerable<string>>> read)
        {
            if (!signedIn) { SetLikes(source, null); return; }
            try { SetLikes(source, await read()); } catch { }
        }
        await Task.WhenAll(
            Read(MusicSource.Spotify, SpotifyUser is not null, async () => await SpotifyCatalog.Shared.LikedTrackUris()),
            Read(MusicSource.YoutubeMusic, YouTubeAccountInfo is not null, async () => (await YouTubeAccount.Shared.LikedVideoIds()).Select(id => YouTubeIds.Track + id)),
            Read(MusicSource.SoundCloud, SoundCloudAccount is not null, async () => (await SoundCloud.Shared.LikedTrackIds()).Select(id => SoundCloudIds.Track + id)));
    }

    /// Likes [music] on its service, or takes the like back. The heart changes at once; if the service
    /// refuses, it changes back and says why.
    public async void ToggleLike(Music music)
    {
        if (!CanLike(music) || !likesSending.Add(music.Id)) return;
        var liked = !IsLiked(music);
        KeepLike(music, liked);
        try
        {
            switch (music.Source)
            {
                case MusicSource.Spotify: await SpotifyCatalog.Shared.SetLiked(music.Id, liked); break;
                case MusicSource.YoutubeMusic: await YouTubeAccount.Shared.SetLiked(music.Id[YouTubeIds.Track.Length..], liked); break;
                case MusicSource.SoundCloud: await SoundCloud.Shared.SetLiked(long.Parse(music.Id[SoundCloudIds.Track.Length..]), liked); break;
            }
        }
        catch (Exception error)
        {
            KeepLike(music, !liked);
            Notice = new(liked ? "Couldn’t Like the Song" : "Couldn’t Remove the Like", error.Message);
        }
        finally { likesSending.Remove(music.Id); }
    }

    /// Marks [music] liked or not here, and puts it at the top of its service's list of likes, or takes
    /// it out, if that list was read. A kept list follows.
    private void KeepLike(Music music, bool liked)
    {
        if (liked) likedIds.Peek.Add(music.Id); else likedIds.Peek.Remove(music.Id);
        likedIds.Touch();
        var key = music.Source switch
        {
            MusicSource.Spotify => SpotifyCollectionIds.Liked, MusicSource.SoundCloud => SoundCloudIds.Likes, _ => YouTubeIds.Playlist + "LM",
        };
        var list = music.Source switch
        {
            MusicSource.Spotify => ContextFor(SidebarItem.SpotifyLiked), MusicSource.SoundCloud => ContextFor(SidebarItem.SoundCloudLikes),
            _ => YouTubePlaylists.FirstOrDefault(playlist => playlist.Id == key),
        };
        if (!trackCache.TryGetValue(key, out var known)) return;
        if (liked)
        {
            if (known.Tracks.Any(track => track.Id == music.Id)) return;
            // Lists of likes keep the newest first.
            known = known with { Tracks = [music, .. known.Tracks], AddedAt = known.Dated ? [DateTimeOffset.Now, .. known.AddedAt!] : known.AddedAt };
        }
        else
        {
            var kept = Enumerable.Range(0, known.Tracks.Count).Where(place => known.Tracks[place].Id != music.Id).ToList();
            var before = known;
            known = known with
            {
                Tracks = kept.Select(place => before.Tracks[place]).ToList(),
                AddedAt = before.Dated ? kept.Select(place => before.AddedAt![place]).ToList() : before.AddedAt,
            };
        }
        trackCache[key] = known;
        if (list is not null) Downloads.Shared.Update(list, known.Tracks);
        trackCacheEdits.Value++;
    }

    // Libraries

    /// Reads each downloaded list of a service again, so a song taken out of it there (and in no other
    /// downloaded list) is deleted from this PC, and one put in is fetched. Local playlists follow their
    /// changes as they happen. A list that cannot be read (offline, signed out) keeps what it has.
    public async Task RefreshDownloadedLists()
    {
        foreach (var item in Downloads.Shared.Manifest.Collections.Select(list => list.Item).ToList())
        {
            if (item.Id.StartsWith(LocalIds.Prefix) || item.Id.StartsWith(LocalFileIds.Prefix) || !CanOpen(item)) continue;
            try { await TrackListOf(PageFor(item), reload: true); } catch { }
        }
    }

    private void SetError(MusicSource source, string? error)
    {
        if (error is null) libraryErrors.Peek.Remove(source); else libraryErrors.Peek[source] = error;
        libraryErrors.Touch();
    }

    private async Task RefreshSpotify()
    {
        if (SpotifyUser is null) { SpotifyPlaylists = []; return; }
        try
        {
            SpotifyPlaylists = await SpotifyCatalog.Shared.Playlists();
            SetError(MusicSource.Spotify, null);
            _ = RefreshSpotifyProfile();
            // Outside the library refresh, so the sidebar's progress does not wait for covers.
            _ = LoadMissingCovers(SpotifyPlaylists);
        }
        catch (Exception error)
        {
            SetError(MusicSource.Spotify, error.Message);
            if ((error as SpotifyFailure)?.Kind == SpotifyFailureKind.AuthRequired) SignOutSpotify();
        }
    }

    private async Task RefreshYouTube()
    {
        if (YouTubeAccountInfo is null) { YouTubePlaylists = []; return; }
        try
        {
            YouTubePlaylists = await YouTubeAccount.Shared.LibraryPlaylists();
            SetError(MusicSource.YoutubeMusic, null);
        }
        catch (Exception error) { SetError(MusicSource.YoutubeMusic, error.Message); }
    }

    private async Task RefreshSoundCloud()
    {
        if (SoundCloudAccount is null) { SoundCloudPlaylists = []; return; }
        try
        {
            SoundCloudPlaylists = await SoundCloud.Shared.LibraryPlaylists();
            SetError(MusicSource.SoundCloud, null);
        }
        catch (Exception error) { SetError(MusicSource.SoundCloud, error.Message); }
        // A refresh token SoundCloud refused signs the account out.
        SoundCloudAccount = SoundCloud.Shared.Info;
    }

    // Covers

    /// The picture of [playlist], or the cover built from its tracks; empty while neither is known.
    public IReadOnlyList<string> CoverOf(Music playlist) =>
        Local.Playlist(playlist.Id) is { } local ? MusicText.PlaylistCover(local.Tracks)
        : playlist.ImageUrl is { } url ? [url] : playlistCovers.Value.GetValueOrDefault(playlist.Id) ?? [];

    /// Builds covers for the Spotify playlists without a picture from their first tracks, four
    /// playlists at a time. A playlist that fails keeps the cover it had.
    private async Task LoadMissingCovers(IReadOnlyList<Music> playlists)
    {
        foreach (var group in playlists.Where(playlist => playlist.ImageUrl is null).Chunk(4))
            await Task.WhenAll(group.Select(async playlist =>
            {
                try { RememberCover(playlist, await SpotifyCatalog.Shared.PlaylistOpening(playlist.Id)); } catch { }
            }));
    }

    private void RememberCover(Music playlist, IReadOnlyList<Music> tracks)
    {
        if (playlist.ImageUrl is not null) return;
        var cover = MusicText.PlaylistCover(tracks).ToArray();
        if (playlistCovers.Peek.TryGetValue(playlist.Id, out var known) && known.SequenceEqual(cover)) return;
        playlistCovers.Peek[playlist.Id] = cover;
        Settings.Shared.Set(CoversKey, playlistCovers.Peek);
        playlistCovers.Touch();
    }

    // Lists

    /// The list of [item] if it needs no request: already read, or kept on this PC.
    public TrackList? CachedList(SidebarItem item)
    {
        _ = trackCacheEdits.Value;
        if (item.Artist is { } artist) return new(History.TracksBy(artist.Name));
        if (item.Folder is { } folder)
        {
            var files = LocalFiles.Shared.FilesIn(folder);
            return new(files.Select(file => file.Music).ToList(), files.Select(file => (DateTimeOffset?)file.AddedAt).ToList());
        }
        if (item.Playlist is { Source: MusicSource.Local } playlist) return new(Local.Playlist(playlist.Id)?.Tracks ?? []);
        return item.CacheKey is { } key ? trackCache.GetValueOrDefault(key) : null;
    }

    public async Task<TrackList> TrackListOf(SidebarItem item, bool reload = false)
    {
        if (!reload && CachedList(item) is { } known) return known;
        if (item.CacheKey is not { } key) return TrackList.Empty;
        if (!reload && trackLoads.TryGetValue(key, out var running)) return await running;
        var load = trackLoads[key] = FetchList(item);
        bool Kept() => trackLoads.TryGetValue(key, out var current) && current == load;
        try
        {
            var list = await load;
            // A sign-out meanwhile dropped the request: its answer is not kept.
            if (Kept())
            {
                trackCache[key] = list;
                if (item.Playlist is { } playlist) RememberCover(playlist, list.Tracks);
                if (ContextFor(item) is { } context) Downloads.Shared.Update(context, list.Tracks);
                trackCacheEdits.Value++;
            }
            return list;
        }
        // Without the network a downloaded list still opens, with its songs as last seen.
        catch when (Downloads.Shared.Manifest.Collection(key) is not null) { return new(Downloads.Shared.Manifest.Collection(key)!.Tracks); }
        finally { if (Kept()) trackLoads.Remove(key); }
    }

    /// The listener's artists, from what they played and from the songs in their playlists and likes
    /// known on this PC (local playlists, downloads and the lists opened this session).
    public IReadOnlyList<TasteArtist> TasteArtists() => NewMusicPicks.Taste(History.Plays, Local.All.SelectMany(playlist => playlist.Tracks)
        .Concat(Downloads.Shared.Manifest.Collections.SelectMany(list => list.Tracks)).Concat(trackCache.Values.SelectMany(list => list.Tracks)));

    private static async Task<TrackList> FetchList(SidebarItem item)
    {
        if (item.Kind == PageKind.SpotifyLiked) return await SpotifyCatalog.Shared.LikedSongs();
        if (item.Kind == PageKind.SoundCloudLikes) return await SoundCloud.Shared.Likes();
        if (item.Playlist?.Id is not { } id) return TrackList.Empty;
        if (id.StartsWith("spotify:album:")) return await SpotifyCatalog.Shared.AlbumTracks(id);
        if (id.StartsWith("spotify:")) return await SpotifyCatalog.Shared.PlaylistTracks(id);
        if (id.StartsWith(YouTubeIds.Playlist))
        {
            var list = id[YouTubeIds.Playlist.Length..];
            var tracks = YouTubeAccount.Shared.SignedIn ? await YouTubeAccount.Shared.Playlist(list) : await YouTubeMusic.Shared.Playlist(list);
            // Liked Music lists the latest like first; other playlists add at the end.
            return new(tracks, NewestFirst: list == "LM");
        }
        if (id.StartsWith(SoundCloudIds.Playlist) && long.TryParse(id[SoundCloudIds.Playlist.Length..], out var number)) return new(await SoundCloud.Shared.Playlist(number));
        return TrackList.Empty;
    }

    // Downloads

    /// Whether [item]'s songs can be kept on this PC: playlists and lists of likes. Local files are on it already.
    public static bool CanDownload(SidebarItem item) => item.Kind is PageKind.SpotifyLiked or PageKind.SoundCloudLikes or PageKind.Playlist;

    /// Keeps [item]'s songs on this PC, reading the list first when it is not known yet.
    public async Task Download(SidebarItem item)
    {
        if (!CanDownload(item) || ContextFor(item) is not { } context) return;
        try
        {
            var list = await TrackListOf(item);
            Downloads.Shared.Keep(Local.Playlist(context.Id)?.Music ?? context, list.Tracks);
        }
        catch (Exception error) { Notice = new("Download Failed", error.Message); }
    }

    // Order and playing

    private readonly State<Dictionary<string, string>> sortOrders = new(Settings.Shared.Get<Dictionary<string, string>>(Preferences.SortOrders) ?? []);
    private readonly State<SidebarItem?> startingPlayback = new(null);
    private int playRequest;

    /// The collection a double-click is reading before it plays.
    public SidebarItem? StartingPlayback => startingPlayback.Value;

    public TrackOrder Order(SidebarItem item) =>
        item.CacheKey is { } key ? TrackOrder.Parse(sortOrders.Value.GetValueOrDefault(key)) ?? TrackOrder.Original : TrackOrder.Original;

    public void SetOrder(TrackOrder order, SidebarItem item)
    {
        if (item.CacheKey is not { } key) return;
        if (order == TrackOrder.Original) sortOrders.Peek.Remove(key); else sortOrders.Peek[key] = order.Name;
        Settings.Shared.Set(Preferences.SortOrders, sortOrders.Peek);
        sortOrders.Touch();
    }

    /// Plays a whole collection in its chosen order, reading it first if needed.
    public async void Play(SidebarItem item, bool shuffled = false)
    {
        if (!item.IsCollection) return;
        var request = ++playRequest;
        startingPlayback.Value = item;
        try
        {
            var tracks = (await TrackListOf(item)).Ordered(Order(item));
            if (request != playRequest) return;
            if (tracks.Count == 0) Notice = new("Nothing to Play", "This list has no songs.");
            else Player.Shared.Play(tracks, 0, ContextFor(item), shuffled);
        }
        catch (Exception error)
        {
            if (request == playRequest) Notice = new("Couldn’t Play", error.Message);
        }
        finally { if (request == playRequest) startingPlayback.Value = null; }
    }

    // The sidebar's sections

    private readonly State<IReadOnlyList<SidebarSection>> sidebarSections;
    public IReadOnlyList<SidebarSection> Sections => sidebarSections.Value;

    /// The sections the sidebar shows: those of the accounts signed in, and what is on this PC.
    public IReadOnlySet<SidebarSection> ShownSections
    {
        get
        {
            var shown = new HashSet<SidebarSection> { SidebarSection.Local, SidebarSection.Files };
            if (SpotifyUser is not null) shown.Add(SidebarSection.Spotify);
            if (YouTubeAccountInfo is not null) shown.Add(SidebarSection.YoutubeMusic);
            if (SoundCloudAccount is not null) shown.Add(SidebarSection.SoundCloud);
            return shown;
        }
    }

    public void MoveSection(SidebarSection section, Direction direction) => SetSections(SidebarSections.Moving(section, direction, Sections, ShownSections));
    public void MoveSectionTo(SidebarSection section, Direction edge) => SetSections(SidebarSections.MovingTo(section, edge, Sections));

    public void SetSections(IReadOnlyList<SidebarSection> order)
    {
        sidebarSections.Value = order;
        Settings.Shared.Set(Preferences.SidebarSections, order.SequenceEqual(SidebarSections.All) ? null : order.Select(section => section.ToString()).ToArray());
    }

    // Pages of things

    /// What the listening history notes a song as played from.
    public Music? ContextFor(SidebarItem item) => item.Kind switch
    {
        PageKind.SpotifyLiked => new(SpotifyCollectionIds.Liked, "Liked Songs", "Spotify", MusicKind.Playlist),
        PageKind.SoundCloudLikes => new(SoundCloudIds.Likes, "Likes", "SoundCloud", MusicKind.Playlist),
        PageKind.Playlist => item.Playlist,
        PageKind.LocalFolder => LocalFiles.Shared.MusicOf(item.Folder!),
        _ => null,
    };

    /// The page of the artist named [name] among the credits of [track].
    public void OpenArtist(string name, Music track) => Open(SidebarItem.Of(new ArtistRef(name, Track: track.Id.StartsWith("spotify:track:") ? track.Id : null)));

    /// The page of a playlist, album or artist.
    public SidebarItem PageFor(Music music)
    {
        if (music.Id == SpotifyCollectionIds.Liked) return SidebarItem.SpotifyLiked;
        if (music.Id == SoundCloudIds.Likes) return SidebarItem.SoundCloudLikes;
        if (music.Id.StartsWith(LocalFileIds.Folder)) return SidebarItem.OfFolder(music.Id);
        if (music.Kind == MusicKind.Artist) return SidebarItem.Of(new ArtistRef(music.Title, music.Id.StartsWith("spotify:artist:") ? music.Id : null));
        // The library's own row, so the sidebar highlights it.
        var library = SpotifyPlaylists.Concat(YouTubePlaylists).Concat(SoundCloudPlaylists).Concat(Local.All.Select(playlist => playlist.Music));
        return SidebarItem.Of(library.FirstOrDefault(playlist => playlist.Id == music.Id) ?? music);
    }

    /// Whether [playlist] can still be opened: not removed, and its account still signed in.
    public bool CanOpen(Music playlist) => playlist.Id == SoundCloudIds.Likes ? SoundCloudAccount is not null : playlist.Source switch
    {
        MusicSource.Local => Local.Playlist(playlist.Id) is not null,
        MusicSource.File => playlist.Id == LocalFileIds.AddedFiles || LocalFiles.Shared.Folder(playlist.Id) is not null,
        MusicSource.Spotify => SpotifyUser is not null,
        _ => true,
    };

    // Local playlists

    /// Makes a local playlist of [tracks] (none by default) and opens it unless told not to. A blank
    /// name becomes "New Playlist".
    public LocalPlaylist CreateLocalPlaylist(string name, IReadOnlyList<Music>? tracks = null, bool opening = true)
    {
        name = name.Trim();
        var playlist = Local.Add(name.Length == 0 ? "New Playlist" : name, []);
        Local.Add(tracks ?? [], playlist.Id);
        var made = Local.Playlist(playlist.Id) ?? playlist;
        if (opening) Open(SidebarItem.Of(made.Music));
        return made;
    }

    /// A local playlist as a CSV file in the Android app's format: its text and a file name for it.
    public (string Name, string FileName, string Text)? PlaylistCsvOf(string id)
    {
        if (Local.Playlist(id) is not { } playlist) return null;
        var text = PlaylistCsv.Write(playlist.Name, playlist.Tracks, track => LocalFiles.Shared.PathOf(track.Id));
        // A name that is a path elsewhere, or that Windows has no file for, is not one here.
        return (playlist.Name, string.Concat(playlist.Name.Select(letter => letter < ' ' || "/\\:*?\"<>|".Contains(letter) ? '-' : letter)) + ".csv", text);
    }

    /// Adds the playlists of CSV files exported by the other apps, and opens the first.
    public void ImportPlaylists(IEnumerable<string> files)
    {
        var added = new List<LocalPlaylist>();
        var problems = new List<string>();
        var skipped = 0;
        foreach (var file in files)
        {
            try
            {
                var found = PlaylistCsv.Read(File.ReadAllBytes(file), Path.GetFileNameWithoutExtension(file));
                added.Add(Local.Add(found.Name, found.Tracks));
                skipped += found.Skipped;
            }
            catch (Exception error) { problems.Add($"{Path.GetFileName(file)}: {error.Message}"); }
        }
        if (added.Count > 0) Open(SidebarItem.Of(added[0].Music));
        if (skipped > 0) problems.Add($"{Format.SongCount(skipped)} left out: files on the phone and add-on tracks cannot play on the PC.");
        if (problems.Count > 0) Notice = new(added.Count == 0 ? "Import Failed" : "Imported With Exceptions", string.Join("\n", problems));
    }

    /// Takes rows of the page out of a local playlist: [rows] are places in the list as the page orders it.
    public void RemoveRows(IEnumerable<int> rows, string id)
    {
        if (Local.Playlist(id) is not { } playlist) return;
        var listed = new TrackList(playlist.Tracks).Places(Order(SidebarItem.Of(playlist.Music)));
        Local.RemoveAt(rows.Where(row => row >= 0 && row < listed.Count).Select(row => listed[row]).ToHashSet(), id);
    }

    /// Renames a local playlist; its page, if open, shows the new name.
    public void RenameLocalPlaylist(string id, string name) => Local.Rename(id, name);

    public void RemoveLocalPlaylist(string id)
    {
        Local.Remove(id);
        if (Selection.Playlist?.Id == id) Selection = SidebarItem.Home;
    }

    // Local audio files

    /// Adds [paths] to Local Audio Files: each folder as a folder of its own, searched for audio files, and
    /// audio files chosen on their own to Added Files. With [playlistId], the songs go to that local
    /// playlist too; without, the first folder added (or Added Files) opens unless [opening] is false.
    /// Files that cannot play are named in a notice. Gives the tracks found, new or already added.
    public async Task<IReadOnlyList<Music>> AddLocalFiles(IReadOnlyList<string> paths, string? playlistId = null, bool opening = true)
    {
        var addition = await LocalFiles.Shared.Add(paths);
        var (tracks, skipped) = (addition.Tracks, addition.Skipped);
        if (playlistId is not null) Local.Add(tracks, playlistId);
        else if (opening && (addition.Folders.FirstOrDefault() ?? (tracks.Count == 0 ? null : LocalFileIds.AddedFiles)) is { } shown) Open(SidebarItem.OfFolder(shown));
        if (tracks.Count == 0 && skipped.Count == 0) Notice = new("No Audio Files", "There are no audio files among the items chosen.");
        else if (skipped.Count > 0)
            Notice = new(tracks.Count == 0 ? "Files Not Added" : "Some Files Not Added",
                "These files cannot be played on this PC:\n" + string.Join("\n", skipped.Take(8)) + (skipped.Count > 8 ? "\n…" : ""));
        return tracks;
    }

    /// Searches an added folder again; files gone from it leave the local playlists too.
    public async Task RescanLocalFolder(string id) => DropFromPlaylists(await LocalFiles.Shared.Rescan(id));

    /// Stops listing an added folder; its files leave the local playlists too, and stay on disk.
    public void RemoveLocalFolder(string id)
    {
        DropFromPlaylists(LocalFiles.Shared.RemoveFolder(id));
        if (Selection.Folder == id) Selection = SidebarItem.OfFolder(LocalFileIds.AddedFiles);
    }

    private void DropFromPlaylists(IReadOnlyList<string> trackIds)
    {
        if (trackIds.Count == 0) return;
        foreach (var playlist in Local.All) Local.Remove(trackIds, playlist.Id);
    }

    /// Takes files out of Local Audio Files and out of the local playlists; the files stay on disk.
    public void RemoveLocalFiles(IEnumerable<Music> tracks)
    {
        var files = tracks.Where(track => track.IsLocalFile).Select(track => track.Id).ToList();
        if (files.Count == 0) return;
        DropFromPlaylists(files);
        LocalFiles.Shared.Remove(files.ToHashSet());
    }

    // Adding to the services' playlists

    /// The Spotify playlists songs can be added to: those of the account signed in.
    public IReadOnlyList<Music> EditableSpotifyPlaylists => SpotifyUser is { } user ? SpotifyPlaylists.Where(playlist => playlist.Owner == user).ToList() : [];
    /// The SoundCloud playlists songs can be added to: those the account made.
    public IReadOnlyList<Music> EditableSoundCloudPlaylists =>
        SoundCloudAccount is { } account ? SoundCloudPlaylists.Where(playlist => playlist.Owner == account.Id.ToString()).ToList() : [];

    /// The service whose playlists can take the songs: the one they all come from, when it is signed in.
    public MusicSource? ServiceFor(IReadOnlyList<Music> tracks)
    {
        bool All(string prefix) => tracks.Count > 0 && tracks.All(track => track.Id.StartsWith(prefix));
        return SpotifyUser is not null && All("spotify:track:") ? MusicSource.Spotify
            : YouTubeAccountInfo is not null && All(YouTubeIds.Track) ? MusicSource.YoutubeMusic
            : SoundCloudAccount is not null && All(SoundCloudIds.Track) ? MusicSource.SoundCloud : null;
    }

    /// The YouTube Music playlists [tracks] can go to, as YouTube Music lists them, with whether each
    /// already has them all. A playlist of the library keeps its cover.
    public async Task<IReadOnlyList<(Music Playlist, bool ContainsAll)>> YouTubePlaylistChoices(IReadOnlyList<Music> tracks) =>
        (await YouTubeAccount.Shared.AddOptions(tracks.Select(track => track.Id[YouTubeIds.Track.Length..]))).Select(option =>
        {
            var id = YouTubeIds.Playlist + option.PlaylistId;
            return (YouTubePlaylists.FirstOrDefault(playlist => playlist.Id == id) ?? new Music(id, option.Title, "", MusicKind.Playlist), option.ContainsAll);
        }).ToList();

    /// Adds [tracks] at the end of a service's own [playlist]. They join the list kept here, if it was
    /// read: the service may still answer with the old list for a moment, so it is not read back.
    public async Task AddToServicePlaylist(IReadOnlyList<Music> tracks, Music playlist)
    {
        switch (playlist.Source)
        {
            case MusicSource.Spotify: await SpotifyCatalog.Shared.AddTracks(tracks.Select(track => track.Id).ToList(), playlist.Id); break;
            case MusicSource.YoutubeMusic: await YouTubeAccount.Shared.Add(tracks.Select(track => track.Id[YouTubeIds.Track.Length..]), playlist.Id); break;
            case MusicSource.SoundCloud:
                await SoundCloud.Shared.Add(tracks.Select(track => long.Parse(track.Id[SoundCloudIds.Track.Length..])), long.Parse(playlist.Id[SoundCloudIds.Playlist.Length..]));
                break;
        }
        if (!trackCache.TryGetValue(playlist.Id, out var list)) return;
        list = list with { Tracks = [.. list.Tracks, .. tracks], AddedAt = list.Dated ? [.. list.AddedAt!, .. tracks.Select(_ => (DateTimeOffset?)DateTimeOffset.Now)] : list.AddedAt };
        trackCache[playlist.Id] = list;
        // A kept playlist keeps the new songs too.
        Downloads.Shared.Update(playlist, list.Tracks);
        trackCacheEdits.Value++;
    }

    // Searching

    public sealed record SearchResult(IReadOnlyList<Music> Tracks, IReadOnlyList<Music> Artists, IReadOnlyList<Music> Playlists, IReadOnlyList<string> Errors);

    /// Searches the chosen services at once; a service that fails leaves the others' results. With
    /// `File`, the audio files on this PC whose title, artist or album hold every word come first.
    /// The artists are those of Spotify's results, whose pages the app shows in full; the playlists are public
    /// ones of Spotify and YouTube Music.
    public async Task<SearchResult> Search(string query, IReadOnlySet<MusicSource> sources)
    {
        var text = query.Trim();
        if (text.Length == 0) return new([], [], [], []);
        var tracks = new List<Music>();
        if (sources.Contains(MusicSource.File))
        {
            var files = LocalFiles.Shared.Tracks;
            tracks.AddRange(TrackSearch.Places(files, text).Select(place => files[place]));
        }
        async Task<(string Label, IReadOnlyList<Music> Found, string? Error)> Ask(string label, bool wanted, Func<Task<List<Music>>> ask)
        {
            if (!wanted) return (label, [], null);
            try { return (label, await ask(), null); } catch (Exception error) { return (label, [], $"{label}: {error.Message}"); }
        }
        var answers = await Task.WhenAll(
            Ask("Spotify", sources.Contains(MusicSource.Spotify) && SpotifyUser is not null, () => SpotifyCatalog.Shared.Search(text)),
            Ask("YouTube Music", sources.Contains(MusicSource.YoutubeMusic), () => YouTubeMusic.Shared.Search(text)),
            Ask("SoundCloud", sources.Contains(MusicSource.SoundCloud), () => SoundCloud.Shared.SearchTracks(text)),
            // An extra, like the music videos among the songs: without it the songs still show.
            Ask("YouTube Music playlists", sources.Contains(MusicSource.YoutubeMusic), () => YouTubeMusic.Shared.SearchPlaylists(text)));
        IEnumerable<Music> Playlists(int answer) => answers[answer].Found.Where(item => item.Kind == MusicKind.Playlist).Take(SearchedPlaylists);
        tracks.AddRange(answers.SelectMany(answer => answer.Found).Where(item => item.Kind == MusicKind.Track));
        return new(tracks, answers[0].Found.Where(item => item.Kind == MusicKind.Artist).Take(SearchedArtists).ToList(), Playlists(0).Concat(Playlists(3)).ToList(),
            answers.Take(3).Select(answer => answer.Error).OfType<string>().ToList());
    }

    // Spotify

    public void SignInSpotify(string email) => StartSpotifySignIn(code => SpotifySession.Shared.SignIn(email, code));
    public void SignInSpotify(string username, string password) => StartSpotifySignIn(code => SpotifySession.Shared.SignIn(username, password, code));

    private async void StartSpotifySignIn(Func<Func<int, Task<string>>, Task> run)
    {
        SpotifySignIn = SpotifySignIn.Working;
        try
        {
            await run(AskCode);
            await SpotifySignedIn();
        }
        catch (OperationCanceledException) { codeAsked = null; SpotifySignIn = SpotifySignIn.Idle; }
        catch (Exception error)
        {
            codeAsked = null;
            SpotifySignIn = new(SignInStage.Failed, Message: error.Message);
        }
    }

    private async Task SpotifySignedIn()
    {
        SpotifyUser = SpotifySession.Shared.Username;
        SpotifySignIn = SpotifySignIn.Idle;
        await RefreshSpotify();
        _ = RefreshLikes();
    }

    private Task<string> AskCode(int length)
    {
        var asked = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        Reaction.Post(() =>
        {
            codeAsked?.TrySetCanceled();
            codeAsked = asked;
            SpotifySignIn = new(SignInStage.AwaitingCode, length);
        });
        return asked.Task;
    }

    public void SubmitSpotifyCode(string code)
    {
        if (codeAsked is not { } asked) return;
        codeAsked = null;
        SpotifySignIn = SpotifySignIn.Working;
        asked.TrySetResult(code.Trim());
    }

    public void CancelSpotifySignIn()
    {
        codeAsked?.TrySetCanceled();
        codeAsked = null;
        SpotifySignIn = SpotifySignIn.Idle;
    }

    /// Signs Spotify in with the code and ID token Google returned in the browser window.
    public async Task ConnectSpotifyGoogle(string? code, string? idToken)
    {
        SpotifySignIn = SpotifySignIn.Working;
        try
        {
            await SpotifySession.Shared.SignInGoogle(code, idToken, SpotifyGoogle.RedirectUri);
            await SpotifySignedIn();
        }
        catch (Exception error)
        {
            SpotifySignIn = new(SignInStage.Failed, Message: error.Message);
            throw;
        }
    }

    /// The account page falls back to the username while the profile is unknown or cannot be read.
    private async Task RefreshSpotifyProfile()
    {
        try
        {
            var profile = await SpotifyCatalog.Shared.Profile();
            if (profile.Username != SpotifyUser) return;
            SpotifyProfile = profile;
            Settings.Shared.Set(ProfileKey, profile);
        }
        catch { }
    }

    public void SignOutSpotify()
    {
        SpotifySession.Shared.SignOut();
        SpotifyUser = null;
        SpotifyProfile = null;
        Settings.Shared.Set<SpotifyProfile>(ProfileKey, null);
        SpotifyPlaylists = [];
        SetLikes(MusicSource.Spotify, null);
        ClearCache("spotify:");
        if (Selection.Playlist?.Source == MusicSource.Spotify || Selection.Kind == PageKind.SpotifyLiked) Selection = SidebarItem.Home;
    }

    // YouTube Music

    public async Task ConnectYouTube(string cookie, string? visitorData, string? dataSyncId)
    {
        YouTubeAccountInfo = await YouTubeAccount.Shared.Connect(cookie, visitorData, dataSyncId);
        // The suggestions become the account's own.
        _ = Home.Refresh(force: true);
        await RefreshYouTube();
        _ = RefreshLikes();
    }

    public void SignOutYouTube()
    {
        YouTubeAccount.Shared.SignOut();
        YouTubeAccountInfo = null;
        YouTubePlaylists = [];
        SetLikes(MusicSource.YoutubeMusic, null);
        ClearCache(YouTubeIds.Prefix);
        if (Selection.Playlist?.Source == MusicSource.YoutubeMusic) Selection = SidebarItem.Home;
        _ = Home.Refresh(force: true);
    }

    // SoundCloud

    public async Task ConnectSoundCloud(string token, string? refreshToken)
    {
        SoundCloudAccount = await SoundCloud.Shared.Connect(token, refreshToken);
        ClearCache(SoundCloudIds.Prefix);
        await RefreshSoundCloud();
        _ = RefreshLikes();
    }

    public void SignOutSoundCloud()
    {
        SoundCloud.Shared.SignOut();
        SoundCloudAccount = null;
        SoundCloudPlaylists = [];
        SetLikes(MusicSource.SoundCloud, null);
        ClearCache(SoundCloudIds.Prefix);
        if (Selection.Playlist?.Source == MusicSource.SoundCloud || Selection.Kind == PageKind.SoundCloudLikes) Selection = SidebarItem.Home;
    }

    private void ClearCache(string prefix)
    {
        foreach (var key in trackCache.Keys.Where(key => key.StartsWith(prefix)).ToList()) trackCache.Remove(key);
        foreach (var key in trackLoads.Keys.Where(key => key.StartsWith(prefix)).ToList()) trackLoads.Remove(key);
        trackCacheEdits.Value++;
    }
}
