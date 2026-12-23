// Follows Melo's YouTubeDecipher (from Resona, MIT; transforms from yt-dlp-android, MIT).
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.ClearScript;
using Microsoft.ClearScript.V8;

namespace Unify;

/// Only needed when every direct client fails and the web client returns a signature-ciphered format.
/// The transform functions live in YouTube's player script and run in a V8 context of their own,
/// which has no network, file or DOM access.
public sealed class YouTubeDecipher
{
    public static readonly YouTubeDecipher Shared = new();

    private readonly Lock gate = new();
    private readonly Dictionary<string, string> signatureFunctions = [], nFunctions = [];
    private const string FullPlayer = "__FULL_PLAYER_JS__";
    private const string NParameter = "([?&]n=)([^&]+)";

    public string PlayableUrl(YouTubeFormat format, string? playerScript)
    {
        if (format.Url is { } direct) return direct;
        if (format.SignatureCipher is not { } cipher) throw new YouTubeFailure($"Format {format.Itag} has no address.");
        if (playerScript is not { } js) throw new YouTubeFailure($"Format {format.Itag} needs the player script.");
        var parameters = UrlParts.Form(cipher).ToLookup(item => item.Name, item => item.Value);
        var encrypted = parameters["s"].FirstOrDefault() ?? throw new YouTubeFailure("Missing signature.");
        var address = parameters["url"].FirstOrDefault() ?? throw new YouTubeFailure("Missing address.");
        var signature = Execute(Cached(signatureFunctions, js, SignatureFunction), encrypted) ?? throw new YouTubeFailure("The signature could not be computed.");
        return TransformN($"{address}&{parameters["sp"].FirstOrDefault() ?? "sig"}={signature}", js);
    }

    /// A web client's direct address with its `n` parameter transformed, without which it is throttled
    /// or refused.
    public string Unthrottled(string address, string? playerScript) => playerScript is null ? address : TransformN(address, playerScript);

    private string Cached(Dictionary<string, string> store, string js, Func<string, string> make)
    {
        lock (gate)
        {
            if (store.TryGetValue(js, out var known)) return known;
            var made = make(js);
            // Only the current player script is of use.
            store.Clear();
            return store[js] = made;
        }
    }

    private string TransformN(string url, string js)
    {
        if (url.FirstMatch(NParameter) is not { } match) return url;
        var function = Cached(nFunctions, js, NFunction);
        var transformed = function == FullPlayer ? Evaluate($"{js}\n;{DiscoveryScript(match[2])}") : Execute(function, match[2]);
        return url.Replace(match[0], match[1] + (transformed ?? match[2]));
    }

    private static string SignatureFunction(string js)
    {
        string[] patterns = [@"\.sig\|\|([a-zA-Z0-9$]+)\(", @"\.signature\s*=\s*([a-zA-Z0-9$]+)\(", @"""signature""\s*,\s*([a-zA-Z0-9$]+)\("];
        var name = patterns.Select(pattern => js.FirstMatch(pattern)?[1]).FirstOrDefault(found => found is not null)
            ?? throw new YouTubeFailure("Signature function not found.");
        var main = JsSource.FunctionBody(js, name) ?? throw new YouTubeFailure("Signature function unreadable.");
        return main.FirstMatch(@"([a-zA-Z0-9$]{2,4})\.[a-zA-Z0-9$]+\(")?[1] is { } helperName && JsSource.ObjectLiteral(js, helperName) is { } helper
            ? $"(function(){{var {helperName}={helper};\nreturn {main};}})()" : main;
    }

    private static string NFunction(string js)
    {
        string[] patterns =
        [
            @"\.get\(""n""\)\)&&\([a-zA-Z0-9_$]+=([a-zA-Z0-9_\[\]$]{2,40})\(",
            @"[a-zA-Z0-9_$]+&&\([a-zA-Z0-9_$]+=([a-zA-Z0-9_\[\]$]{2,40})\([a-zA-Z0-9_$]",
            @"\.get\(""n""\)\)&&\([a-zA-Z_$]=([a-zA-Z0-9_$]{2,4})\[",
            @"([a-zA-Z0-9_$]{3,})\s*=\s*function\s*\([a-zA-Z_$]\)\s*\{var\s+[a-zA-Z_$]\s*=\s*[a-zA-Z_$]\.split\(""""\)",
        ];
        var name = patterns.Select(pattern => js.FirstMatch(pattern)?[1]).FirstOrDefault(found => found is not null);
        if (name?.IndexOf('[') is > 0 and var bracket)
        {
            _ = int.TryParse(name[(bracket + 1)..].Split(']')[0], out var index);
            var items = js.FirstMatch($@"var\s+{Regex.Escape(name[..bracket])}\s*=\s*\[([^\]]+)]")?[1].Split(',');
            name = items is not null && index < items.Length ? items[index].Trim() : null;
        }
        return name is not null && JsSource.FunctionBody(js, name) is { } body && PlausibleN(body) ? body : FullPlayer;
    }

