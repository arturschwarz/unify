using System.Globalization;
using Avalonia;
using Avalonia.Animation;
using Avalonia.Animation.Easings;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Controls.Presenters;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Templates;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Media.Transformation;
using Avalonia.Threading;

namespace Unify;

/// The type sizes, as macOS names them.
public static class Fonts
{
    public const double LargeTitle = 26, Title = 22, Title2 = 17, Title3 = 15, Body = 13, Callout = 12, Subheadline = 11, Caption = 10;
}

/// Short forms for building views in code.
public static class UI
{
    public static TextBlock Text(string text, double size = Fonts.Body, FontWeight weight = FontWeight.Normal, IBrush? brush = null, int lines = 1)
    {
        var block = new TextBlock { Text = text, FontSize = size, FontWeight = weight, VerticalAlignment = VerticalAlignment.Center };
        if (brush is not null) block.Foreground = brush;
        if (lines == 1) block.TextTrimming = TextTrimming.CharacterEllipsis;
        else
        {
            block.TextWrapping = TextWrapping.Wrap;
            if (lines > 0) { block.MaxLines = lines; block.TextTrimming = TextTrimming.CharacterEllipsis; }
        }
        return block;
    }

    private static readonly FontFeatureCollection Tabular = [new FontFeature { Tag = "tnum", Value = 1 }];

    /// Digits as wide as each other, so a running time does not wobble.
    public static TextBlock Digits(string text, double size = Fonts.Body, IBrush? brush = null)
    {
        var block = Text(text, size, brush: brush);
        block.FontFeatures = Tabular;
        return block;
    }

    public static Stack Row(double spacing, params Control?[] children) => new(Orientation.Horizontal, spacing, children);
    public static Stack Column(double spacing, params Control?[] children) => new(Orientation.Vertical, spacing, children);
    /// Children over one another.
    public static Panel Layers(params Control?[] children)
    {
        var panel = new Panel();
        panel.Children.AddRange(children.OfType<Control>());
        return panel;
    }

    /// Takes the room left in a row or column.
    public static Control Spacer(double minimum = 0) => new Control { MinWidth = minimum }.Grow();
    public static T Grow<T>(this T control, double share = 1) where T : Control { Stack.SetGrow(control, share); return control; }
    /// Gives way when the room is short, without taking more than it needs.
    public static T Fit<T>(this T control) where T : Control { Stack.SetFit(control, true); return control; }

    public static T Pad<T>(this T control, double left, double top, double right, double bottom) where T : Control { control.Margin = new(left, top, right, bottom); return control; }
    public static T Pad<T>(this T control, double sides, double ends) where T : Control { control.Margin = new(sides, ends); return control; }
    public static T Size<T>(this T control, double width, double height) where T : Control { (control.Width, control.Height) = (width, height); return control; }
    public static T At<T>(this T control, HorizontalAlignment across, VerticalAlignment down) where T : Control
    {
        (control.HorizontalAlignment, control.VerticalAlignment) = (across, down);
        return control;
    }
    public static T Left<T>(this T control) where T : Control { control.HorizontalAlignment = HorizontalAlignment.Left; return control; }
    public static T Center<T>(this T control) where T : Control => control.At(HorizontalAlignment.Center, VerticalAlignment.Center);
    public static T Tip<T>(this T control, string? text) where T : Control
    {
        ToolTip.SetTip(control, string.IsNullOrEmpty(text) ? null : text);
        if (!string.IsNullOrEmpty(text)) Avalonia.Automation.AutomationProperties.SetName(control, text);
        return control;
    }
    /// The colour of the text and symbols within.
    public static T Ink<T>(this T control, IBrush brush) where T : Control { TextElement.SetForeground(control, brush); return control; }

    public static Border Box(Control? child, IBrush? background = null, double radius = 0, Thickness padding = default) =>
        new() { Child = child, Background = background, CornerRadius = new(radius), Padding = padding };

    public static Control Line() => new Border { Height = 1, Background = Look.Separator, HorizontalAlignment = HorizontalAlignment.Stretch };

    public static ScrollViewer Scroll(Control content) => new()
    {
        Content = content, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
    };

