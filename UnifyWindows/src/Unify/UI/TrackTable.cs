using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.VisualTree;

namespace Unify;

/// Rows of one height, of which only those in view (and a few beside) exist.
public sealed class RowList(double rowHeight, Func<RowList.Row> make) : Panel
{
    public abstract class Row : Decorator
    {
        protected readonly State<int> place = new(-1);
        public int Place { get => place.Peek; set => place.Value = value; }
    }

    private readonly Dictionary<int, Row> shown = [];
    private readonly Stack<Row> spare = [];
    private Rect view;
    private int count;

    public int Count
    {
        set
        {
            if (count == value) return;
            count = value;
            Look();
            InvalidateMeasure();
        }
    }

    private ScrollViewer? scroller;

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs args)
    {
        base.OnAttachedToVisualTree(args);
        scroller = this.FindAncestorOfType<ScrollViewer>();
        if (scroller is not null) scroller.PropertyChanged += Scrolled;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs args)
    {
        base.OnDetachedFromVisualTree(args);
        if (scroller is not null) scroller.PropertyChanged -= Scrolled;
        scroller = null;
    }

    private void Scrolled(object? sender, AvaloniaPropertyChangedEventArgs change)
    {
        if (change.Property == ScrollViewer.OffsetProperty || change.Property == ScrollViewer.ViewportProperty) Look();
    }

    private void Look()
    {
        if (scroller is not { Content: Control content }) return;
        view = new(new Point(0, scroller.Offset.Y - (this.TranslatePoint(default, content)?.Y ?? 0)), scroller.Viewport);
        Fill();
    }

    private void Fill()
    {
        var first = Math.Max(0, (int)(view.Top / rowHeight) - 3);
        var last = Math.Min(count - 1, (int)(view.Bottom / rowHeight) + 3);
        if (view.Height <= 0) last = -1;
        foreach (var place in shown.Keys.Where(place => place < first || place > last).ToList())
        {
            var row = shown[place];
            shown.Remove(place);
            row.IsVisible = false;
            spare.Push(row);
        }
        for (var place = first; place <= last; place++)
        {
            if (shown.ContainsKey(place)) continue;
            if (!spare.TryPop(out var row)) Children.Add(row = make());
            row.Place = place;
            row.IsVisible = true;
            shown[place] = row;
        }
        InvalidateArrange();
    }

    protected override Size MeasureOverride(Size available)
    {
        foreach (var row in Children) row.Measure(new(available.Width, rowHeight));
        return new(double.IsInfinity(available.Width) ? 0 : available.Width, count * rowHeight);
    }

    protected override Size ArrangeOverride(Size final)
    {
        foreach (var (place, row) in shown) row.Arrange(new(0, place * rowHeight, final.Width, rowHeight));
        return final;
    }
}

/// What a table lists.
/// [Context]: the playlist the tracks belong to, when they are one. [Places]: while a search narrows the
/// list, where each track shown is in the whole list, so rows keep their numbers and removing a row takes
/// out the right song. [Order]: how the list is ordered; the column headers show a column sort and set one.
public sealed record TableContent(IReadOnlyList<Music> Tracks, Music? Context, IReadOnlyList<int>? Places, TrackOrder Order);

/// Tracks of a page; a double-click (or Enter) plays from that row, with the rest of the list queued.
public sealed class TrackTable : UserControl
{
    private const double RowHeight = 60;

    private readonly State<TableContent> content = new(new([], null, null, TrackOrder.Original));
    private readonly State<HashSet<int>> selection = new([]);
    private readonly TableColumns columns = new();
    private readonly ScrollViewer scroller;
    private int anchor;

    public TrackTable(Func<TableContent> source, Action<TrackOrder> setOrder)
    {
        Focusable = true;
        var rows = new RowList(RowHeight, () => new TrackRow(this));
        scroller = UI.Scroll(rows.Pad(0, 6, 0, 6));
        Content = UI.Column(0, Header(setOrder), UI.Line(), scroller.Grow());
        this.Track(_ =>
        {
            var now = source();
            // Rows are numbered by position: a new order must not keep the old selection.
            if (!now.Tracks.SequenceEqual(content.Peek.Tracks)) Select([]);
            content.Value = now;
            rows.Count = now.Tracks.Count;
        });
    }

