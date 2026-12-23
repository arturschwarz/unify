using System.Collections.Concurrent;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace Unify;

/// Secrets (the Spotify stored credential, the Google and SoundCloud sessions), encrypted by Windows for
/// this user account (DPAPI): never in the settings or logs. The Credential Manager is not used, since a
/// Google session is larger than the 2560 bytes it takes.
///
/// Under tests, and on a system other than Windows, they stay in memory and go with the process.
public static class Secrets
{
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("de.arturschwarz.unify");
    private static readonly ConcurrentDictionary<string, byte[]> Memory = new();
    private static readonly Lock Gate = new();

    private static bool InMemory => AppFiles.Testing || !OperatingSystem.IsWindows();

    private static string FileOf(string account) =>
        Path.Combine(AppFiles.Root, "Secrets", string.Concat(account.Select(c => char.IsLetterOrDigit(c) || c is '.' or '-' ? c : '_')));

    public static void Save(byte[] data, string account)
    {
        if (InMemory || !OperatingSystem.IsWindows()) { Memory[account] = data; return; }
        lock (Gate) SaveProtected(data, FileOf(account));
    }

    public static byte[]? Load(string account)
    {
        if (InMemory || !OperatingSystem.IsWindows()) return Memory.GetValueOrDefault(account);
        lock (Gate) return LoadProtected(FileOf(account));
    }

    public static void Delete(string account)
    {
        if (InMemory) { Memory.TryRemove(account, out _); return; }
        lock (Gate) AppFiles.TryDelete(FileOf(account));
    }

    public static void SaveJson(JsonObject value, string account) => Save(Encoding.UTF8.GetBytes(value.ToJsonString()), account);

    public static JsonObject? LoadJson(string account)
    {
        try { return Load(account) is { } data ? JsonNode.Parse(data) as JsonObject : null; } catch { return null; }
    }

    [SupportedOSPlatform("windows")]
    private static void SaveProtected(byte[] data, string file) =>
        AppFiles.WriteAtomically(file, ProtectedData.Protect(data, Entropy, DataProtectionScope.CurrentUser));

    [SupportedOSPlatform("windows")]
    private static byte[]? LoadProtected(string file)
    {
        try { return File.Exists(file) ? ProtectedData.Unprotect(File.ReadAllBytes(file), Entropy, DataProtectionScope.CurrentUser) : null; }
        catch { return null; }
    }
}