    /// Moves [properties] over [milliseconds] whenever they change.
    public static T Animate<T>(this T control, double milliseconds, params AvaloniaProperty[] properties) where T : Control
    {
        control.Transitions ??= [];
        foreach (var property in properties)
        {
            var duration = TimeSpan.FromMilliseconds(milliseconds);
            control.Transitions.Add(property == Visual.RenderTransformProperty
                ? new TransformOperationsTransition { Property = property, Duration = duration, Easing = new CubicEaseOut() }
                : new DoubleTransition { Property = property, Duration = duration, Easing = new CubicEaseOut() });
        }
        return control;
    }

    public static ITransform Scale(double scale) => TransformOperations.Parse(string.Create(CultureInfo.InvariantCulture, $"scale({scale})"));
    public static ITransform Shift(double x, double y) => TransformOperations.Parse(string.Create(CultureInfo.InvariantCulture, $"translate({x}px,{y}px)"));

    /// Comes in with a fade.
    public static T FadesIn<T>(this T control, double milliseconds = 180) where T : Control
    {
        control.Opacity = 0;
        control.Animate(milliseconds, Visual.OpacityProperty);
        control.AttachedToVisualTree += (_, _) => Dispatcher.UIThread.Post(() => control.Opacity = 1, DispatcherPriority.Loaded);
        return control;
    }

    private static Cursor? hand;

    /// Shows the hand while the pointer is over it, as what can be clicked does.
    public static T Clickable<T>(this T control) where T : InputElement
    {
        control.Cursor = hand ??= new Cursor(StandardCursorType.Hand);
        return control;
    }

    public static bool Pressed(this PointerPressedEventArgs args, Visual on) => args.GetCurrentPoint(on).Properties.IsLeftButtonPressed;
}

/// Children in a row or a column. One that grows shares what the others leave; one that fits is shortened
/// before the others are. Unseen children take no room.
public sealed class Stack : Panel
{
    public static readonly AttachedProperty<double> GrowProperty = AvaloniaProperty.RegisterAttached<Stack, Control, double>("Grow");
    public static readonly AttachedProperty<bool> FitProperty = AvaloniaProperty.RegisterAttached<Stack, Control, bool>("Fit");
    public static void SetGrow(Control control, double share) => control.SetValue(GrowProperty, share);
    public static void SetFit(Control control, bool fit) => control.SetValue(FitProperty, fit);

    private readonly bool across;
    private readonly double spacing;

    public Stack(Orientation orientation, double spacing, params Control?[] children)
    {
        across = orientation == Orientation.Horizontal;
        this.spacing = spacing;
        Children.AddRange(children.OfType<Control>());
        AffectsParentMeasure<Stack>(GrowProperty, FitProperty);
    }

    private double Main(Size size) => across ? size.Width : size.Height;
    private double Cross(Size size) => across ? size.Height : size.Width;
    private Size Make(double main, double cross) => across ? new(main, cross) : new(cross, main);

    protected override Size MeasureOverride(Size available)
    {
        var shown = Children.Where(child => child.IsVisible).ToList();
        var gaps = Math.Max(0, shown.Count - 1) * spacing;
        double room = Main(available) - gaps, used = 0, cross = 0;
        void Measure(Control child, double main)
        {
            child.Measure(Make(Math.Max(0, main), Cross(available)));
            used += Main(child.DesiredSize);
            cross = Math.Max(cross, Cross(child.DesiredSize));
        }
        foreach (var child in shown.Where(child => child.GetValue(GrowProperty) <= 0 && !child.GetValue(FitProperty))) Measure(child, room - used);
        foreach (var child in shown.Where(child => child.GetValue(GrowProperty) <= 0 && child.GetValue(FitProperty))) Measure(child, room - used);
        var growing = shown.Where(child => child.GetValue(GrowProperty) > 0).ToList();
        var shares = growing.Sum(child => child.GetValue(GrowProperty));
        var left = room - used;
        foreach (var child in growing) Measure(child, double.IsInfinity(left) ? left : left * child.GetValue(GrowProperty) / shares);
        return Make(used + gaps, cross);
    }