    private static Player Player => Player.Shared;
    private void Select(HashSet<int> chosen) => selection.Value = chosen;

    // Columns

    /// The widths of the columns: Title, Artist and Album share what the others leave.
    private sealed class TableColumns
    {
        public const int Number = 0, Title = 1, Artist = 2, Album = 3, Source = 4, Like = 5, Time = 6;
        private const double Lead = 16, Trail = 10;
        private readonly double[] shares = [0.46, 0.27, 0.27];
        public event Action? Changed;

        public Rect Cell(int column, double width, double height)
        {
            double[] widths = [44, 0, 0, 0, 124, 32, 68];
            var flexible = Math.Max(0, width - Lead - Trail - widths.Sum());
            for (var at = 0; at < 3; at++) widths[at + 1] = flexible * shares[at];
            return new(Lead + widths.Take(column).Sum(), 0, widths[column], height);
        }

        /// Moves the line after [column] (Title or Artist) by [distance] of a table [width] wide.
        public void Drag(int column, double distance, double width)
        {
            var share = distance / Math.Max(1, width - Lead - Trail - 268);
            share = Math.Clamp(share, 0.14 - shares[column - 1], shares[column] - 0.14);
            shares[column - 1] += share;
            shares[column] -= share;
            Changed?.Invoke();
        }
    }

    /// A row's cells, each in its column.
    private sealed class Cells : Panel
    {
        private readonly TableColumns columns;

        public Cells(TableColumns columns, params Control[] cells)
        {
            this.columns = columns;
            Children.AddRange(cells);
            AttachedToVisualTree += (_, _) => columns.Changed += InvalidateMeasure;
            DetachedFromVisualTree += (_, _) => columns.Changed -= InvalidateMeasure;
        }

        protected override Size MeasureOverride(Size available)
        {
            for (var column = 0; column < Children.Count; column++) Children[column].Measure(columns.Cell(column, available.Width, available.Height).Size);
            return new(available.Width, Children.Max(cell => cell.DesiredSize.Height));
        }

        protected override Size ArrangeOverride(Size final)
        {
            for (var column = 0; column < Children.Count; column++) Children[column].Arrange(columns.Cell(column, final.Width, final.Height));
            return final;
        }
    }

    private Control Header(Action<TrackOrder> setOrder)
    {
        var palette = Look.Current;
        Control Title(int place, TrackColumn column)
        {
            var arrow = new Icon("chevron.up", 8, palette.Secondary) { IsVisible = false };
            var text = UI.Text(column.Label(), Fonts.Subheadline, FontWeight.Medium);
            text.Track(_ =>
            {
                var order = content.Value.Order;
                arrow.IsVisible = order.Column == column;
                arrow.Symbol = order.Ascending ? "chevron.up" : "chevron.down";
                text.FontWeight = order.Column == column ? FontWeight.Bold : FontWeight.Medium;
            });
            // A click on the sorted column turns it around, and from descending back to the list's own order.
            var button = new Pressable(UI.Row(4, text.Fit(), arrow).Pad(9, 0, 4, 0), () =>
            {
                var order = content.Peek.Order;
                setOrder(order.Column != column ? TrackOrder.By(column, true) : order.Ascending ? TrackOrder.By(column, false) : TrackOrder.Original);
            }) { HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch };
            var line = UI.Box(null, palette.Separator).Size(1, 16).At(HorizontalAlignment.Left, VerticalAlignment.Center);
            if (place is not (TableColumns.Artist or TableColumns.Album)) return UI.Layers(button, line);
            var grip = new Border { Background = Brushes.Transparent, Width = 8, HorizontalAlignment = HorizontalAlignment.Left, Cursor = new Cursor(StandardCursorType.SizeWestEast) };
            double? from = null;
            grip.PointerPressed += (_, args) => { from = args.GetPosition(this).X; args.Pointer.Capture(grip); args.Handled = true; };
            grip.PointerMoved += (_, args) =>
            {
                if (from is not { } start) return;
                var now = args.GetPosition(this).X;
                columns.Drag(place - 1, now - start, Bounds.Width);
                from = now;
            };
            grip.PointerReleased += (_, _) => from = null;
            grip.PointerCaptureLost += (_, _) => from = null;
            return UI.Layers(button, line, grip);
        }
        var cells = new Cells(columns, new Control(), Title(1, TrackColumn.Title), Title(2, TrackColumn.Artist), Title(3, TrackColumn.Album),
            Title(4, TrackColumn.Source), UI.Box(null, palette.Separator).Size(1, 16).At(HorizontalAlignment.Left, VerticalAlignment.Center), Title(6, TrackColumn.Duration));
        cells.Height = 28;
        return cells;
    }

