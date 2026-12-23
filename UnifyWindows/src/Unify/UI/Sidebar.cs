using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;

namespace Unify;

/// Home, then a section for each service and for what is on this PC.
public sealed class Sidebar : UserControl
{
    private const int Collapsed = 3;

    private static AppModel Model => Shell.Model;
    /// The sections showing all their playlists; the others show the first few.
    private readonly State<HashSet<SidebarSection>> expanded = new([]);
    private readonly Panel layers;
    private readonly StackPanel list = new();
    private readonly Dictionary<SidebarSection, Control> headers = [];

    public Sidebar()
    {
        Focusable = false;
        var sections = new Live(() =>
        {
            headers.Clear();
            return UI.Column(0, Model.Sections.Where(Model.ShownSections.Contains).Select(section => (Control)Section(section)).ToArray());
        });
        list.Children.Add(Row(SidebarItem.Home, "Home", () => new Icon("house", 18), 40).Pad(0, 10, 0, 0));
        list.Children.Add(sections);
        list.Margin = new(10, 0, 10, 12);
        var working = new Spinner().At(HorizontalAlignment.Center, VerticalAlignment.Bottom).Pad(8, 8);
        working.Track(_ => working.IsVisible = Model.LoadingLibraries);
        var scroller = UI.Scroll(list);
        layers = UI.Layers(scroller, working);
        // Below the header, on a ground that reaches up to the top of the window.
        Content = UI.Box(layers, Look.Raised, padding: new(0, MainWindow.HeaderHeight, 0, 0));
        AddHandler(KeyDownEvent, Move);
    }

    /// The arrow keys go from row to row.
    private void Move(object? sender, KeyEventArgs args)
    {
        if (args.Key is not (Key.Up or Key.Down) || args.KeyModifiers != KeyModifiers.None) return;
        if (TopLevel.GetTopLevel(this)?.FocusManager?.GetFocusedElement() is not Control focused) return;
        var rows = Avalonia.VisualTree.VisualExtensions.GetVisualDescendants(list).OfType<Pressable>().Where(row => row.Tag is SidebarItem).ToList();
        var at = rows.FindIndex(row => row == focused);
        if (at < 0) return;
        args.Handled = true;
        if (rows.ElementAtOrDefault(at + (args.Key == Key.Up ? -1 : 1)) is not { } next) return;
        next.Focus();
        Model.Open((SidebarItem)next.Tag!);
    }

    // Rows

    private static Control Row(SidebarItem item, string title, Func<Control> icon, double height = 46)
    {
        var tint = UI.Box(null, Look.Text, 7).Animate(120, OpacityProperty);
        var ground = UI.Box(null, Look.Selection, 7);
        var text = UI.Text(title, Fonts.Title3);
        var home = item.Kind == PageKind.Home;
        var trailing = new Live(() => item.CacheKey is null ? null
            : Model.StartingPlayback == item ? new Spinner() : DownloadMarks.Sidebar(item.CacheKey, Model.Selection.Equals(item)));
        var content = UI.Row(home ? 7 : 10, icon().Size(home ? 24 : SymbolTile.Sidebar, SymbolTile.Sidebar), text.Grow(), trailing).Pad(home ? 7 : 6, 0, 8, 0);
        var body = UI.Layers(ground, tint, content.Animate(80, RenderTransformProperty));
        body.Height = height;
        content.RenderTransformOrigin = new(0, 0.5, RelativeUnit.Relative);
        var row = new Pressable(body, null, (over, pressed) =>
        {
            tint.Opacity = pressed ? 0.16 : over ? 0.07 : 0;
            content.RenderTransform = UI.Scale(pressed ? 0.97 : 1);
        }) { HorizontalAlignment = HorizontalAlignment.Stretch, ClickMode = ClickMode.Press, Tag = item };
        row.Click += (_, _) => Model.Open(item);
        // A double-click plays the whole list.
        row.DoubleTapped += (_, _) => Model.Play(item);
        row.Context(() => Actions(item));
        return row.Track(_ =>
        {
            var selected = Model.Selection.Equals(item);
            ground.IsVisible = selected;
            content.Ink(selected ? Look.OnSelection : Look.Text);
        });
    }