    protected override Size ArrangeOverride(Size final)
    {
        var shown = Children.Where(child => child.IsVisible).ToList();
        var shares = shown.Sum(child => child.GetValue(GrowProperty));
        var left = Main(final) - Math.Max(0, shown.Count - 1) * spacing - shown.Where(child => child.GetValue(GrowProperty) <= 0).Sum(child => Main(child.DesiredSize));
        var at = 0.0;
        foreach (var child in shown)
        {
            var share = child.GetValue(GrowProperty);
            var length = share > 0 ? Math.Max(0, left * share / shares) : Main(child.DesiredSize);
            child.Arrange(across ? new Rect(at, 0, length, final.Height) : new Rect(0, at, final.Width, length));
            at += length + spacing;
        }
        return final;
    }
}

/// Holds what [build] makes, and makes it again whenever something it read changes.
public sealed class Live : Decorator
{
    public Live(Func<Control?> build)
    {
        var palette = Look.Current;
        this.Track(live =>
        {
            var made = Look.With(palette, build);
            // What the new views read as they come on screen is theirs, not a reason to make them again.
            Reaction.Untracked(() => live.Child = made);
            live.IsVisible = made is not null;
        });
    }
}

/// A square as wide as it is allowed to be.
public sealed class Square : Panel
{
    protected override Size MeasureOverride(Size available)
    {
        var side = double.IsInfinity(available.Width) ? available.Height : available.Width;
        foreach (var child in Children) child.Measure(new(side, side));
        return new(side, side);
    }
}

/// Children in equal columns, as many as fit [minimum] wide.
public sealed class Columns(double minimum, double spacing, double rowSpacing, int most = int.MaxValue, int fewest = 1) : Panel
{
    /// Told when another number of columns fits.
    public Action<int>? Fits;
    private int columns;

    private (int Count, double Width) Layout(double width)
    {
        var count = Math.Clamp((int)((width + spacing) / (minimum + spacing)), fewest, most);
        return (count, Math.Max(0, (width - (count - 1) * spacing) / count));
    }

    protected override Size MeasureOverride(Size available)
    {
        var (count, width) = Layout(available.Width);
        if (count != columns) { columns = count; Fits?.Invoke(count); }
        double height = 0;
        for (var at = 0; at < Children.Count; at += count)
        {
            var row = Children.Skip(at).Take(count).ToList();
            foreach (var child in row) child.Measure(new(width, double.PositiveInfinity));
            height += row.Max(child => child.DesiredSize.Height) + (at > 0 ? rowSpacing : 0);
        }
        return new(available.Width, height);
    }

    protected override Size ArrangeOverride(Size final)
    {
        var (count, width) = Layout(final.Width);
        var top = 0.0;
        for (var at = 0; at < Children.Count; at += count)
        {
            var row = Children.Skip(at).Take(count).ToList();
            var height = row.Max(child => child.DesiredSize.Height);
            for (var column = 0; column < row.Count; column++) row[column].Arrange(new(column * (width + spacing), top, width, height));
            top += height + rowSpacing;
        }
        return final;
    }
}

/// A symbol, in the colour of the text around it.
public sealed class Icon : Control
{
    private sealed record Shape(Geometry Geometry, double Line);
    private static readonly Dictionary<string, List<Shape>> Shapes = Load();

    private static Dictionary<string, List<Shape>> Load()
    {
        var shapes = new Dictionary<string, List<Shape>>();
        foreach (var line in Assets.Text("icons.txt").Split('\n').Where(line => line.Length > 0 && line[0] != '#'))
        {
            var parts = line.Split('|');
            var geometry = StreamGeometry.Parse(parts[1] == "F" ? "F1 " + parts[2] : parts[2]);
            if (parts[1] == "F") geometry.Transform = new ScaleTransform(1 / 40.0, 1 / 40.0);
            if (!shapes.TryGetValue(parts[0], out var shape)) shapes[parts[0]] = shape = [];
            shape.Add(new(geometry, parts[1][0] == 's' ? double.Parse(parts[1][1..], CultureInfo.InvariantCulture) : 0));
        }
        return shapes;
    }

