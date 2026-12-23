using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;

namespace Unify;

/// The playlist page's download button: keeps the list on this PC and shows how far that has got with a
/// ring. Once kept, a click opens the download in a panel below it, which a click anywhere else closes.
public static class DownloadButton
{
    public static Control Make(SidebarItem item, Func<string> title)
    {
        var downloads = Downloads.Shared;
        var key = item.CacheKey ?? "";
        var arrow = new Icon("arrow.circle", 14);
        var ring = new ProgressRing();
        var mark = DownloadMarks.Finished(14, out var warning);
        var panel = new Popup { IsLightDismissEnabled = true, Placement = PlacementMode.BottomEdgeAlignedRight, ShouldUseOverlayLayer = true, VerticalOffset = 4 };
        void Click()
        {
            if (!downloads.IsKept(key)) { _ = Shell.Model.Download(item); return; }
            panel.Child = new Border
            {
                Child = DownloadPanel.Make(key, title(), () => panel.IsOpen = false), Width = 340, Background = Look.Current.Floating, CornerRadius = new(12), ClipToBounds = false,
                BorderBrush = Look.Separator, BorderThickness = new(1), BoxShadow = new(new BoxShadow { Blur = 24, OffsetY = 8, Color = Look.Rgb(0, 0.35) }), Margin = new(24, 4, 0, 24),
            }.Ink(Look.Text);
            panel.IsOpen = true;
        }
        var button = Buttons.Circle(UI.Layers(arrow, ring, mark), "Download, to play without a connection", Click);
        panel.PlacementTarget = button;
        button.Track(_ =>
        {
            var progress = downloads.Progress(key);
            var finished = progress is not null && downloads.IsFinished(key);
            arrow.IsVisible = progress is null;
            ring.IsVisible = progress is not null && !finished;
            mark.IsVisible = finished;
            if (progress is not { } now) { button.Tip("Download, to play without a connection"); return; }
            var problems = finished ? downloads.Problems(key).Count : 0;
            warning.IsVisible = problems > 0;
            ring.Fraction = downloads.Fraction(key);
            ring.Stalled = !downloads.IsDownloading(key) || downloads.IsPaused(key);
            button.Tip(finished ? problems == 0 ? "Downloaded: plays without a connection" : $"Downloaded; {problems} could not be downloaded"
                : downloads.IsPaused(key) ? "Download paused" : $"Downloading {now.Done} of {now.Total} songs");
        });
        return UI.Layers(button, panel);
    }
}

public static class DownloadMarks
{
    /// A finished download's mark, with a warning badge for when some songs could not be downloaded.
    public static Control Finished(double size, out Control warning)
    {
        warning = new Border { Background = Look.Background, CornerRadius = new(6), Child = new Icon("exclamation.fill", 6.5, Look.Current.Orange), Margin = new(0, 0, -3, -3) }
            .At(HorizontalAlignment.Right, VerticalAlignment.Bottom);
        return UI.Layers(new Icon("arrow.circle.fill", size, Look.Ink), warning).Center();
    }

    /// The small mark by a downloaded list in the sidebar: filled once the download is finished, songs that
    /// could not be downloaded aside.
    public static Control Sidebar(string key, bool selected)
    {
        var downloads = Downloads.Shared;
        var ring = new ProgressRing(12);
        var done = new Icon("arrow.circle.fill", 10, selected ? Look.OnSelection : Look.Ink);
        var mark = UI.Layers(ring, done);
        return mark.Track(_ =>
        {
            mark.IsVisible = downloads.IsKept(key);
            if (downloads.Progress(key) is not { } progress) return;
            var finished = downloads.IsFinished(key);
            (done.IsVisible, ring.IsVisible) = (finished, !finished);
            ring.Fraction = downloads.Fraction(key);
            ring.Stalled = !downloads.IsDownloading(key);
            mark.Tip(finished ? "Downloaded" : $"Downloading {progress.Done} of {progress.Total} songs");
        });
    }
}

/// A list's download. While it runs: how many songs are here, the songs being read now and how far each has
/// got, with pause, resume and cancel. Once finished (every song downloaded, skipped or failed): the songs
/// that could not be downloaded and why, a way to try them again, and removing the download.
public static class DownloadPanel
{
    public static Control Make(string key, string title, Action close)
    {
        var downloads = Downloads.Shared;
        var confirming = new State<bool>(false);
        var bar = new Bar();
        var (status, count, percent) = (UI.Text("", Fonts.Subheadline, brush: Look.Secondary, lines: 0), UI.Digits("", Fonts.Caption, Look.Secondary), UI.Digits("", Fonts.Caption, Look.Secondary));
        status.Track(_ =>
        {
            // Removed elsewhere (Settings, the playlist deleted): nothing is left to show.
            if (!downloads.IsKept(key)) { Reaction.Post(close); return; }
            var finished = downloads.IsFinished(key);
            var progress = downloads.Progress(key) ?? (0, 0);
            // Every song of the list, those with nothing to download included.
            var songs = progress.Total + downloads.Skipped(key);
            var fraction = finished ? (double)progress.Done / Math.Max(songs, 1) : downloads.Fraction(key);
            bar.Fraction = fraction;
            count.Text = $"{progress.Done} of {songs} songs downloaded";
            percent.Text = $"{Math.Round(fraction * 100)} %";
            status.Text = Status(key, finished);
        });
        var reading = new Live(() =>
        {
            var rows = downloads.Reading(key);
            return rows.Count == 0 ? null : UI.Column(10, rows.Select(row => (Control)UI.Row(12, new ProgressRing(18) { Fraction = row.Share }, Song(row.Music).Grow())).ToArray()).Pad(0, 14, 0, 0);
        });
        // Drawn again only when the songs in it change.
        var listed = new State<string>("");
        var problems = new Live(() =>
        {
            _ = listed.Value;
            var rows = Reaction.Untracked(() => downloads.Problems(key));
            if (rows.Count == 0) return null;
            Control list = UI.Column(12, rows.Select(Problem).ToArray());
            return UI.Column(12, UI.Text("Not Downloaded", Fonts.Subheadline, FontWeight.SemiBold), rows.Count > 5 ? UI.Scroll(list).Size(double.NaN, 230) : list).Pad(0, 14, 0, 0);
        }).Track(_ => listed.Value = string.Join("|", downloads.Problems(key).Select(problem => problem.Music.Id)));
        var state = new State<(bool, bool, int)>(default);
        var actions = new Live(() =>
        {
            var (finished, stopped, failed) = state.Value;
            return confirming.Value ? Removal(key, title, finished, () => confirming.Value = false, close) : Actions(key, finished, stopped, failed, () => confirming.Value = true);
        }).Track(_ => state.Value = (downloads.IsFinished(key), downloads.IsPaused(key) || downloads.Paused is not null, downloads.Problems(key).Count));
        return UI.Column(0, UI.Text(title, weight: FontWeight.Bold, lines: 2), status.Pad(0, 4, 0, 0), bar.Pad(0, 14, 0, 0), UI.Row(0, count, UI.Spacer(), percent).Pad(0, 6, 0, 0),
            reading, problems, actions.Pad(0, 16, 0, 0)).Pad(16, 16, 16, 14);
    }

