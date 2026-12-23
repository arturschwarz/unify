using Avalonia;
using Avalonia.Controls;
using Avalonia.Threading;

namespace Unify;

/// Observation as the Mac app's `@Observable` has it: an effect notes every state it reads while it runs,
/// and runs again when one of them changes. States and effects belong to the UI thread.
public interface IState { void Remove(Reaction effect); }

public sealed class State<T>(T value) : IState
{
    private T current = value;
    private HashSet<Reaction>? readers;

    public T Value
    {
        get
        {
            if (Reaction.Current is { } effect && effect.Read(this)) (readers ??= []).Add(effect);
            return current;
        }
        set
        {
            if (EqualityComparer<T>.Default.Equals(current, value)) return;
            current = value;
            Touch();
        }
    }

    /// The value, without the running effect depending on it.
    public T Peek => current;

    /// Tells the readers of something changed in place.
    public void Touch()
    {
        if (readers is null || readers.Count == 0) return;
        foreach (var effect in readers.ToArray()) effect.Invalidate();
    }

    void IState.Remove(Reaction effect) => readers?.Remove(effect);
}

public sealed class Reaction(Action body) : IDisposable
{
    [ThreadStatic] internal static Reaction? Current;

    /// Where changed effects run: after the current event, once however many states changed.
    public static Action<Action> Post = action => Dispatcher.UIThread.Post(action, DispatcherPriority.Normal);

    private readonly HashSet<IState> reads = [];
    private bool queued, disposed;

    internal bool Read(IState state) => reads.Add(state);

    public void Run()
    {
        if (disposed) return;
        Forget();
        var outer = Current;
        Current = this;
        try { body(); }
        finally { Current = outer; }
    }

    internal void Invalidate()
    {
        if (queued || disposed) return;
        queued = true;
        Post(() => { queued = false; Run(); });
    }

    private void Forget()
    {
        foreach (var state in reads) state.Remove(this);
        reads.Clear();
    }

    public void Dispose()
    {
        disposed = true;
        Forget();
    }

    /// Runs [body] without the effect around it depending on what it reads.
    public static T Untracked<T>(Func<T> body)
    {
        var outer = Current;
        Current = null;
        try { return body(); }
        finally { Current = outer; }
    }

    public static void Untracked(Action body) => Untracked(() => { body(); return 0; });
}

public static class ReactiveControls
{
    /// Runs [body] while [control] is in a window, and again whenever something it read changes.
    public static T Track<T>(this T control, Action<T> body) where T : Control
    {
        Reaction? effect = null;
        void Start()
        {
            if (effect is not null) return;
            effect = new Reaction(() => body(control));
            effect.Run();
        }
        control.AttachedToVisualTree += (_, _) => Start();
        control.DetachedFromVisualTree += (_, _) => { effect?.Dispose(); effect = null; };
        if (control.IsAttachedToVisualTree()) Start();
        return control;
    }

    private static bool IsAttachedToVisualTree(this Control control) => TopLevel.GetTopLevel(control) is not null;
}
