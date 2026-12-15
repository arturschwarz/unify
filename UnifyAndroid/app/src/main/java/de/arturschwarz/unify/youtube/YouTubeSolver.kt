package de.arturschwarz.unify.youtube

import com.dokar.quickjs.QuickJs
import de.arturschwarz.unify.core.Unify
import de.arturschwarz.unify.core.firstMatch
import de.arturschwarz.unify.core.objects
import de.arturschwarz.unify.core.parseJSONObject
import de.arturschwarz.unify.core.str
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.concurrent.Executors

/**
 * Unscrambles web stream addresses with yt-dlp's solver (`assets/solver`, Unlicense with meriyah (ISC)
 * and astring (MIT) inside): it parses YouTube's player script and runs the two functions that turn a
 * `signatureCipher` and the `n` parameter into usable ones. The player script runs in QuickJS, which
 * has no network or DOM access, on a thread of its own with room for the parser's deep recursion.
 */
object YouTubeSolver {
    data class Solutions(val n: Map<String, String> = emptyMap(), val signatures: Map<String, String> = emptyMap())

    private val thread = Executors.newSingleThreadExecutor { Thread(null, it, "unify-solver", 256L shl 20) }.asCoroutineDispatcher()
    private val lock = Mutex()
    private var engine: QuickJs? = null
    /** The latest player script in the solver's quicker, preprocessed form. */
    private var preprocessed: Pair<Int, String>? = null

    suspend fun solve(playerScript: String, n: List<String>, signatures: List<String>): Solutions = lock.withLock {
        withContext(thread) {
            val js = loaded()
            val input = JSONObject()
            val requests = JSONArray()
                .put(JSONObject().put("type", "n").put("challenges", JSONArray(n)))
                .put(JSONObject().put("type", "sig").put("challenges", JSONArray(signatures)))
            input.put("requests", requests)
            val known = preprocessed
            if (known != null && known.first == playerScript.hashCode()) {
                input.put("type", "preprocessed")
                input.put("preprocessed_player", known.second)
            } else {
                input.put("type", "player")
                input.put("player", playerScript)
                input.put("output_preprocessed", true)
            }
            val text = try {
                js.evaluate<String>("JSON.stringify(jsc($input))", "solve.js", false)
            } catch (error: Exception) {
                throw YouTubeFailure("The player script could not be solved: ${error.message}")
            }
            val result = runCatching { parseJSONObject(text) }.getOrNull()
                ?: throw YouTubeFailure("The player script could not be solved: no answer")
            if (result.str("type") != "result") {
                throw YouTubeFailure("The player script could not be solved: ${result.str("error") ?: "unknown"}")
            }
            result.str("preprocessed_player")?.let { preprocessed = playerScript.hashCode() to it }
            val responses = result.objects("responses")
            fun data(index: Int, wanted: List<String>): Map<String, String> {
                if (wanted.isEmpty()) return emptyMap()
                val response = responses.getOrNull(index)
                val values = response?.optJSONObject("data")
                val map = HashMap<String, String>()
                values?.keys()?.forEach { key -> (values.opt(key) as? String)?.let { map[key] = it } }
                if (values == null || wanted.any { map[it].isNullOrEmpty() }) {
                    throw YouTubeFailure("The stream address could not be unscrambled: ${response?.str("error") ?: "no answer"}")
                }
                return map
            }
            Solutions(data(0, n), data(1, signatures))
        }
    }

    private suspend fun loaded(): QuickJs {
        engine?.let { return it }
        val js = QuickJs.create(thread)
        js.maxStackSize = 192L shl 20
        for (name in listOf("yt.solver.lib.min", "yt.solver.core.min")) {
            val script = Unify.context.assets.open("solver/$name.js").use { it.readBytes().toString(Charsets.UTF_8) }
            try {
                js.evaluate<Any?>(script, "$name.js", false)
                // The core expects the library's parser and printer as globals.
                if (name == "yt.solver.lib.min") js.evaluate<Any?>("Object.assign(globalThis, lib); true", "lib.js", false)
            } catch (error: Exception) {
                js.close()
                throw YouTubeFailure("The solver did not load: ${error.message}")
            }
        }
        // The player's start-up code registers a clean-up on an object that, outside a browser, never got
        // the method; without this stand-in it stops there and nothing is solved.
        js.evaluate<Any?>("""
            Object.defineProperty(Object.prototype, 'addOnDisposeCallback',
                { value: function () {}, writable: true, enumerable: false, configurable: true }); true
        """.trimIndent(), "stub.js", false)
        engine = js
        return js
    }
}

/** A web format's address, scrambled or not, and what has to be solved before it can be used. */
data class ScrambledAddress(
    val base: String,
    /** The scrambled signature, and the query parameter its solution goes in. */
    val signature: String? = null,
    val signatureParameter: String = "sig",
    val n: String? = null,
) {
    /** The usable address, or null when a solution is missing. */
    fun solved(solutions: YouTubeSolver.Solutions): String? {
        var address = base
        if (n != null) {
            val solution = solutions.n[n] ?: return null
            val index = address.indexOf("n=$n")
            if (index < 0) return null
            address = address.substring(0, index) + "n=$solution" + address.substring(index + 2 + n.length)
        }
        if (signature != null) {
            val solution = solutions.signatures[signature] ?: return null
            val encoded = URLEncoder.encode(solution, "UTF-8").replace("+", "%20").replace("%7E", "~")
            address += (if (address.contains("?")) "&" else "?") + "$signatureParameter=$encoded"
        }
        return address
    }

    companion object {
        fun from(format: YouTubeFormat): ScrambledAddress? {
            val url = format.url
            val address = if (url != null) {
                ScrambledAddress(url)
            } else {
                val cipher = format.signatureCipher ?: return null
                val parts = HashMap<String, String>()
                for (part in cipher.split("&")) {
                    val pieces = part.split("=", limit = 2)
                    parts[pieces[0]] = if (pieces.size > 1) runCatching { URLDecoder.decode(pieces[1], "UTF-8") }.getOrDefault(pieces[1]) else ""
                }
                val base = parts["url"] ?: return null
                val signature = parts["s"]?.takeIf { it.isNotEmpty() } ?: return null
                ScrambledAddress(base, signature, parts["sp"] ?: "sig")
            }
            return address.copy(n = address.base.firstMatch("[?&]n=([^&]+)")?.get(1))
        }
    }
}