    private static IEnumerable<MenuEntry?> Actions(SidebarItem item)
    {
        if (!item.IsCollection) yield break;
        yield return new("Play", () => Model.Play(item));
        yield return new("Shuffle", () => Model.Play(item, shuffled: true));
        if (item.Playlist is { Source: MusicSource.Local } playlist)
        {
            yield return null;
            yield return new("Rename…", () => Model.PlaylistToRename = playlist);
            yield return new("Export as CSV…", () => Platform.ExportPlaylist(playlist.Id));
            yield return null;
            yield return new("Delete Playlist…", () => Model.PlaylistToRemove = playlist, Destructive: true);
        }
        if (item.Folder is { } folder && folder != LocalFileIds.AddedFiles)
        {
            yield return null;
            yield return new("Show in Explorer", () => { if (LocalFiles.Shared.PathOfFolder(folder) is { } path) Platform.Reveal([path]); });
            yield return new("Search the Folder Again", () => _ = Model.RescanLocalFolder(folder));
            yield return new("Remove Folder…", () => Model.LocalFolderToRemove = LocalFiles.Shared.MusicOf(folder), Destructive: true);
        }
    }

    // Sections

    private Control Section(SidebarSection section)
    {
        var header = headers[section] = Header(section);
        return UI.Column(0, header, new Live(() => UI.Column(0, Rows(section).ToArray()))).Pad(0, 16, 0, 0);
    }

    private IEnumerable<Control> Rows(SidebarSection section)
    {
        switch (section)
        {
            case SidebarSection.Spotify:
                yield return Row(SidebarItem.SpotifyLiked, "Liked Songs", () => SymbolTile.SpotifyLiked());
                foreach (var row in Playlists(Model.SpotifyPlaylists, section, Model.LibraryError(MusicSource.Spotify))) yield return row;
                break;
            case SidebarSection.YoutubeMusic:
                foreach (var row in Playlists(Model.YouTubePlaylists, section, Model.LibraryError(MusicSource.YoutubeMusic))) yield return row;
                break;
            case SidebarSection.SoundCloud:
                yield return Row(SidebarItem.SoundCloudLikes, "Likes", () => SymbolTile.SoundCloudLikes());
                foreach (var row in Playlists(Model.SoundCloudPlaylists, section, Model.LibraryError(MusicSource.SoundCloud))) yield return row;
                break;
            case SidebarSection.Local:
                foreach (var row in Playlists(Model.Local.All.Select(playlist => playlist.Music).ToList(), section, null)) yield return row;
                break;
            default:
                // Added Files once it has songs, or while there is nothing else to show.
                var files = LocalFiles.Shared;
                if (files.FilesIn(LocalFileIds.AddedFiles).Count > 0 || files.Folders.Count == 0)
                    yield return Row(SidebarItem.OfFolder(LocalFileIds.AddedFiles), LocalFiles.AddedFilesName, () => SymbolTile.Folder(LocalFileIds.AddedFiles));
                foreach (var folder in files.Folders) yield return Row(SidebarItem.OfFolder(folder.Id), folder.Name, () => SymbolTile.Folder(folder.Id));
                break;
        }
    }

    /// A section's playlists: the first few, then a button to show the rest (and to fold them again).
    private IEnumerable<Control> Playlists(IReadOnlyList<Music> items, SidebarSection section, string? error)
    {
        if (error is not null) yield return UI.Text(error, Fonts.Caption, brush: Look.Secondary, lines: 3).Pad(6, 4).Tip(error);
        var all = expanded.Value.Contains(section);
        foreach (var playlist in all ? items : items.Take(Collapsed))
            yield return Row(SidebarItem.Of(playlist), playlist.Title, () =>
            {
                var cover = new Artwork(SymbolTile.Sidebar);
                return cover.Track(_ => cover.Urls = Model.CoverOf(playlist));
            });
        if (items.Count <= Collapsed) yield break;
        var tint = UI.Box(null, Look.Text, 7).Animate(120, OpacityProperty);
        var body = UI.Layers(tint, UI.Row(10, UI.Layers(new Icon(all ? "chevron.up" : "chevron.down", 11, Look.Secondary)).Size(32, 32), UI.Text(all ? "Show Less" : "Show More", Fonts.Title3)).Pad(6, 0));
        body.Height = 46;
        yield return new Pressable(body, () =>
        {
            if (!expanded.Peek.Remove(section)) expanded.Peek.Add(section);
            expanded.Touch();
        }, (over, pressed) => tint.Opacity = pressed ? 0.16 : over ? 0.07 : 0) { HorizontalAlignment = HorizontalAlignment.Stretch };
    }

