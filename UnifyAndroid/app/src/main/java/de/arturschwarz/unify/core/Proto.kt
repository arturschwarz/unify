package de.arturschwarz.unify.core

import java.io.ByteArrayOutputStream

/** Minimal Protobuf wire-format writer: enough for the Spotify request messages. */
class ProtoWriter {
    private val out = ByteArrayOutputStream()
    val data: ByteArray get() = out.toByteArray()

    fun varint(value: Long) {
        var rest = value
        while (rest and 0x7fL.inv() != 0L) {
            out.write(((rest and 0x7f) or 0x80).toInt())
            rest = rest ushr 7
        }
        out.write(rest.toInt())
    }

    private fun tag(field: Int, wire: Int) = varint((field shl 3 or wire).toLong())

    /** `int32`, `int64`, `uint32` and `enum` fields. Negative values take ten bytes, as Protobuf requires. */
    fun int(field: Int, value: Long) {
        tag(field, 0)
        varint(value)
    }

    fun int(field: Int, value: Int) = int(field, value.toLong())
    fun bool(field: Int, value: Boolean) = int(field, if (value) 1 else 0)

    fun bytes(field: Int, value: ByteArray) {
        tag(field, 2)
        varint(value.size.toLong())
        out.write(value)
    }

    fun string(field: Int, value: String) = bytes(field, value.toByteArray(Charsets.UTF_8))

    fun message(field: Int, build: ProtoWriter.() -> Unit) = bytes(field, proto(build))
}

fun proto(build: ProtoWriter.() -> Unit): ByteArray = ProtoWriter().apply(build).data

class ProtoError : Exception("Unreadable Protobuf message.")

/** A decoded message: fields by number, without a schema. Repeated fields keep their order. */
class Proto(data: ByteArray) {
    private val lengthDelimited = HashMap<Int, MutableList<ByteArray>>()
    private val varints = HashMap<Int, Long>()
    private val fixed32 = HashMap<Int, Int>()

    init {
        var index = 0
        fun readVarint(): Long {
            var result = 0L
            var shift = 0
            while (true) {
                if (index >= data.size || shift >= 64) throw ProtoError()
                val byte = data[index].toInt() and 0xff
                index++
                result = result or ((byte and 0x7f).toLong() shl shift)
                if (byte and 0x80 == 0) return result
                shift += 7
            }
        }
        while (index < data.size) {
            val tag = readVarint()
            val field = (tag ushr 3).toInt()
            when ((tag and 7).toInt()) {
                0 -> varints[field] = readVarint()
                1 -> {
                    if (index + 8 > data.size) throw ProtoError()
                    index += 8
                }
                2 -> {
                    val length = readVarint()
                    if (length < 0 || index + length > data.size) throw ProtoError()
                    lengthDelimited.getOrPut(field) { mutableListOf() }.add(data.copyOfRange(index, index + length.toInt()))
                    index += length.toInt()
                }
                5 -> {
                    if (index + 4 > data.size) throw ProtoError()
                    var value = 0
                    for (offset in 0 until 4) value = value or ((data[index + offset].toInt() and 0xff) shl (8 * offset))
                    fixed32[field] = value
                    index += 4
                }
                else -> throw ProtoError()
            }
        }
    }

    fun bytes(field: Int): ByteArray? = lengthDelimited[field]?.lastOrNull()
    fun text(field: Int): String? = bytes(field)?.toString(Charsets.UTF_8)
    fun texts(field: Int): List<String> = lengthDelimited[field]?.map { it.toString(Charsets.UTF_8) } ?: emptyList()

    /** A varint read as a signed 64-bit number (`int32`/`int64`/`enum`). */
    fun number(field: Int): Long? = varints[field]

    /** A `sint32`/`sint64` (ZigZag) field. */
    fun signed(field: Int): Long? = varints[field]?.let(::unZigZag)
    fun message(field: Int): Proto? = bytes(field)?.let { runCatching { Proto(it) }.getOrNull() }
    fun messages(field: Int): List<Proto> = lengthDelimited[field]?.mapNotNull { runCatching { Proto(it) }.getOrNull() } ?: emptyList()

    companion object {
        fun parse(data: ByteArray): Proto? = runCatching { Proto(data) }.getOrNull()
    }
}

fun unZigZag(value: Long): Long = (value ushr 1) xor -(value and 1)

val ByteArray.hex: String get() = joinToString("") { "%02x".format(it.toInt() and 0xff) }

fun hexBytes(hex: String): ByteArray? {
    if (hex.length % 2 != 0) return null
    return runCatching { ByteArray(hex.length / 2) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() } }.getOrNull()
}