    private static string Status(string key, bool finished)
    {
        var downloads = Downloads.Shared;
        if (finished)
            return downloads.Problems(key).Count switch
            {
                0 => "Downloaded: plays without a connection.",
                1 => "Finished. 1 song could not be downloaded; the others play without a connection.",
                var count => $"Finished. {count} songs could not be downloaded; the others play without a connection.",
            };
        if (downloads.IsPaused(key)) return "Paused. The songs downloaded so far stay on this PC.";
        return downloads.Paused ?? (downloads.IsDownloading(key) ? "Downloading…" : "Waiting for other downloads to finish…");
    }

    private static Control Song(Music music) =>
        UI.Column(1, UI.Text(music.Title, Fonts.Subheadline), music.Subtitle.Length > 0 ? UI.Text(music.Subtitle, Fonts.Caption, brush: Look.Secondary) : null);

    private static Control Problem(Downloads.Problem problem) => UI.Row(12,
        new Icon(problem.Skipped ? "minus.circle" : "warning", 13, problem.Skipped ? Look.Secondary : Look.Current.Orange).At(HorizontalAlignment.Left, VerticalAlignment.Top),
        UI.Column(2, Song(problem.Music), UI.Text(problem.Reason, Fonts.Caption, brush: Look.Secondary, lines: 0)).Grow());

    private static Control Actions(string key, bool finished, bool stopped, int problems, Action remove)
    {
        var downloads = Downloads.Shared;
        return UI.Column(8,
            finished ? null : stopped ? Row("Resume", "play.fill", () => downloads.Resume(key)) : Row("Pause", "pause.fill", () => downloads.Pause(key)),
            problems == 0 ? null : Row(problems == 1 ? "Try the Song Again" : $"Try {problems} Songs Again", "refresh", () => downloads.Retry(key)),
            Row(finished ? "Remove Download" : "Cancel Download", finished ? "trash" : "close", remove, destructive: true));
    }

    /// Asks before deleting the songs, in place of the buttons.
    private static Control Removal(string key, string title, bool finished, Action keep, Action close)
    {
        var grid = new UniformGrid { Columns = 2, ColumnSpacing = 8 };
        grid.Children.Add(Row(finished ? "Keep Download" : "Keep Downloading", null, keep));
        grid.Children.Add(Row(finished ? "Remove" : "Cancel Download", null, () => { Downloads.Shared.Remove(key); close(); }, destructive: true));
        return UI.Box(UI.Column(10,
            UI.Text(finished ? $"Remove the download of “{title}”?" : $"Cancel the download of “{title}”?", Fonts.Subheadline, FontWeight.SemiBold, lines: 0),
            UI.Text(finished ? "The songs stay in the playlist; only their copies on this PC are deleted." : "The songs downloaded so far are deleted from this PC. They stay in the playlist.",
                Fonts.Caption, brush: Look.Secondary, lines: 0), grid), Look.Card, 10, new(12));
    }

    /// A card that tints under the pointer and deepens while pressed; without a symbol its label is centred.
    private static Control Row(string label, string? icon, Action click, bool destructive = false)
    {
        var palette = Look.Current;
        var brush = destructive ? palette.Red : palette.Text;
        var text = UI.Text(label, weight: FontWeight.Medium, brush: brush);
        var box = UI.Box(icon is null ? text.Center() : UI.Row(12, new Icon(icon, 13, brush), text), palette.TextAt(0.06), 8, new(12, 7));
        return new Pressable(box, click, (over, pressed) => box.Background = palette.TextAt(pressed ? 0.14 : over ? 0.1 : 0.06)) { HorizontalAlignment = HorizontalAlignment.Stretch };
    }

    /// How much is done, as a filling bar.
    private sealed class Bar : Panel
    {
        private double fraction;
        public Bar()
        {
            Height = 5;
            Children.Add(UI.Box(null, Look.TextAt(0.15), 2.5));
            Children.Add(UI.Box(null, Look.Ink, 2.5));
        }
        public double Fraction { set { fraction = Math.Clamp(value, 0, 1); InvalidateArrange(); } }
        protected override Size ArrangeOverride(Size final)
        {
            Children[0].Arrange(new(final));
            Children[1].Arrange(new(0, 0, final.Width * fraction, final.Height));
            return final;
        }
    }
}
