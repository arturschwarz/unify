using Avalonia;
using Avalonia.Media;
using Avalonia.Styling;

namespace Unify;

/// Unify's colours ("Acid Lime"): #131313 and #F5F5F5 as ground and text (swapped between dark and
/// light), the lime #E3FF77 as the accent and the deeper lime #A8CC45 for pressed lime controls and
/// the end of lime gradients. The brushes stay the same objects when the appearance changes, only
/// their colours do, so nothing has to be drawn anew by hand.
public sealed class Palette
{
    private readonly Dictionary<(uint Light, uint Dark, double Opacity), SolidColorBrush> brushes = [];
    private readonly State<bool> dark = new(true);

    public bool Dark
    {
        get => dark.Value;
        set
        {
            if (dark.Peek == value) return;
            foreach (var ((light, night, opacity), brush) in brushes) brush.Color = Look.Rgb(value ? night : light, opacity);
            dark.Value = value;
        }
    }

    public IBrush Of(uint light, uint night, double opacity = 1)
    {
        if (!brushes.TryGetValue((light, night, opacity), out var brush))
            brushes[(light, night, opacity)] = brush = new SolidColorBrush(Look.Rgb(dark.Peek ? night : light, opacity));
        return brush;
    }

    public IBrush Background => Of(0xF5F5F5, 0x131313);
    public IBrush BackgroundAt(double opacity) => Of(0xF5F5F5, 0x131313, opacity);
    public IBrush Text => Of(0x131313, 0xF5F5F5);
    public IBrush TextAt(double opacity) => Of(0x131313, 0xF5F5F5, opacity);
    /// Text beside the main text, and fainter still.
    public IBrush Secondary => TextAt(0.55);
    public IBrush Tertiary => TextAt(0.28);
    public IBrush Separator => TextAt(0.13);
    /// The lime as text and symbols on the ground. Lime cannot be read on the light ground, so there it
    /// is an olive of the same hue, dark enough for text (4.5:1).
    public IBrush Ink => Of(0x5A7A0A, 0xE3FF77);
    public IBrush InkAt(double opacity) => Of(0x5A7A0A, 0xE3FF77, opacity);
    /// Raised areas along the edges of the window: the sidebar and the mini player.
    public IBrush Raised => Of(0xEBEBEB, 0x1A1A1A);
    /// What floats over the window: dialogs and the panels under a button.
    public IBrush Floating => Of(0xF8F8F8, 0x232323);
    /// Cards and fields on the ground, and the same under the pointer.
    public IBrush Card => TextAt(0.06);
    public IBrush CardHover => TextAt(0.1);
    public IBrush Red => Of(0xD70015, 0xFF453A);
    public IBrush Orange => Of(0xE07B00, 0xFF9F0A);
}

public static class Look
{
    /// The windows' colours, which follow the appearance chosen.
    public static readonly Palette Main = new();
    /// Always dark: over a video.
    public static readonly Palette Night = new();
    /// The tray player's: dark over a video, as the windows otherwise.
    public static readonly Palette Tray = new();

    /// The colours for the controls being made now. A control that draws itself later keeps the one it was made with.
    public static Palette Current { get; private set; } = Main;

    public static T With<T>(Palette palette, Func<T> build)
    {
        var before = Current;
        Current = palette;
        try { return build(); } finally { Current = before; }
    }

    public static IBrush Background => Current.Background;
    public static IBrush Text => Current.Text;
    public static IBrush Secondary => Current.Secondary;
    public static IBrush Tertiary => Current.Tertiary;
    public static IBrush Ink => Current.Ink;
    public static IBrush Raised => Current.Raised;
    public static IBrush Card => Current.Card;
    public static IBrush CardHover => Current.CardHover;
    public static IBrush Separator => Current.Separator;
    public static IBrush Red => Current.Red;
    public static IBrush TextAt(double opacity) => Current.TextAt(opacity);

    /// The lime as a fill, always with dark text or symbols on it.
    public static readonly IBrush Accent = Brush(0xE3FF77), AccentDeep = Brush(0xA8CC45), OnAccent = Brush(0x131313);
    /// A selected row, and the text on it.
    public static readonly IBrush Selection = Brush(0x8E8E8E), OnSelection = Brush(0xF5F5F5);

    public static Color Rgb(uint rgb, double opacity = 1) => Color.FromArgb((byte)Math.Round(opacity * 255), (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);
    public static IBrush Brush(uint rgb, double opacity = 1) => new SolidColorBrush(Rgb(rgb, opacity)).ToImmutable();

    public static IBrush Gradient(uint from, uint to) => new LinearGradientBrush
    {
        StartPoint = RelativePoint.TopLeft, EndPoint = RelativePoint.BottomRight,
        GradientStops = { new(Rgb(from), 0), new(Rgb(to), 1) },
    };

    public static readonly IBrush LimeTile = Gradient(0xE3FF77, 0xA8CC45), SpotifyTile = Gradient(0xBF5AF2, 0x0A84FF), SoundCloudTile = Gradient(0xFF9F0A, 0xFF453A);

    // Light or dark

    public static readonly Setting<string> Appearance = new(Preferences.Appearance, "System");

    /// Gives every window the appearance chosen in Settings, menus and tooltips included.
    public static void Apply()
    {
        var app = Application.Current!;
        app.RequestedThemeVariant = Appearance.Value switch { "Light" => ThemeVariant.Light, "Dark" => ThemeVariant.Dark, _ => ThemeVariant.Default };
        Follow();
    }

    /// The system changed between light and dark, or the choice did.
    public static void Follow()
    {
        Main.Dark = Application.Current!.ActualThemeVariant != ThemeVariant.Light;
        Tray.Dark = Main.Dark || trayOverVideo;
    }

    private static bool trayOverVideo;
    public static bool TrayOverVideo { set { trayOverVideo = value; Tray.Dark = Main.Dark || value; } }
}
