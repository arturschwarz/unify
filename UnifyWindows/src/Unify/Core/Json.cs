using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Unify;

/// Reading the services' JSON, whose shape is never certain: a missing or odd value reads as null.
public static class JsonReading
{
    public static JsonObject ParseObject(byte[] data)
    {
        try { if (JsonNode.Parse(data) is JsonObject found) return found; } catch (JsonException) { }
        throw new HttpFailure("The answer is not a JSON object.");
    }

    public static JsonObject ParseObject(string text) => ParseObject(Encoding.UTF8.GetBytes(text));

    public static byte[] Bytes(this JsonObject value) => Encoding.UTF8.GetBytes(value.ToJsonString());

    public static JsonObject? Obj(this JsonObject? node, string key) => node?[key] as JsonObject;
    public static JsonArray? Arr(this JsonObject? node, string key) => node?[key] as JsonArray;
    public static List<JsonObject> Objs(this JsonObject? node, string key) => (node?[key] as JsonArray)?.OfType<JsonObject>().ToList() ?? [];
    public static List<string> Strs(this JsonObject? node, string key) =>
        (node?[key] as JsonArray)?.Select(Text).OfType<string>().ToList() ?? [];

    public static string? Text(JsonNode? node) =>
        node is JsonValue value && value.GetValueKind() == JsonValueKind.String ? value.GetValue<string>() : null;

    /// A non-empty string value; null, numbers and empty strings read as null.
    public static string? Str(this JsonObject? node, string key) => Text(node?[key]) is { Length: > 0 } text ? text : null;

    public static long? Long(this JsonObject? node, string key)
    {
        if (node?[key] is not JsonValue value) return null;
        return value.GetValueKind() switch
        {
            JsonValueKind.Number => value.TryGetValue<long>(out var whole) ? whole : value.TryGetValue<double>(out var real) ? (long)real
                : long.TryParse(value.ToJsonString(), out var parsed) ? parsed : null,
            JsonValueKind.String => long.TryParse(value.GetValue<string>(), out var number) ? number : null,
            JsonValueKind.True => 1,
            JsonValueKind.False => 0,
            _ => null,
        };
    }

    public static int? Int(this JsonObject? node, string key) => node.Long(key) is { } value ? (int)Math.Clamp(value, int.MinValue, int.MaxValue) : null;

    public static bool? Bool(this JsonObject? node, string key) => node?[key] is JsonValue value ? value.GetValueKind() switch
    {
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        JsonValueKind.Number => node.Long(key) != 0,
        _ => null,
    } : null;

    /// Every object of a JSON tree, depth first.
    public static IEnumerable<JsonObject> Walk(JsonNode? node)
    {
        if (node is JsonObject found)
        {
            yield return found;
            foreach (var (_, value) in found)
                foreach (var inner in Walk(value)) yield return inner;
        }
        else if (node is JsonArray array)
        {
            foreach (var value in array)
                foreach (var inner in Walk(value)) yield return inner;
        }
    }

    /// The first value [find] gives while walking the tree.
    public static T? First<T>(JsonNode? node, Func<JsonObject, T?> find) where T : class
    {
        foreach (var found in Walk(node)) if (find(found) is { } value) return value;
        return null;
    }

    /// The text of a `runs` or `simpleText` value.
    public static string? RunsText(JsonObject? node)
    {
        if (node is null) return null;
        if (node.Str("simpleText") is { } simple) return simple;
        var text = string.Concat(node.Objs("runs").Select(run => Text(run["text"]) ?? ""));
        return text.Length == 0 ? null : text;
    }
}
