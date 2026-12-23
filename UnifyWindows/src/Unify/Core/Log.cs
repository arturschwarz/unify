namespace Unify;

/// What Unify notes about playback and downloads while it runs, in `log.txt`: never secrets, addresses with
/// tokens or what is listened to by name.
public static class Log
{
    private static readonly Lock Gate = new();
    private const long Limit = 1_000_000;

    public static void Note(string message)
    {
        var line = $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {message}";
        if (AppFiles.Testing || Environment.GetEnvironmentVariable("UNIFY_LOG") is not null) Console.Error.WriteLine(line);
        if (AppFiles.Testing) return;
        lock (Gate)
        {
            try
            {
                var file = new FileInfo(AppFiles.PathOf("log.txt"));
                if (file.Exists && file.Length > Limit) file.MoveTo(AppFiles.PathOf("log.old.txt"), true);
                File.AppendAllText(AppFiles.PathOf("log.txt"), line + Environment.NewLine);
            }
            catch { }
        }
    }
}
