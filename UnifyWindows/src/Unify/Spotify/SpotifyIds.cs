using System.Numerics;
using System.Text;

namespace Unify;

public static class SpotifyIds
{
    public const string Base62 = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";

    /// A 16-byte GID as a `spotify:{kind}:{22 base-62 characters}` URI.
    public static string? Uri(string kind, byte[]? gid)
    {
        if (gid is not { Length: 16 }) return null;
        var value = new BigInteger(gid, isUnsigned: true, isBigEndian: true);
        var id = new StringBuilder();
        while (!value.IsZero)
        {
            value = BigInteger.DivRem(value, 62, out var digit);
            id.Insert(0, Base62[(int)digit]);
        }
        return $"spotify:{kind}:{id.ToString().PadLeft(22, '0')}";
    }

    /// `spotify:{track|album|artist|playlist}:{id}`, also from the old `spotify:user:…:playlist:…` form.
    public static string? Canonical(string? value)
    {
        var (kind, id) = value?.Split(':') switch
        {
            ["spotify", var plain, var key] => (plain, key),
            ["spotify", "user", _, "playlist", var key] => ("playlist", key),
            _ => ("", ""),
        };
        return kind is "track" or "album" or "artist" or "playlist" && id.Length is 21 or 22 && id.All(Base62.Contains) ? $"spotify:{kind}:{id}" : null;
    }

    /// The last part of a URI.
    public static string Id(string uri) => uri[(uri.LastIndexOf(':') + 1)..];

    public static int? MetadataKind(string uri) =>
        uri.StartsWith("spotify:artist:") ? 8 : uri.StartsWith("spotify:album:") ? 9 : uri.StartsWith("spotify:track:") ? 10 : null;

    /// Image ids name their size after an 8-character family: the same hash exists at the largest size.
    public static string LargestImage(string url)
    {
        if (url.FirstMatch("^https://i\\.scdn\\.co/image/([0-9a-f]{8})([0-9a-f]{8})([0-9a-f]{24})$") is not { } match) return url;
        var largest = (match[1], match[2]) switch
        {
            ("ab67616d", "00004851" or "00001e02") => "0000b273",
            ("ab676161", "0000f178" or "00005174") => "0000e5eb",
            _ => null,
        };
        return largest is null ? url : $"https://i.scdn.co/image/{match[1]}{largest}{match[3]}";
    }

    /// `spotify:image:{hex}` or an address on Spotify's image hosts.
    public static string? Artwork(string? value)
    {
        if (value is null) return null;
        if (value.FirstMatch("^spotify:image:([a-fA-F0-9]{40})$") is { } match) return LargestImage("https://i.scdn.co/image/" + match[1].ToLowerInvariant());
        // The pictures of four albums, drawn as one.
        if (value.FirstMatch("^spotify:mosaic:[0-9a-f]{40}(:[0-9a-f]{40}){3}$") is not null) return "https://mosaic.scdn.co/640/" + value["spotify:mosaic:".Length..].Replace(":", "");
        if (!System.Uri.TryCreate(value, UriKind.Absolute, out var url) || url.Scheme != "https") return null;
        return url.Host is "i.scdn.co" or "mosaic.scdn.co" || url.Host.EndsWith(".spotifycdn.com") ? LargestImage(value) : null;
    }

    public static string? Image(byte[]? fileId) => fileId is { Length: 20 } ? "https://i.scdn.co/image/" + Convert.ToHexStringLower(fileId) : null;
}
