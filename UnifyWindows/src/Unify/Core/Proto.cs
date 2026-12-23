using System.Text;

namespace Unify;

/// Minimal Protobuf wire-format writer: enough for the Spotify request messages.
public sealed class ProtoWriter
{
    private readonly MemoryStream data = new();
    public byte[] Data => data.ToArray();

    private void Varint(ulong value)
    {
        while (value >= 0x80) { data.WriteByte((byte)(value | 0x80)); value >>= 7; }
        data.WriteByte((byte)value);
    }

    /// `int32`, `int64`, `uint32` and `enum` fields. Negative values take ten bytes, as Protobuf requires.
    public ProtoWriter Int(int field, long value) { Varint((ulong)field << 3); Varint((ulong)value); return this; }
    public ProtoWriter Bool(int field, bool value) => Int(field, value ? 1 : 0);

    public ProtoWriter Bytes(int field, byte[] value)
    {
        Varint((ulong)field << 3 | 2);
        Varint((ulong)value.Length);
        data.Write(value);
        return this;
    }

    public ProtoWriter String(int field, string value) => Bytes(field, Encoding.UTF8.GetBytes(value));
    public ProtoWriter Message(int field, Action<ProtoWriter> build) => Bytes(field, Build(build));

    public static byte[] Build(Action<ProtoWriter> build)
    {
        var writer = new ProtoWriter();
        build(writer);
        return writer.Data;
    }
}

public sealed class ProtoException() : Exception("The message cannot be read.");

/// A decoded message: fields by number, without a schema. Repeated fields keep their order.
public sealed class Proto
{
    private readonly Dictionary<int, List<byte[]>> blocks = [];
    private readonly Dictionary<int, ulong> varints = [];
    private readonly Dictionary<int, uint> fixed32 = [];

    public Proto(byte[] bytes)
    {
        var index = 0;
        ulong Varint()
        {
            ulong result = 0;
            for (var shift = 0; ; shift += 7)
            {
                if (index >= bytes.Length || shift >= 64) throw new ProtoException();
                var next = bytes[index++];
                result |= (ulong)(next & 0x7f) << shift;
                if ((next & 0x80) == 0) return result;
            }
        }
        while (index < bytes.Length)
        {
            var tag = Varint();
            var field = (int)(tag >> 3);
            switch (tag & 7)
            {
                case 0: varints[field] = Varint(); break;
                case 1:
                    if (index + 8 > bytes.Length) throw new ProtoException();
                    index += 8;
                    break;
                case 2:
                    var length = Varint();
                    if (length > (ulong)(bytes.Length - index)) throw new ProtoException();
                    if (!blocks.TryGetValue(field, out var list)) blocks[field] = list = [];
                    list.Add(bytes[index..(index + (int)length)]);
                    index += (int)length;
                    break;
                case 5:
                    if (index + 4 > bytes.Length) throw new ProtoException();
                    fixed32[field] = BitConverter.ToUInt32(bytes, index);
                    index += 4;
                    break;
                default: throw new ProtoException();
            }
        }
    }

    private static Proto? Try(byte[] data) { try { return new Proto(data); } catch (ProtoException) { return null; } }

    private static string? Utf8(byte[] data)
    {
        try { return new UTF8Encoding(false, true).GetString(data); } catch { return null; }
    }

    public byte[]? Bytes(int field) => blocks.GetValueOrDefault(field)?[^1];
    public string? Text(int field) => Bytes(field) is { } data ? Utf8(data) : null;
    public List<string> Texts(int field) => (blocks.GetValueOrDefault(field) ?? []).Select(Utf8).OfType<string>().ToList();
    /// A varint read as a signed 64-bit number (`int32`/`int64`/`enum`).
    public long? Number(int field) => varints.TryGetValue(field, out var value) ? (long)value : null;
    /// A `sint32`/`sint64` (ZigZag) field.
    public long? Signed(int field) => varints.TryGetValue(field, out var value) ? UnZigZag(value) : null;
    public Proto? Message(int field) => Bytes(field) is { } data ? Try(data) : null;
    public List<Proto> Messages(int field) => (blocks.GetValueOrDefault(field) ?? []).Select(Try).OfType<Proto>().ToList();

    public static long UnZigZag(ulong value) => (long)(value >> 1) ^ -(long)(value & 1);
}