    /// A section's title, which can be dragged onto another section; its menu moves it too.
    private Control Header(SidebarSection section)
    {
        var tint = UI.Box(null, Look.Text, 6).Animate(120, OpacityProperty);
        tint.Opacity = 0;
        var text = UI.Text(section.Title(), Fonts.Title3, FontWeight.SemiBold, Look.Secondary);
        // Shows that the title can be dragged.
        var grip = UI.Layers(new Icon("drag", 12, Look.Tertiary)).Size(22, 22);
        grip.Opacity = 0;
        Pressable? add = null;
        if (section == SidebarSection.Local) add = Buttons.Circle("plus", "New Playlist", () => Model.CreatingPlaylist = true, 22);
        else if (section == SidebarSection.Files)
            add = Buttons.Circle("plus", "Add Folders or Files…", () => Menus.Drop(add!, AddFiles()), 22);
        var body = UI.Layers(tint, UI.Row(6, text.Grow(), grip, add).Pad(4, 3)).Size(double.NaN, 30);
        body.Background = Brushes.Transparent;
        body.PointerEntered += (_, _) => { tint.Opacity = 0.07; text.Foreground = Look.Text; grip.Opacity = 1; };
        body.PointerExited += (_, _) => { tint.Opacity = 0; text.Foreground = Look.Secondary; grip.Opacity = 0; };
        Point? from = null;
        body.PointerPressed += (_, args) =>
        {
            if (!args.Pressed(body)) return;
            from = args.GetPosition(this);
            tint.Opacity = 0.16;
            args.Pointer.Capture(body);
        };
        body.PointerMoved += (_, args) =>
        {
            if (from is not { } start) return;
            var now = args.GetPosition(layers);
            if (reorder is null && Math.Abs(args.GetPosition(this).Y - start.Y) > 6) BeginReorder(section);
            reorder?.Follow(now.Y);
        };
        void Drop() { if (from is null) return; from = null; tint.Opacity = 0; EndReorder(); }
        body.PointerReleased += (_, _) => Drop();
        body.PointerCaptureLost += (_, _) => Drop();
        return body.Context(() => Moves(section)).Pad(0, 0, 0, 4);
    }

    /// Folders and songs are chosen in windows of their own on Windows.
    public static IEnumerable<MenuEntry?> AddFiles() =>
    [
        new("Add Folders…", async () => { if (await Platform.ChooseFolders() is { Count: > 0 } chosen) await Model.AddLocalFiles(chosen); }, Icon: "folder"),
        new("Add Files…", async () => { if (await Platform.ChooseAudio() is { Count: > 0 } chosen) await Model.AddLocalFiles(chosen); }, Icon: "note"),
    ];

    private static IEnumerable<MenuEntry?> Moves(SidebarSection section)
    {
        var shown = Model.Sections.Where(Model.ShownSections.Contains).ToList();
        var (first, last) = (section == shown[0], section == shown[^1]);
        yield return new("Move Up", () => Model.MoveSection(section, Direction.Up), Enabled: !first);
        yield return new("Move Down", () => Model.MoveSection(section, Direction.Down), Enabled: !last);
        yield return null;
        yield return new("Move to Top", () => Model.MoveSectionTo(section, Direction.Up), Enabled: !first);
        yield return new("Move to Bottom", () => Model.MoveSectionTo(section, Direction.Down), Enabled: !last);
        // Local playlists and files belong to no account.
        if (section is SidebarSection.Local or SidebarSection.Files) yield break;
        yield return null;
        yield return new("Account Settings…", () => Model.Open(SidebarItem.Accounts));
    }

    // Dragging a section

    private ReorderLayer? reorder;

    private void BeginReorder(SidebarSection dragged)
    {
        var shown = Model.Sections.Where(Model.ShownSections.Contains).ToList();
        // The cards start where the titles do, so what is above stays in view; never above the list.
        var top = Math.Max(headers[shown[0]].TranslatePoint(default, layers)?.Y ?? 0, ReorderLayer.Inset);
        reorder = new ReorderLayer(shown, dragged, top, Detail).FadesIn(150);
        layers.Children.Add(reorder);
    }