    public static bool Has(string name) => Shapes.ContainsKey(name);
    public static readonly StyledProperty<IBrush?> ForegroundProperty = TextElement.ForegroundProperty.AddOwner<Icon>();

    private string name;
    private double size;

    static Icon() => AffectsRender<Icon>(ForegroundProperty);

    public Icon(string name, double size, IBrush? brush = null)
    {
        this.name = name;
        this.size = size;
        if (brush is not null) SetValue(ForegroundProperty, brush);
        this.Center();
        IsHitTestVisible = false;
    }

    public string Symbol { get => name; set { if (name == value) return; name = value; InvalidateVisual(); } }

    protected override Size MeasureOverride(Size available) => new(Math.Ceiling(size * 1.25), Math.Ceiling(size * 1.25));

    public override void Render(DrawingContext context)
    {
        if (GetValue(ForegroundProperty) is not { } brush || !Shapes.TryGetValue(name, out var shapes)) return;
        var side = size * 1.25;
        using (context.PushTransform(Matrix.CreateScale(side / 24, side / 24) * Matrix.CreateTranslation((Bounds.Width - side) / 2, (Bounds.Height - side) / 2)))
            foreach (var shape in shapes)
                context.DrawGeometry(shape.Line > 0 ? null : brush, shape.Line > 0 ? new Pen(brush, shape.Line, lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round) : null, shape.Geometry);
    }
}

/// Anything that can be clicked. It draws nothing of its own: [look] is told whether the pointer is over it and
/// whether it is pressed.
public class Pressable : Button
{
    protected override Type StyleKeyOverride => typeof(Pressable);
    private readonly Action<bool, bool>? look;

    public Pressable(Control content, Action? click = null, Action<bool, bool>? look = null, double pressedScale = 1, double fades = 0.4)
    {
        this.look = look;
        Template = new FuncControlTemplate<Pressable>((_, _) => new ContentPresenter { Name = "PART_ContentPresenter", Background = Brushes.Transparent, [!ContentPresenter.ContentProperty] = this[!ContentProperty] });
        Content = content;
        HorizontalAlignment = HorizontalAlignment.Left;
        VerticalAlignment = VerticalAlignment.Center;
        this.Clickable();
        if (pressedScale != 1) content.Animate(80, RenderTransformProperty);
        if (click is not null) Click += (_, _) => click();
        void Update()
        {
            var pressed = IsPressed && IsEffectivelyEnabled;
            if (pressedScale != 1) content.RenderTransform = UI.Scale(pressed ? pressedScale : 1);
            Opacity = IsEffectivelyEnabled ? 1 : fades;
            this.look?.Invoke(IsPointerOver && IsEffectivelyEnabled, pressed);
        }
        PropertyChanged += (_, change) =>
        {
            if (change.Property == IsPointerOverProperty || change.Property == IsPressedProperty || change.Property == IsEffectivelyEnabledProperty) Update();
        };
        Update();
    }
}

/// The app's kinds of button.
public static class Buttons
{
    /// A lime capsule with dark text, deeper lime while pressed: the main action of a page.
    public static Pressable Accent(string label, Action click)
    {
        var box = UI.Box(UI.Text(label, weight: FontWeight.SemiBold, brush: Look.OnAccent), Look.Accent, 100, new(14, 6));
        return new(box, click, (_, pressed) => box.Background = pressed ? Look.AccentDeep : Look.Accent, 0.97);
    }

    /// A symbol in a lime circle, dark on the lime, deeper lime and a little smaller while pressed.
    public static Pressable AccentCircle(string icon, double size, string tip, Action click)
    {
        var box = UI.Box(new Icon(icon, size * 0.44, Look.OnAccent), Look.Accent, size / 2).Size(size, size);
        return new Pressable(box, click, (_, pressed) => box.Background = pressed ? Look.AccentDeep : Look.Accent, 0.92).Tip(tip);
    }

