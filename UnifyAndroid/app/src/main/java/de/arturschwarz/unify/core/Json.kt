package de.arturschwarz.unify.core

import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener

/** Reading InnerTube's and the services' JSON as the Swift app does: absent, null and empty read alike. */
fun JSONObject.obj(key: String): JSONObject? = opt(key) as? JSONObject

fun JSONObject.arr(key: String): JSONArray? = opt(key) as? JSONArray

fun JSONObject.objects(key: String): List<JSONObject> = arr(key)?.objects() ?: emptyList()

fun JSONArray.objects(): List<JSONObject> = (0 until length()).mapNotNull { opt(it) as? JSONObject }

/** A non-empty string value; JSON `null`, numbers and empty strings read as null. */
fun JSONObject.str(key: String): String? = (opt(key) as? String)?.takeIf { it.isNotEmpty() }

fun JSONObject.int(key: String): Int? = when (val value = opt(key)) {
    is Number -> value.toInt()
    is String -> value.toIntOrNull()
    else -> null
}

fun JSONObject.long(key: String): Long? = when (val value = opt(key)) {
    is Number -> value.toLong()
    is String -> value.toLongOrNull()
    else -> null
}

fun JSONObject.bool(key: String): Boolean? = opt(key) as? Boolean

fun parseJSONObject(data: ByteArray): JSONObject = parseJSONObject(String(data, Charsets.UTF_8))

fun parseJSONObject(text: String): JSONObject {
    val value = runCatching { JSONTokener(text).nextValue() }.getOrNull()
    return value as? JSONObject ?: throw HttpFailure("The answer is not a JSON object.")
}

fun parseJSONArray(data: ByteArray): JSONArray? =
    runCatching { JSONTokener(String(data, Charsets.UTF_8)).nextValue() as? JSONArray }.getOrNull()

fun json(vararg pairs: Pair<String, Any?>): JSONObject {
    val result = JSONObject()
    for ((key, value) in pairs) result.put(key, wrap(value))
    return result
}

private fun wrap(value: Any?): Any? = when (value) {
    null -> JSONObject.NULL
    is Map<*, *> -> JSONObject().also { obj -> value.forEach { (k, v) -> obj.put(k.toString(), wrap(v)) } }
    is List<*> -> JSONArray().also { array -> value.forEach { array.put(wrap(it)) } }
    else -> value
}

fun JSONObject.bytes(): ByteArray = toString().toByteArray(Charsets.UTF_8)

/** Visits every object of a JSON tree, depth first. */
fun walkJSON(node: Any?, visit: (JSONObject) -> Unit) {
    when (node) {
        is JSONObject -> {
            visit(node)
            val keys = node.keys()
            while (keys.hasNext()) walkJSON(node.opt(keys.next()), visit)
        }
        is JSONArray -> for (index in 0 until node.length()) walkJSON(node.opt(index), visit)
    }
}

/** The first value [find] returns while walking the tree. */
fun <T> firstInJSON(node: Any?, find: (JSONObject) -> T?): T? {
    var found: T? = null
    fun walk(value: Any?) {
        if (found != null) return
        when (value) {
            is JSONObject -> {
                found = find(value)
                if (found != null) return
                val keys = value.keys()
                while (keys.hasNext() && found == null) walk(value.opt(keys.next()))
            }
            is JSONArray -> {
                var index = 0
                while (index < value.length() && found == null) walk(value.opt(index++))
            }
        }
    }
    walk(node)
    return found
}

/** The text of a `runs` or `simpleText` value. */
fun runsText(obj: JSONObject?): String? {
    obj ?: return null
    obj.str("simpleText")?.let { return it }
    val text = obj.objects("runs").mapNotNull { it.opt("text") as? String }.joinToString("")
    return text.ifEmpty { null }
}
