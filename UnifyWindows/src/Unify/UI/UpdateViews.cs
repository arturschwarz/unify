using System.Text.RegularExpressions;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Layout;
using Avalonia.Media;

namespace Unify;

/// Beside the account button while there is a newer Unify on GitHub: a download arrow, a ring while it
/// downloads, then a restart arrow that puts the new version in place. Nothing while Unify is up to date.
public static class UpdateButton
{
    public static Control Make(double size) => new Live(() =>
    {
        var updater = Updater.Shared;
        return updater.State switch
        {
            UpdateState.Available(var release) => Button("arrow.circle.fill", Look.Ink, $"Unify {release.Version} is available. Click to download it.", () => updater.Download(), size),
            UpdateState.Downloading(var release) => Ring(release.Version, size),
            UpdateState.Ready(var release, _) => Button("refresh", Look.Ink, $"Unify {release.Version} is ready. Click to restart Unify with it.", updater.InstallAndRelaunch, size),
            UpdateState.Failed(var release, var message) => Button("exclamation.fill", Look.Current.Orange, $"Unify {release.Version} could not be installed: {message} Click to try again.", () => updater.Download(), size),
            _ => null,
        };
    });

    private static Control Button(string icon, IBrush ink, string tip, Action click, double size)
    {
        var palette = Look.Current;
        var box = UI.Box(new Icon(icon, 18, ink), palette.Card, size / 2).Size(size, size);
        return new Pressable(box, click, (over, pressed) => box.Background = palette.TextAt(pressed ? 0.16 : over ? 0.1 : 0.06), 0.92).Tip(tip);
    }

    private static Control Ring(string version, double size)
    {
        var ring = new ProgressRing(20);
        var box = UI.Box(ring, Look.Card, size / 2).Size(size, size);
        return box.Track(_ =>
        {
            var fraction = Updater.Shared.Fraction;
            ring.Fraction = fraction;
            box.Tip($"Downloading Unify {version}… {(int)(fraction * 100)} %");
        });
    }
}

/// Shown once after Unify updated itself (or was updated by hand): what is new in the version now running,
/// from its release notes.
public static partial class ChangelogView
{
    /// A paragraph or a bullet of the notes, its bold parts apart.
    public sealed record Block(IReadOnlyList<(string Text, bool Bold)> Parts, bool Bullet);

    public static Control Make(string version, string notes, Action close)
    {
        var tile = UI.Box(new Icon("sparkles", 20, Look.OnAccent), Look.Accent, 10).Size(40, 40);
        var title = UI.Column(2, UI.Text("Unify Is Up to Date", Fonts.Title3, FontWeight.Bold), UI.Text($"What’s new in {version}", brush: Look.Secondary));
        var list = UI.Scroll(UI.Column(10, Blocks(notes).Select(Row).ToArray()));
        list.MaxHeight = 320;
        return UI.Column(16, UI.Row(12, tile, title), list, UI.Row(0, UI.Spacer(), Buttons.Accent("Continue", close))).Pad(24, 24);
    }

    private static Control Row(Block block)
    {
        var text = UI.Text("", lines: 0);
        foreach (var (part, bold) in block.Parts) text.Inlines!.Add(new Run(part) { FontWeight = bold ? FontWeight.SemiBold : FontWeight.Normal });
        if (!block.Bullet) return text;
        var dot = UI.Box(null, Look.Ink, 2.5).Size(5, 5).At(HorizontalAlignment.Left, VerticalAlignment.Top).Pad(0, 6, 0, 0);
        return UI.Row(8, dot, text.Grow());
    }

    public static List<Block> Blocks(string notes) => notes.Split('\n').Select(line => line.Trim()).Where(line => line.Length > 0).Select(line =>
    {
        var bullet = line.StartsWith("- ") || line.StartsWith("* ");
        return new Block(Parts(bullet ? line[2..] : line), bullet);
    }).ToList();

    private static List<(string, bool)> Parts(string line)
    {
        // Links and code read as their text.
        line = Plain().Replace(line, "$1$2");
        return line.Split("**").Select((part, at) => (part, at % 2 == 1)).Where(part => part.part.Length > 0).ToList();
    }

    [GeneratedRegex(@"\[([^\]]+)\]\([^)]*\)|`([^`]+)`")] private static partial Regex Plain();
}