    /// A symbol in a circle that tints under the pointer and deepens while pressed. A filled one keeps a
    /// faint circle at rest and its symbol at full strength; otherwise the symbol is grey until pointed at.
    public static Pressable Circle(Control symbol, string tip, Action click, double size = 32, bool filled = false)
    {
        var palette = Look.Current;
        var ground = UI.Box(null, palette.Text, size / 2).Animate(120, Visual.OpacityProperty);
        var box = UI.Layers(ground, symbol).Size(size, size);
        return new Pressable(box, click, (over, pressed) =>
        {
            ground.Opacity = pressed ? 0.16 : over ? 0.1 : filled ? 0.06 : 0;
            box.Ink(filled || over || pressed ? palette.Text : palette.TextAt(0.6));
        }, 0.92).Tip(tip);
    }

    public static Pressable Circle(string icon, string tip, Action click, double size = 32, bool filled = false) => Circle(new Icon(icon, size * 0.44), tip, click, size, filled);

    /// A push button: its label in the theme's ink on a faint ground.
    public static Pressable Push(string label, Action click, bool destructive = false, string? icon = null, bool menu = false, bool large = false)
    {
        var palette = Look.Current;
        var brush = destructive ? palette.Red : palette.Ink;
        var box = UI.Box(UI.Row(6, icon is null ? null : new Icon(icon, 12, brush), UI.Text(label, brush: brush), menu ? new Icon("chevrons", 10, brush) : null),
            palette.TextAt(0.07), 6, large ? new(14, 7) : new(10, 4));
        return new(box, click, (over, pressed) => box.Background = palette.TextAt(pressed ? 0.18 : over ? 0.11 : 0.07));
    }

    /// Only its label.
    public static Pressable Plain(string label, Action click, IBrush? brush = null, double size = Fonts.Body)
    {
        var text = UI.Text(label, size, brush: brush ?? Look.Text);
        return new(text, click, (over, pressed) => text.Opacity = pressed ? 0.5 : over ? 0.8 : 1);
    }

    /// Only a symbol.
    public static Pressable Symbol(Icon icon, string tip, Action click, double width, double? height = null)
    {
        var box = UI.Layers(icon).Size(width, height ?? width);
        return new Pressable(box, click, (_, pressed) => box.Opacity = pressed ? 0.5 : 1).Tip(tip);
    }
}

/// Eight fading spokes going round.
public sealed class Spinner : Control
{
    private readonly double size;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(100) };
    private readonly IBrush[] shades;
    private int step;

    public Spinner(double size = 16)
    {
        this.size = size;
        var palette = Look.Current;
        shades = Enumerable.Range(0, 8).Select(spoke => palette.TextAt(0.15 + 0.55 * spoke / 7)).ToArray();
        this.Size(size, size).Center();
        timer.Tick += (_, _) => { step = (step + 1) % 8; InvalidateVisual(); };
        AttachedToVisualTree += (_, _) => timer.Start();
        DetachedFromVisualTree += (_, _) => timer.Stop();
    }

    public override void Render(DrawingContext context)
    {
        var middle = new Point(size / 2, size / 2);
        for (var spoke = 0; spoke < 8; spoke++)
        {
            var angle = spoke * Math.PI / 4;
            var way = new Vector(Math.Sin(angle), -Math.Cos(angle));
            context.DrawLine(new Pen(shades[(spoke - step + 15) % 8], size / 9, lineCap: PenLineCap.Round), middle + way * (size * 0.24), middle + way * (size * 0.43));
        }
    }
}

/// A slider: a filled bar and a white knob. A click anywhere on it moves the knob there.
public sealed class SlideBar : Control
{
    private readonly bool compact;
    private readonly Palette palette = Look.Current;
    private double value, maximum = 1;

    public double Step { get; init; }
    /// How far an arrow key goes.
    public double KeyStep { get; init; } = 0.05;
    /// Told each place the knob is dragged to, and where it is let go.
    public Action<double>? Moved, Released;
    public bool Dragging { get; private set; }

    public SlideBar(bool compact)
    {
        this.compact = compact;
        Height = compact ? 16 : 20;
        Focusable = true;
        this.Clickable();
        VerticalAlignment = VerticalAlignment.Center;
    }