    private static bool PlausibleN(string function)
    {
        const string a = "abcdefghijklmnopq", b = "qponmlkjihgfedcba";
        static bool Transformed(string? result, string input) => result is not (null or "undefined" or "null") && result != input
            && result.Length >= 5 && result.Length <= input.Length + 2 && result.Matches("[A-Za-z0-9_-]+") && !result.Matches("[0-9a-f]+");
        var first = Execute(function, a);
        var second = Execute(function, b);
        return Transformed(first, a) && Transformed(second, b) && first != second;
    }

    private static string? Execute(string function, string argument) =>
        Evaluate($"(function(){{var fn={function};return fn({JsonSerializer.Serialize(argument)});}})();");

    private static string? Evaluate(string script)
    {
        try
        {
            using var engine = new V8ScriptEngine();
            // A script that never ends is stopped.
            using var limit = new Timer(_ => { try { engine.Interrupt(); } catch { } }, null, 15_000, Timeout.Infinite);
            return engine.Evaluate(script) switch { null or Undefined => null, var value => value.ToString() };
        }
        catch (Exception error) when (error is ScriptEngineException or ScriptInterruptedException) { return null; }
    }

    private static string DiscoveryScript(string value) => $$$$"""
        (function(){
          var nVal={{{{JsonSerializer.Serialize(value)}}}},ti="abcdefghijklmnopq",ti2="qponmlkjihgfedcbaZ",res=nVal;
          function ok(r,i){return typeof r==='string'&&r!==i&&r!=='undefined'&&r!=='null'&&r.indexOf('=')<0&&r.indexOf('+')<0&&r.indexOf('/')<0&&r.indexOf(':')<0&&r.length>=5&&r.length<=i.length+2&&/^[A-Za-z0-9_-]+$/.test(r)&&!/^[0-9a-f]+$/.test(r);}
          function real(fn){try{var a=fn(ti),b=fn(ti2);return ok(a,ti)&&ok(b,ti2)&&a!==b;}catch(e){return false;}}
          try{var g=globalThis._yt_player||{};var keys=Object.keys(g).filter(function(k){return k.length>=2&&k.length<=4&&typeof g[k]==='function';});
            for(var i=0;i<keys.length;i++){if(real(g[keys[i]])){res=g[keys[i]](nVal);break;}}}catch(e){}
          return res;
        })()
        """;
}

/// Pulls a function or an object literal out of the player script by matching braces.
public static class JsSource
{
    public static string? FunctionBody(string js, string name)
    {
        var escaped = Regex.Escape(name);
        var match = Regex.Match(js, $@"(?:{escaped}\s*=\s*function|function\s+{escaped})\s*\([^)]*\)\s*\{{");
        return match.Success && MatchingBrace(js, match.Index + match.Length - 1) is { } close ? js[match.Index..(close + 1)] : null;
    }

    public static string? ObjectLiteral(string js, string name)
    {
        var match = Regex.Match(js, $@"var\s+{Regex.Escape(name)}\s*=\s*\{{");
        var open = match.Index + match.Length - 1;
        return match.Success && MatchingBrace(js, open) is { } close ? js[open..(close + 1)] : null;
    }

    public static int? MatchingBrace(string js, int open)
    {
        var depth = 0;
        char? quote = null;
        var previous = ' ';
        for (var index = open; index < js.Length; index++)
        {
            var character = js[index];
            if (quote is { } current)
            {
                if (character == current && previous != '\\') quote = null;
            }
            else if (character is '"' or '\'' or '`') quote = character;
            else if (character == '{') depth++;
            else if (character == '}' && --depth == 0) return index;
            previous = character;
        }
        return null;
    }
}
