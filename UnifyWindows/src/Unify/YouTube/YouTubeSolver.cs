using System.Text.Json.Nodes;
using Microsoft.ClearScript;
using Microsoft.ClearScript.V8;

namespace Unify;

/// Unscrambles web stream addresses with yt-dlp's solver (`Assets/yt.solver.*`, Unlicense with meriyah (ISC)
/// and astring (MIT) inside): it parses YouTube's player script and runs the two functions that turn a
/// `signatureCipher` and the `n` parameter into usable ones. The player script runs in a V8 context,
/// which has no network, file or DOM access.
public sealed class YouTubeSolver
{
    public static readonly YouTubeSolver Shared = new();

    public sealed record Solutions(IReadOnlyDictionary<string, string> N, IReadOnlyDictionary<string, string> Signatures);

    private readonly Lock gate = new();
    private V8ScriptEngine? engine;
    /// The latest player script, and it in the solver's quicker, preprocessed form.
    private (string Player, string Script)? preprocessed;

    public Task<Solutions> Solve(string playerScript, IReadOnlyList<string> n, IReadOnlyList<string> signatures) =>
        Task.Run(() => { lock (gate) return SolveNow(playerScript, n, signatures); });

    private Solutions SolveNow(string playerScript, IReadOnlyList<string> n, IReadOnlyList<string> signatures)
    {
        static JsonObject Request(string type, IEnumerable<string> challenges) =>
            new() { ["type"] = type, ["challenges"] = new JsonArray([.. challenges.Select(challenge => JsonValue.Create(challenge))]) };
        var input = new JsonObject { ["requests"] = new JsonArray(Request("n", n), Request("sig", signatures)) };
        if (preprocessed is { } known && known.Player == playerScript)
        {
            input["type"] = "preprocessed";
            input["preprocessed_player"] = known.Script;
        }
        else
        {
            input["type"] = "player";
            input["player"] = playerScript;
            input["output_preprocessed"] = true;
        }
        JsonObject result;
        try
        {
            engine ??= Load();
            engine.Script.unifyInput = input.ToJsonString();
            result = JsonReading.ParseObject((string)engine.Evaluate("JSON.stringify(jsc(JSON.parse(unifyInput)))"));
        }
        catch (Exception error) when (error is ScriptEngineException or InvalidCastException or HttpFailure)
        {
            throw new YouTubeFailure("The player script could not be solved: " + error.Message);
        }
        if (result.Str("type") != "result") throw new YouTubeFailure("The player script could not be solved: " + (result.Str("error") ?? "unknown"));
        if (result.Str("preprocessed_player") is { } script) preprocessed = (playerScript, script);
        var responses = result.Objs("responses");
        Dictionary<string, string> Data(int index, IReadOnlyList<string> wanted)
        {
            if (wanted.Count == 0) return [];
            var data = responses.ElementAtOrDefault(index).Obj("data");
            if (wanted.Any(challenge => data.Str(challenge) is null))
                throw new YouTubeFailure("The stream address could not be unscrambled: " + (responses.ElementAtOrDefault(index).Str("error") ?? "no answer"));
            return wanted.Distinct().ToDictionary(challenge => challenge, challenge => data.Str(challenge)!);
        }
        return new(Data(0, n), Data(1, signatures));
    }

    private static V8ScriptEngine Load()
    {
        var engine = new V8ScriptEngine();
        engine.Execute(Assets.Text("yt.solver.lib.min.js"));
        // The core expects the library's parser and printer as globals.
        engine.Execute("Object.assign(globalThis, lib);");
        engine.Execute(Assets.Text("yt.solver.core.min.js"));
        // The player's start-up code registers a clean-up on an object that, outside a browser, never got
        // the method; without this stand-in it stops there and nothing is solved.
        engine.Execute("""
            Object.defineProperty(Object.prototype, 'addOnDisposeCallback',
                { value: function () {}, writable: true, enumerable: false, configurable: true });
            """);
        return engine;
    }
}

/// A web format's address, scrambled or not, and what has to be solved before it can be used.
public sealed record ScrambledAddress(string Base, string? Signature, string SignatureParameter, string? N)
{
    public static ScrambledAddress? Of(YouTubeFormat format)
    {
        static string? NOf(string address) => address.FirstMatch("[?&]n=([^&]+)")?[1];
        if (format.Url is { } direct) return new(direct, null, "sig", NOf(direct));
        if (format.SignatureCipher is not { } cipher) return null;
        var parts = UrlParts.Form(cipher).ToLookup(item => item.Name, item => item.Value);
        if (parts["url"].FirstOrDefault() is not { } url || parts["s"].FirstOrDefault() is not { Length: > 0 } signature) return null;
        return new(url, signature, parts["sp"].FirstOrDefault() ?? "sig", NOf(url));
    }

    /// The usable address, or null when a solution is missing.
    public string? Solved(YouTubeSolver.Solutions solutions)
    {
        var address = Base;
        if (N is not null)
        {
            if (!solutions.N.TryGetValue(N, out var solution)) return null;
            var at = address.IndexOf("n=" + N, StringComparison.Ordinal);
            address = address[..at] + "n=" + solution + address[(at + 2 + N.Length)..];
        }
        if (Signature is not null)
        {
            if (!solutions.Signatures.TryGetValue(Signature, out var solution)) return null;
            address += (address.Contains('?') ? "&" : "?") + $"{SignatureParameter}={Uri.EscapeDataString(solution)}";
        }
        return address;
    }
}