    public double Value { get => value; set { if (Dragging || this.value == value) return; this.value = value; InvalidateVisual(); } }
    public double Maximum { get => maximum; set { if (maximum == value) return; maximum = value; InvalidateVisual(); } }

    private Size Knob => compact ? new(18, 14) : new(20, 16);

    public override void Render(DrawingContext context)
    {
        double height = compact ? 4 : 5, middle = Bounds.Height / 2, travel = Math.Max(0, Bounds.Width - Knob.Width);
        var x = Math.Clamp(maximum > 0 ? value / maximum : 0, 0, 1) * travel;
        using var fade = context.PushOpacity(IsEffectivelyEnabled ? 1 : 0.45);
        context.FillRectangle(Brushes.Transparent, new Rect(Bounds.Size));
        context.DrawRectangle(palette.TextAt(0.2), null, new Rect(0, middle - height / 2, Bounds.Width, height), height / 2, height / 2);
        context.DrawRectangle(palette.Ink, null, new Rect(0, middle - height / 2, x + Knob.Width / 2, height), height / 2, height / 2);
        context.DrawRectangle(Brushes.White, null, new RoundedRect(new Rect(x, middle - Knob.Height / 2, Knob.Width, Knob.Height), Knob.Height / 2),
            new BoxShadows(new BoxShadow { Blur = 3, OffsetY = 0.5, Color = Look.Rgb(0, 0.35) }));
    }

    private void Go(double x)
    {
        var place = Math.Clamp((x - Knob.Width / 2) / Math.Max(1, Bounds.Width - Knob.Width), 0, 1) * maximum;
        value = Step > 0 ? Math.Round(place / Step) * Step : place;
        InvalidateVisual();
        Moved?.Invoke(value);
    }

    protected override void OnPointerPressed(PointerPressedEventArgs args)
    {
        if (!args.Pressed(this)) return;
        Dragging = true;
        args.Pointer.Capture(this);
        args.Handled = true;
        Go(args.GetPosition(this).X);
    }

    protected override void OnPointerMoved(PointerEventArgs args) { if (Dragging) Go(args.GetPosition(this).X); }

    protected override void OnPointerReleased(PointerReleasedEventArgs args) { if (Dragging) End(); }
    protected override void OnPointerCaptureLost(PointerCaptureLostEventArgs args) { if (Dragging) End(); }

    private void End()
    {
        Dragging = false;
        Released?.Invoke(value);
    }

    protected override void OnKeyDown(KeyEventArgs args)
    {
        if (args.KeyModifiers != KeyModifiers.None || args.Key is not (Key.Left or Key.Right)) return;
        value = Math.Clamp(value + (args.Key == Key.Left ? -1 : 1) * Math.Max(Step, KeyStep * maximum), 0, maximum);
        InvalidateVisual();
        Moved?.Invoke(value);
        Released?.Invoke(value);
        args.Handled = true;
    }
}

/// An on/off switch.
public static class Switch
{
    public static Pressable Make(string label, Func<bool> get, Action<bool> set)
    {
        var knob = UI.Box(null, Brushes.White, 8).Size(22, 16).At(HorizontalAlignment.Left, VerticalAlignment.Center).Pad(2, 0, 0, 0).Animate(150, Visual.RenderTransformProperty);
        var on = UI.Box(null, Look.Ink, 10).Animate(150, Visual.OpacityProperty);
        var body = UI.Layers(UI.Box(null, Look.TextAt(0.2), 10), on, knob).Size(40, 20);
        body.Track(_ =>
        {
            on.Opacity = get() ? 1 : 0;
            knob.RenderTransform = UI.Shift(get() ? 14 : 0, 0);
        });
        return new Pressable(body, () => set(!Reaction.Untracked(get))).Tip(label);
    }
}

