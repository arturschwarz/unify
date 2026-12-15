// Follows Melo's `potoken` package (GPL-3.0): BotGuard proof-of-origin tokens, minted in a web page.
package de.arturschwarz.unify.youtube

import android.annotation.SuppressLint
import android.util.Base64
import android.util.Log
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebChromeClient
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import de.arturschwarz.unify.core.Http
import de.arturschwarz.unify.core.Unify
import de.arturschwarz.unify.core.firstMatch
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

class PoTokenFailure(message: String) : Exception(message)

/** The messages of YouTube's attestation service. */
object PoTokenMessages {
    data class Challenge(val interpreter: String, val program: String, val globalName: String)

    /** The `Create` answer: the challenge, either plain or scrambled (base64 of bytes less 97). */
    fun challenge(data: ByteArray): Challenge {
        val answer = array(data)
        val scrambled = answer.opt(1) as? String
        val fields: JSONArray = if (answer.length() > 1 && scrambled != null && bytes(scrambled) != null) {
            array(bytes(scrambled)!!.map { (it + 97).toByte() }.toByteArray())
        } else {
            answer.opt(0) as? JSONArray ?: JSONArray()
        }
        val program = fields.opt(4) as? String
        val globalName = fields.opt(5) as? String
        val interpreters = fields.opt(1) as? JSONArray
        val interpreter = interpreters?.let { list -> (0 until list.length()).firstNotNullOfOrNull { list.opt(it) as? String } }
        if (fields.length() <= 5 || program == null || globalName == null || interpreter == null) {
            throw PoTokenFailure("YouTube’s challenge could not be read.")
        }
        return Challenge(interpreter, program, globalName)
    }

    /** The `GenerateIT` answer: the integrity token and how many seconds it lasts. */
    fun integrity(data: ByteArray): Pair<ByteArray, Double> {
        val answer = array(data)
        val token = (answer.opt(0) as? String)?.let(::bytes)
        val lifetime = (answer.opt(1) as? Number)?.toDouble()
        if (answer.length() < 2 || token == null || lifetime == null) throw PoTokenFailure("YouTube gave no integrity token.")
        return token to lifetime
    }

    /** YouTube's base64: the URL alphabet, with `.` for padding. */
    fun bytes(base64: String): ByteArray? {
        val standard = base64.replace('-', '+').replace('_', '/').replace('.', '=')
        val padded = standard + "=".repeat((4 - standard.length % 4) % 4)
        return runCatching { Base64.decode(padded, Base64.DEFAULT) }.getOrNull()
    }

    /** A minted token as requests carry it. */
    fun token(bytes: ByteArray): String = Base64.encodeToString(bytes, Base64.NO_WRAP).replace('+', '-').replace('/', '_')

    private fun array(data: ByteArray): JSONArray =
        runCatching { JSONArray(String(data, Charsets.UTF_8)) }.getOrNull() ?: throw PoTokenFailure("YouTube’s attestation answer is not a list.")
}

/**
 * One loaded BotGuard: a hidden web page that has run YouTube's challenge, holds an integrity token
 * and mints tokens from it until that expires. Unify sends the two attestation requests itself.
 *
 * Anonymously the page is a blank one that can load nothing from the network. For the signed-in
 * account it is the real music.youtube.com with the account's cookies, in a web profile of its own:
 * YouTube's media servers did not accept tokens from the blank page for the account's web clients.
 * The page's own security policy, which forbids running BotGuard's interpreter, is left off its
 * document.
 */
@SuppressLint("SetJavaScriptEnabled")
class PoTokenPage private constructor(private val webView: WebView) {
    var expires = 0L
        private set
    val expired: Boolean get() = System.currentTimeMillis() >= expires

    private val calls = ConcurrentHashMap<Int, CompletableDeferred<String?>>()
    private val counter = AtomicInteger(0)

    private inner class Bridge {
        @JavascriptInterface
        fun done(id: Int, result: String?) {
            calls.remove(id)?.complete(result)
        }

        @JavascriptInterface
        fun fail(id: Int, message: String?, stack: String?) {
            // Where in the page it broke, for the log: the message alone rarely says.
            Log.i(TAG, "token page: call $id failed: $message\n${stack.orEmpty().take(1500)}")
            calls.remove(id)?.completeExceptionally(PoTokenFailure(message ?: "The token page failed."))
        }
    }