    // Rows

    private sealed class TrackRow : RowList.Row
    {
        public TrackRow(TrackTable table)
        {
            var palette = Look.Current;
            var number = UI.Digits("");
            var speaker = new Icon("speaker.fill", 13);
            var cover = new Artwork(44);
            var badge = new Decorator();
            Music? drawn = null;
            IBrush? drawnWith = null;
            var title = UI.Text("");
            var done = new Icon("arrow.circle.fill", 10);
            var ring = new ProgressRing(12);
            var artist = new Decorator();
            var (album, source, time) = (UI.Text(""), UI.Text(""), UI.Digits(""));
            var like = new LikeButton();
            var ground = UI.Box(null, null, 6).Pad(10, 0);
            var cells = new Cells(table.columns,
                UI.Layers(number.Left(), speaker.At(HorizontalAlignment.Left, VerticalAlignment.Center)),
                UI.Row(12, UI.Layers(cover, badge).Size(44, 44), UI.Row(6, title.Fit(), done, ring).Grow()).Pad(9, 0, 4, 0),
                artist.Pad(9, 0, 4, 0), album.Pad(9, 0, 4, 0), source.Pad(9, 0, 4, 0), like, time.Pad(9, 0, 0, 0));
            Child = UI.Layers(ground, cells);
            Background(this);
            this.Track(_ =>
            {
                var place = this.place.Value;
                var content = table.content.Value;
                if (place < 0 || place >= content.Tracks.Count) return;
                var music = content.Tracks[place];
                var selected = table.selection.Value.Contains(place);
                var current = Player.Current == music;
                IBrush main = selected ? Look.OnSelection : palette.Text, side = selected ? Look.OnSelection : palette.Secondary;
                ground.Background = selected ? Look.Selection : null;
                number.Text = $"{(content.Places?[place] ?? place) + 1}";
                number.Foreground = side;
                number.IsVisible = !current;
                speaker.IsVisible = current;
                speaker.Symbol = Player.IsPlaying ? "speaker.wave" : "speaker.fill";
                speaker.Ink(selected ? Look.OnSelection : palette.Ink);
                title.Text = music.Title;
                title.Foreground = main;
                title.FontWeight = current ? FontWeight.SemiBold : FontWeight.Normal;
                (album.Text, album.Foreground) = (music.Album, side);
                (source.Text, source.Foreground) = (music.Source.Label(), side);
                (time.Text, time.Foreground) = (music.Duration, side);
                like.Music = music;
                like.Selected = selected ? Look.OnSelection : null;
                if (drawn != music)
                {
                    cover.Url = music.ImageUrl;
                    if (drawn?.Source != music.Source || badge.Child is null) badge.Child = SourceIcon.Badge(music.Source, 44);
                }
                if (drawn != music || drawnWith != main) artist.Child = ArtistLinks.Make(music, brush: side, highlight: main);
                (drawn, drawnWith) = (music, main);
                var here = Downloads.Shared.IsDownloaded(music.Id);
                done.IsVisible = here;
                done.Ink(selected ? Look.OnSelection : palette.Ink);
                done.IsHitTestVisible = true;
                done.Tip(music.IsLocalFile ? "A file on this PC: plays from there" : "Downloaded: plays from this PC");
                var share = here ? null : Downloads.Shared.Share(music.Id);
                ring.IsVisible = share is not null;
                ring.Fraction = share ?? 0;
            });
            this.Clickable();
            PointerPressed += (_, args) => table.Press(Place, args);
            this.Context(() => table.Actions(Place));
        }

        /// The whole row takes the pointer, between its cells too.
        private static void Background(Decorator row) => ((Panel)row.Child!).Background = Brushes.Transparent;
    }