/// A few choices side by side, one of them chosen.
public static class Segments
{
    public static Control Make<T>(IReadOnlyList<(string Label, T Value)> choices, Func<T> get, Action<T> set)
    {
        var palette = Look.Current;
        var row = UI.Row(0, choices.Select(choice =>
        {
            var text = UI.Text(choice.Label, brush: null);
            var box = UI.Box(text, null, 6, new(12, 3));
            var button = new Pressable(box, () => set(choice.Value));
            box.Track(_ =>
            {
                var chosen = EqualityComparer<T>.Default.Equals(get(), choice.Value);
                box.Background = chosen ? palette.Ink : Brushes.Transparent;
                text.Foreground = chosen ? palette.Of(0xF5F5F5, 0x131313) : palette.Text;
                text.FontWeight = chosen ? FontWeight.Medium : FontWeight.Normal;
            });
            return (Control)button;
        }).ToArray());
        return UI.Box(row, palette.TextAt(0.08), 7, new(1)).At(HorizontalAlignment.Left, VerticalAlignment.Center);
    }
}

/// A field to type in.
public sealed class Field : Border
{
    public TextBox Box { get; }
    public Action? Submit, Cancel;

    public string Text { get => Box.Text ?? ""; set => Box.Text = value; }

    public Field(string prompt, bool secret = false, double size = Fonts.Body, bool plain = false, FontWeight weight = FontWeight.Normal)
    {
        var palette = Look.Current;
        Box = new TextBox
        {
            PlaceholderText = prompt, FontSize = size, FontWeight = weight, Padding = default, MinHeight = 0, MinWidth = 0, BorderThickness = default, Background = Brushes.Transparent,
            VerticalContentAlignment = VerticalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Foreground = palette.Text, CaretBrush = palette.Ink,
            SelectionBrush = palette.InkAt(0.35), PlaceholderForeground = palette.TextAt(0.4),
        };
        if (secret) Box.PasswordChar = '•';
        Avalonia.Automation.AutomationProperties.SetName(Box, prompt);
        Child = Box;
        if (!plain)
        {
            Background = palette.TextAt(0.06);
            BorderBrush = palette.Separator;
            BorderThickness = new(1);
            CornerRadius = new(6);
            Padding = new(8, 5);
            Box.GotFocus += (_, _) => BorderBrush = palette.InkAt(0.7);
            Box.LostFocus += (_, _) => BorderBrush = palette.Separator;
        }
        Box.AddHandler(KeyDownEvent, (_, args) =>
        {
            if (args.Key == Key.Enter && Submit is not null) { args.Handled = true; Submit(); }
            else if (args.Key == Key.Escape && Cancel is not null) { args.Handled = true; Cancel(); }
        }, Avalonia.Interactivity.RoutingStrategies.Tunnel);
    }

    /// Takes the keyboard once it is on screen.
    public Field Focused()
    {
        void Take() => Dispatcher.UIThread.Post(() => { Box.Focus(); Box.SelectAll(); }, DispatcherPriority.Loaded);
        if (TopLevel.GetTopLevel(Box) is not null) Take(); else Box.AttachedToVisualTree += (_, _) => Take();
        return this;
    }
}

/// A search field as the app draws it, in the header and on a list's page: a magnifier, the text and a
/// clear button, in a capsule of the card colour, outlined in the theme's ink while it has the focus.
public sealed class SearchBox : Border
{
    public Field Field { get; }

    public SearchBox(string prompt, double width, double height, Action clear)
    {
        var palette = Look.Current;
        Field = new Field(prompt, size: Fonts.Callout + 0.5, plain: true) { Cancel = clear };
        Child = UI.Row(6, new Icon("search", 13, Look.Secondary), Field.Grow(), Buttons.Symbol(new Icon("close.fill", 13, Look.Secondary), "Close Search", clear, 18));
        this.Size(width, height);
        Padding = new(10, 0);
        CornerRadius = new(height / 2);
        Background = Look.Card;
        BorderThickness = new(1);
        BorderBrush = Brushes.Transparent;
        Field.Box.GotFocus += (_, _) => BorderBrush = palette.InkAt(0.7);
        Field.Box.LostFocus += (_, _) => BorderBrush = Brushes.Transparent;
    }
}

/// A line of a menu; null draws a line between them.
public sealed record MenuEntry(string Label, Action? Act = null, bool Destructive = false, bool Enabled = true, bool Checked = false, string? Icon = null);