    /** Runs [body] as an async function in the page with [arguments] as its variables, giving up after 20 seconds; [step] names it in the log. */
    private suspend fun call(step: String, body: String, arguments: JSONObject = JSONObject()): String? {
        val id = counter.incrementAndGet()
        val started = System.currentTimeMillis()
        val result = CompletableDeferred<String?>()
        calls[id] = result
        val script = script(id, body, arguments)
        withContext(Dispatchers.Main) { webView.evaluateJavascript(script, null) }
        return try {
            withTimeout(20_000) { result.await() }.also { Log.i(TAG, "token page: $step took ${System.currentTimeMillis() - started} ms") }
        } catch (timeout: kotlinx.coroutines.TimeoutCancellationException) {
            calls.remove(id)
            Log.i(TAG, "token page: $step (call $id) did not answer in 20 s")
            throw PoTokenFailure("The token page did not answer.")
        }
    }

    private suspend fun evaluate(script: String): String? = withContext(Dispatchers.Main) {
        val result = CompletableDeferred<String?>()
        webView.evaluateJavascript(script) { result.complete(it) }
        result
    }.await()

    /** Runs YouTube's challenge and keeps the integrity token, which tokens are minted from. */
    private suspend fun attest(service: Service) {
        val challenge = PoTokenMessages.challenge(service("Create", listOf(REQUEST_KEY)))
        Log.i(TAG, "token page: challenge for ${challenge.globalName}, interpreter ${challenge.interpreter.length} characters")
        val response = call("BotGuard challenge", """
            const result = await runBotGuard({
                interpreterJavascript: { privateDoNotAccessOrElseSafeScriptWrappedValue: interpreter },
                program: program, globalName: globalName });
            window.webPoSignalOutput = result.webPoSignalOutput;
            return result.botguardResponse;
        """.trimIndent(), JSONObject().put("interpreter", challenge.interpreter).put("program", challenge.program).put("globalName", challenge.globalName))
        val botguard = response?.let { runCatching { JSONArray("[$it]").opt(0) as? String }.getOrNull() }
            ?: throw PoTokenFailure("BotGuard gave no answer.")
        val (token, lifetime) = PoTokenMessages.integrity(service("GenerateIT", listOf(REQUEST_KEY, botguard)))
        val numbers = JSONArray()
        token.forEach { numbers.put(it.toInt() and 0xff) }
        call("token minter", "await createPoTokenMinter(window.webPoSignalOutput, new Uint8Array(token)); return true;", JSONObject().put("token", numbers))
        // Ten minutes of margin.
        expires = System.currentTimeMillis() + ((lifetime - 600) * 1000).toLong()
    }

    /** A token bound to [identifier]: a video id or a visitor identity. */
    suspend fun mint(identifier: String): String {
        val numbers = JSONArray()
        identifier.toByteArray().forEach { numbers.put(it.toInt() and 0xff) }
        val result = call("mint", "return Array.from(await obtainPoToken(new Uint8Array(identifier)));", JSONObject().put("identifier", numbers))
        val array = result?.let { runCatching { JSONArray(it) }.getOrNull() }
        if (array == null || array.length() == 0) throw PoTokenFailure("No token was minted.")
        return PoTokenMessages.token(ByteArray(array.length()) { array.getInt(it).toByte() })
    }

    fun destroy() {
        webView.post { webView.destroy() }
    }

    /** Waits for music.youtube.com itself to have loaded, not a consent or sign-in page. */
    private suspend fun waitForSite() {
        repeat(150) {
            val state = evaluate("document.readyState + ' ' + location.host")
            if (state == "\"complete music.youtube.com\"") return
            delay(200)
        }
        throw PoTokenFailure("YouTube Music did not load for the token page.")
    }

    private suspend fun waitForScript() {
        repeat(200) {
            if (evaluate("typeof runBotGuard") == "\"function\"") return
            delay(50)
        }
        throw PoTokenFailure("The token page did not load.")
    }

    /** Sends one attestation request (`Create` or `GenerateIT`) with its body. */
    fun interface Service {
        suspend operator fun invoke(endpoint: String, body: List<String>): ByteArray
    }