    private void Press(int place, PointerPressedEventArgs args)
    {
        Focus();
        if (!args.Pressed(this))
        {
            // A right click acts on the rows chosen, or on this one when it is not among them.
            if (!selection.Peek.Contains(place)) { Select([place]); anchor = place; }
            return;
        }
        if (args.KeyModifiers.HasFlag(KeyModifiers.Shift)) Select(Enumerable.Range(Math.Min(anchor, place), Math.Abs(anchor - place) + 1).ToHashSet());
        else
        {
            anchor = place;
            if (args.KeyModifiers.HasFlag(KeyModifiers.Control) || args.KeyModifiers.HasFlag(KeyModifiers.Meta))
            {
                var chosen = selection.Peek.ToHashSet();
                if (!chosen.Remove(place)) chosen.Add(place);
                Select(chosen);
            }
            else Select([place]);
        }
        // Not DoubleTapped: it wants both clicks on the same element, and the first one changes what is under
        // the pointer, as it draws the row chosen.
        if (args.ClickCount == 2) Play(place);
    }

    protected override void OnKeyDown(KeyEventArgs args)
    {
        var count = content.Peek.Tracks.Count;
        if (count == 0) return;
        switch (args.Key)
        {
            case Key.Up or Key.Down or Key.Home or Key.End or Key.PageUp or Key.PageDown when args.KeyModifiers is KeyModifiers.None or KeyModifiers.Shift:
                var last = selection.Peek.Count == 0 ? -1 : selection.Peek.Contains(cursor) ? cursor : selection.Peek.Max();
                var page = Math.Max(1, (int)(scroller.Viewport.Height / RowHeight) - 1);
                cursor = Math.Clamp(args.Key switch
                {
                    Key.Up => last < 0 ? count - 1 : last - 1, Key.Down => last + 1, Key.Home => 0, Key.End => count - 1, Key.PageUp => last - page, _ => last + page,
                }, 0, count - 1);
                if (args.KeyModifiers == KeyModifiers.Shift) Select(Enumerable.Range(Math.Min(anchor, cursor), Math.Abs(anchor - cursor) + 1).ToHashSet());
                else { anchor = cursor; Select([cursor]); }
                var top = cursor * RowHeight;
                if (top < scroller.Offset.Y) scroller.Offset = new(0, top);
                else if (top + RowHeight + 12 > scroller.Offset.Y + scroller.Viewport.Height) scroller.Offset = new(0, top + RowHeight + 12 - scroller.Viewport.Height);
                break;
            case Key.A when args.KeyModifiers is KeyModifiers.Control or KeyModifiers.Meta: Select(Enumerable.Range(0, count).ToHashSet()); break;
            case Key.Enter when selection.Peek.Count > 0: Play(selection.Peek.Min()); break;
            default: return;
        }
        args.Handled = true;
    }

    private int cursor;

    private void Play(int place) => Player.Play(content.Peek.Tracks, place, content.Peek.Context);

    private IEnumerable<MenuEntry?> Actions(int place)
    {
        var now = content.Peek;
        var model = Shell.Model;
        var rows = (selection.Peek.Contains(place) ? selection.Peek : [place]).Order().Where(row => row < now.Tracks.Count).ToList();
        if (rows.Count == 0) yield break;
        var chosen = rows.Select(row => now.Tracks[row]).ToList();
        var files = chosen.Where(track => track.IsLocalFile).ToList();
        yield return new("Play", () => Play(rows[0]));
        yield return new("Add to Queue", () => Player.AddToQueue(chosen));
        yield return null;
        yield return new("Add to Playlist…", () => model.AddingToPlaylist = new(chosen));
        if (files.Count > 0) yield return new("Show in Explorer", () => Platform.Reveal(files.Select(file => LocalFiles.Shared.PathOf(file.Id)).OfType<string>()));
        // A folder's songs are what is in it on disk; only songs added on their own are taken out one by one.
        if (now.Context?.Id == LocalFileIds.AddedFiles && files.Count > 0) yield return new("Remove from Local Audio Files…", () => model.LocalFilesToRemove = files, Destructive: true);
        if (now.Context is { } context && model.Local.Playlist(context.Id) is not null)
            yield return new($"Remove from {context.Title}", () => model.RemoveRows(rows.Select(row => now.Places?[row] ?? row), context.Id), Destructive: true);
    }
}