public static class Menus
{
    private static IEnumerable<Control> Items(IEnumerable<MenuEntry?> entries) => entries.Select(entry =>
    {
        if (entry is null) return (Control)new Separator();
        var item = new MenuItem { Header = entry.Label.Replace("_", "__"), IsEnabled = entry.Enabled && entry.Act is not null }.Clickable();
        if (entry.Destructive) item.Foreground = Look.Main.Red;
        if (entry.Checked) item.Icon = new Icon("check", 12);
        else if (entry.Icon is { } icon) item.Icon = new Icon(icon, 12);
        item.Click += (_, _) => entry.Act?.Invoke();
        return item;
    });

    /// Opens under [anchor].
    public static void Drop(Control anchor, IEnumerable<MenuEntry?> entries)
    {
        var flyout = new MenuFlyout { Placement = PlacementMode.BottomEdgeAlignedRight };
        foreach (var item in Items(entries)) flyout.Items.Add(item);
        flyout.ShowAt(anchor);
    }

    /// Opens on a right click on [control], made of what [entries] gives then.
    public static T Context<T>(this T control, Func<IEnumerable<MenuEntry?>> entries) where T : Control
    {
        control.ContextRequested += (_, args) =>
        {
            var items = Items(entries()).ToList();
            if (items.Count == 0) return;
            args.Handled = true;
            var menu = new ContextMenu();
            foreach (var item in items) menu.Items.Add(item);
            menu.Open(control);
        };
        return control;
    }
}

/// A ring filling in the theme's lime; dimmed while nothing is being read.
public sealed class ProgressRing : Control
{
    private readonly double size;
    private readonly Palette palette = Look.Current;
    private double fraction;

    public ProgressRing(double size = 15)
    {
        this.size = size;
        this.Size(size, size).Center();
    }

    public double Fraction { get => fraction; set { if (fraction == value) return; fraction = value; InvalidateVisual(); } }
    public bool Stalled { set => Opacity = value ? 0.5 : 1; }

    public override void Render(DrawingContext context)
    {
        var line = size / 6;
        var middle = new Point(size / 2, size / 2);
        var radius = (size - line) / 2;
        context.DrawEllipse(null, new Pen(palette.TextAt(0.15), line), middle, radius, radius);
        var share = Math.Clamp(fraction, 0.02, 0.9999);
        var arc = new StreamGeometry();
        using (var draw = arc.Open())
        {
            draw.BeginFigure(new(middle.X, middle.Y - radius), false);
            var angle = share * 2 * Math.PI;
            draw.ArcTo(new(middle.X + radius * Math.Sin(angle), middle.Y - radius * Math.Cos(angle)), new(radius, radius), 0, share > 0.5, SweepDirection.Clockwise);
            draw.EndFigure(false);
        }
        context.DrawGeometry(null, new Pen(palette.Ink, line, lineCap: PenLineCap.Round), arc);
        var pen = new Pen(palette.Text, size / 11, lineCap: PenLineCap.Round);
        double up = size * 0.2, side = size * 0.15;
        context.DrawLine(pen, new(middle.X, middle.Y - up), new(middle.X, middle.Y + up));
        context.DrawLine(pen, new(middle.X - side, middle.Y + up - side), new(middle.X, middle.Y + up));
        context.DrawLine(pen, new(middle.X + side, middle.Y + up - side), new(middle.X, middle.Y + up));
    }
}

/// A page's middle when it has nothing to list: a symbol, what it means and what to do.
public static class EmptyState
{
    public static Control Make(string icon, string title, string text, Control? action = null) => UI.Column(6,
        new Icon(icon, 36, Look.Secondary).Pad(0, 0, 0, 6), UI.Text(title, Fonts.Title2, FontWeight.Bold).Center(),
        Centered(text), action?.Center().Pad(0, 8, 0, 0)).Center().Pad(24, 24);

    private static Control Centered(string text)
    {
        var block = UI.Text(text, Fonts.Callout + 0.5, brush: Look.Secondary, lines: 0);
        block.TextAlignment = TextAlignment.Center;
        block.MaxWidth = 380;
        return block.Center();
    }

    public static Control NoResults(string query) => Make("search", $"No Results for “{query}”", "Check the spelling or try a new search.");
}