    companion object {
        private const val TAG = "UnifyPlayback"
        private const val REQUEST_KEY = "O43z0dpjhgX20SCx4KAo"
        private const val ATTESTATION_KEY = "AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw"
        private const val PROFILE = "unify.potoken"

        /**
         * The page script for call [id]: [body] as an async function with [arguments] as its constants,
         * reporting back through the bridge. The arguments go in as one JSON object literal, so strings are
         * quoted: written raw, the BotGuard interpreter (which starts with a comment) and its global name
         * became code, and no token could be made.
         */
        fun script(id: Int, body: String, arguments: JSONObject): String {
            val names = arguments.keys().asSequence().toList()
            val declarations = if (names.isEmpty()) "" else "const { ${names.joinToString(", ")} } = $arguments;"
            return """
                (async function() {
                    $declarations
                    $body
                })().then(function(r) { UnifyBridge.done($id, JSON.stringify(r === undefined ? null : r)); },
                          function(e) { UnifyBridge.fail($id, String((e && e.message) || e), String((e && e.stack) || '')); });
                true;
            """.trimIndent()
        }

        /** The page's own browser identity: desktop Chrome at the version of this phone's web view. */
        val userAgent: String by lazy {
            val engine = runCatching { WebSettings.getDefaultUserAgent(Unify.context) }.getOrNull()?.firstMatch("Chrome/([\\d.]+)")?.get(1) ?: "131.0.0.0"
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/$engine Safari/537.36"
        }

        /** The attestation service, asked with the page's own user agent. */
        val youtube = Service { endpoint, body ->
            val request = Http.request("https://www.youtube.com/api/jnn/v1/$endpoint", "POST", mapOf(
                "User-Agent" to userAgent, "Accept" to "application/json", "Content-Type" to "application/json+protobuf",
                "x-goog-api-key" to ATTESTATION_KEY, "x-user-agent" to "grpc-web-javascript/0.1",
            ), JSONArray(body).toString().toByteArray())
            Http.data(request, "YouTube attestation").first
        }

        private val html: String by lazy { Unify.context.assets.open("potoken.html").use { it.readBytes().toString(Charsets.UTF_8) } }

        /** A page for [cookie]'s account (the real music.youtube.com), or the blank anonymous page without one. */
        suspend fun load(cookie: String?): PoTokenPage = if (cookie != null) loadSignedIn(cookie) else loadBlank()

        private suspend fun makeView(): Pair<WebView, PoTokenPage> = withContext(Dispatchers.Main) {
            val view = WebView(Unify.context)
            view.settings.javaScriptEnabled = true
            view.settings.domStorageEnabled = true
            view.settings.mediaPlaybackRequiresUserGesture = true
            view.settings.userAgentString = userAgent
            val page = PoTokenPage(view)
            view.addJavascriptInterface(page.Bridge(), "UnifyBridge")
            // The page's own script errors, for the log: the signed-in page runs all of YouTube Music.
            view.webChromeClient = object : WebChromeClient() {
                override fun onConsoleMessage(message: ConsoleMessage): Boolean {
                    if (message.messageLevel() == ConsoleMessage.MessageLevel.ERROR) {
                        Log.i(TAG, "token page console: ${message.message().take(500)} (${message.sourceId().substringBefore('?').takeLast(80)}:${message.lineNumber()})")
                    }
                    return true
                }
            }
            view to page
        }

        private suspend fun loadBlank(): PoTokenPage {
            val (view, page) = makeView()
            withContext(Dispatchers.Main) {
                // The page can load nothing from the network.
                view.webViewClient = object : WebViewClient() {
                    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse =
                        WebResourceResponse("text/plain", "utf-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(ByteArray(0)))
                }
                view.loadDataWithBaseURL("https://www.youtube.com", html, "text/html", "utf-8", null)
            }
            try {
                page.waitForScript()
                page.attest(youtube)
            } catch (error: Exception) {
                page.destroy()
                throw error
            }
            return page
        }

        /** The real music.youtube.com, signed in with [cookie], in a web profile of its own. */
        private suspend fun loadSignedIn(cookie: String): PoTokenPage {
            val (view, page) = makeView()
            withContext(Dispatchers.Main) {
                val cookies = if (WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
                    WebViewCompat.setProfile(view, PROFILE)
                    ProfileStore.getInstance().getOrCreateProfile(PROFILE).cookieManager
                } else {
                    CookieManager.getInstance()
                }
                cookies.removeAllCookies(null)
                for ((name, value) in pageCookies(cookie)) {
                    cookies.setCookie("https://music.youtube.com", "$name=$value; Domain=.youtube.com; Path=/; Secure")
                }
                cookies.flush()
                view.webViewClient = object : WebViewClient() {
                    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                        if (!request.isForMainFrame || request.url.host != "music.youtube.com") return null
                        return document(request.url.toString(), cookie)
                    }
                }
                view.loadUrl("https://music.youtube.com/")
            }
            try {
                val started = System.currentTimeMillis()
                page.waitForSite()
                Log.i(TAG, "token page: YouTube Music loaded in ${System.currentTimeMillis() - started} ms")
                val helpers = html.substringAfter("<script>").substringBefore("</script>")
                page.evaluate("$helpers\nwindow.runBotGuard = runBotGuard; window.createPoTokenMinter = createPoTokenMinter; window.obtainPoToken = obtainPoToken; true;")
                page.attest(youtube)
                Log.i(TAG, "token page: signed-in YouTube Music ready")
            } catch (error: Exception) {
                page.destroy()
                throw error
            }
            return page
        }

        /** The music.youtube.com document, read with the account's cookie, without its security policy. */
        private fun document(url: String, cookie: String): WebResourceResponse? = runCatching {
            runBlocking {
                val request = Http.request(url, headers = mapOf("User-Agent" to userAgent, "Cookie" to cookie,
                    "Accept" to "text/html", "Accept-Language" to "${YouTubeMusic.language}-${YouTubeMusic.region}"))
                val (status, data, response) = Http.raw(request, "YouTube Music page")
                val headers = response.headers.toMultimap().filterKeys { key ->
                    !key.equals("content-security-policy", true) && !key.equals("content-security-policy-report-only", true) &&
                        !key.equals("set-cookie", true) && !key.equals("content-length", true) && !key.equals("content-encoding", true)
                }.mapValues { it.value.joinToString(", ") }
                val text = data.toString(Charsets.UTF_8).replace(Regex("<meta[^>]+Content-Security-Policy[^>]*>", RegexOption.IGNORE_CASE), "")
                WebResourceResponse("text/html", "utf-8", status, response.message.ifEmpty { "OK" }, headers,
                    ByteArrayInputStream(text.toByteArray()))
            }
        }.getOrNull()

        /** The cookies of a `Cookie` header, with the EU consent answered if it is not: otherwise the page would be the consent form. */
        fun pageCookies(header: String): List<Pair<String, String>> {
            val pairs = header.split(";").mapNotNull { part ->
                val pieces = part.split("=", limit = 2).map { it.trim() }
                if (pieces.size == 2 && pieces[0].isNotEmpty()) pieces[0] to pieces[1] else null
            }.toMutableList()
            if (pairs.none { it.first == "SOCS" || it.first == "CONSENT" }) pairs.add("SOCS" to "CAI")
            return pairs
        }
    }
}

