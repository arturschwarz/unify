using System.Text.Json;
using System.Text.Json.Serialization;

namespace Unify;

/// Unify's own files on this PC. Secrets never go here in the clear: see `Secrets`.
public static class AppFiles
{
    /// Whether the code runs under tests, which never read or replace the app's own data.
    public static bool Testing { get; set; }

    private static string? root;

    /// `%LOCALAPPDATA%\Unify`. Elsewhere (a development run on a Mac) a name of its own, away from the
    /// Mac app's data. `UNIFY_DATA` names another folder.
    public static string Root
    {
        get
        {
            if (root is null)
            {
                var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData, Environment.SpecialFolderOption.Create);
                root = Testing ? Path.Combine(Path.GetTempPath(), "unify-tests-" + Guid.NewGuid().ToString("N"))
                    : Environment.GetEnvironmentVariable("UNIFY_DATA") is { Length: > 0 } chosen ? chosen
                    : Path.Combine(local, OperatingSystem.IsWindows() ? "Unify" : "Unify for Windows (development)");
            }
            Directory.CreateDirectory(root);
            return root;
        }
    }

    public static string PathOf(string name) => Path.Combine(Root, name);

    /// A folder of files that can be fetched again.
    public static string CacheFolder(string name)
    {
        var folder = Path.Combine(Root, "Cache", name);
        Directory.CreateDirectory(folder);
        return folder;
    }

    public static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
    };

    /// The JSON in [file], or null when there is none. A file that cannot be read is moved aside, so
    /// that the next save does not write over it.
    public static T? Read<T>(string file) where T : class
    {
        string text;
        try { text = File.ReadAllText(file); } catch { return null; }
        try { if (JsonSerializer.Deserialize<T>(text, Json) is { } value) return value; } catch { }
        try { File.Move(file, file + ".unreadable", true); } catch { }
        return null;
    }

    public static void Write<T>(string file, T value)
    {
        try { WriteAtomically(file, JsonSerializer.SerializeToUtf8Bytes(value, Json)); } catch { }
    }

    public static void WriteAtomically(string file, byte[] data)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        var part = file + "." + Guid.NewGuid().ToString("N")[..8] + ".part";
        try
        {
            File.WriteAllBytes(part, data);
            File.Move(part, file, true);
        }
        catch
        {
            TryDelete(part);
            throw;
        }
    }

    public static void TryDelete(string file)
    {
        try { File.Delete(file); } catch { }
    }
}