    private void EndReorder()
    {
        if (reorder is not { } ended) return;
        reorder = null;
        layers.Children.Remove(ended);
        var order = Model.Sections;
        for (var index = 0; index < ended.Order.Count; index++) order = SidebarSections.Placing(ended.Order[index], index, order, Model.ShownSections);
        Model.SetSections(order);
    }

    /// What a card says under its title.
    private static string Detail(SidebarSection section)
    {
        var count = section switch
        {
            SidebarSection.Spotify => Model.SpotifyPlaylists.Count, SidebarSection.YoutubeMusic => Model.YouTubePlaylists.Count,
            SidebarSection.SoundCloud => Model.SoundCloudPlaylists.Count, SidebarSection.Local => Model.Local.All.Count, _ => LocalFiles.Shared.Folders.Count,
        };
        return $"{count} {(section == SidebarSection.Files ? "folder" : "playlist")}{(count == 1 ? "" : "s")}";
    }

    /// The sections as cards while one is dragged: a gap where it would land, the others sliding to their
    /// places, and its own card under the pointer.
    public sealed class ReorderLayer : Canvas
    {
        public const double CardHeight = 40, Pitch = CardHeight + 6, Inset = 8;
        /// The sections shown, in the order the drop would leave them.
        public List<SidebarSection> Order { get; private set; }

        private readonly SidebarSection dragged;
        private readonly double top;
        private readonly Dictionary<SidebarSection, Control> cards = [];
        private readonly Control held;

        public ReorderLayer(List<SidebarSection> sections, SidebarSection dragged, double top, Func<SidebarSection, string> detail)
        {
            (Order, this.dragged, this.top) = (sections, dragged, top);
            IsHitTestVisible = false;
            ClipToBounds = true;
            var ground = UI.Box(null, Look.Raised);
            SetTop(ground, top - Inset);
            Children.Add(ground);
            Control Card(SidebarSection section, IBrush brush) => UI.Box(UI.Row(8, new Icon("drag", 13, Look.Tertiary), UI.Text(section.Title(), weight: FontWeight.Bold).Grow(),
                UI.Text(detail(section), Fonts.Caption, brush: Look.Secondary)), brush, 8, new(10, 0));
            foreach (var section in sections)
            {
                var card = section == dragged
                    ? new Border { BorderBrush = Look.Current.InkAt(0.6), BorderThickness = new(1.5), CornerRadius = new(8) } : Card(section, Look.Card);
                card.RenderTransform = Place(section);
                cards[section] = card.Animate(250, RenderTransformProperty);
                SetLeft(card, Inset);
                Children.Add(card);
            }
            held = UI.Layers(new Border { Background = Look.Raised, CornerRadius = new(8), BoxShadow = new(new BoxShadow { Blur = 16, OffsetY = 3, Color = Look.Rgb(0, 0.25) }) }, Card(dragged, Look.Current.InkAt(0.18)));
            SetLeft(held, Inset);
            Children.Add(held);
            SizeChanged += (_, change) =>
            {
                ground.Size(change.NewSize.Width, change.NewSize.Height);
                foreach (var card in cards.Values.Append(held)) card.Size(Math.Max(0, change.NewSize.Width - 2 * Inset), CardHeight);
            };
        }

        private ITransform Place(SidebarSection section) => UI.Shift(0, top + Order.IndexOf(section) * Pitch);

        /// The place among [count] cards starting at [top] that [y] is over, from the first to the last.
        public static int Slot(double y, double top, int count) => Math.Clamp((int)Math.Floor((y - top) / Pitch), 0, count - 1);

        /// The dragged card follows the pointer at once; the others slide when its place changes.
        public void Follow(double pointer)
        {
            SetTop(held, pointer - CardHeight / 2);
            var order = Order.Where(section => section != dragged).ToList();
            order.Insert(Slot(pointer, top, Order.Count), dragged);
            if (order.SequenceEqual(Order)) return;
            Order = order;
            foreach (var (section, card) in cards) card.RenderTransform = Place(section);
        }
    }
}