/** Keeps one loaded page per visitor identity: the identity's token is minted once, each video's from the same page. */
object PoTokens {
    data class Pair(
        /** Bound to the video: goes on the stream address. */
        val video: String,
        /** Bound to the visitor identity: goes in the web client's player request. */
        val session: String,
    )

    private class Current(val visitor: String, val signedIn: Boolean, val loading: Deferred<kotlin.Pair<PoTokenPage, String>>)

    private val lock = Mutex()
    private var current: Current? = null
    private val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + Dispatchers.IO)

    /** Tokens for [videoID] and [visitor]; with the account's [cookie], minted on the signed-in page. */
    suspend fun pair(videoID: String, visitor: String, cookie: String? = null): Pair = try {
        mintPair(videoID, visitor, cookie)
    } catch (failure: PoTokenFailure) {
        throw failure
    } catch (cancelled: kotlinx.coroutines.CancellationException) {
        throw cancelled
    } catch (error: Exception) {
        // Whatever stops the tokens is a PoTokenFailure, so a reason can say that no token could be made.
        throw PoTokenFailure(error.message ?: "No token could be made.")
    }

    private suspend fun mintPair(videoID: String, visitor: String, cookie: String?): Pair {
        val (page, session, fresh) = ready(visitor, cookie)
        return try {
            Pair(page.mint(videoID), session)
        } catch (error: Exception) {
            if (fresh) throw error
            // An old page may have died: one more try on a new one.
            lock.withLock { current = null }
            val (again, newSession, _) = ready(visitor, cookie)
            Pair(again.mint(videoID), newSession)
        }
    }

    private suspend fun ready(visitor: String, cookie: String?): Triple<PoTokenPage, String, Boolean> {
        val signedIn = cookie != null
        val existing = lock.withLock { current }
        if (existing != null && existing.visitor == visitor && existing.signedIn == signedIn) {
            val loaded = runCatching { existing.loading.await() }.getOrNull()
            if (loaded != null && !loaded.first.expired) return Triple(loaded.first, loaded.second, false)
        }
        val loading = lock.withLock {
            current?.takeIf { it.visitor == visitor && it.signedIn == signedIn && it !== existing }?.loading
                ?: scope.async {
                    val page = PoTokenPage.load(cookie)
                    page to page.mint(visitor)
                }.also { current = Current(visitor, signedIn, it) }
        }
        val (page, session) = loading.await()
        return Triple(page, session, true)
    }
}
