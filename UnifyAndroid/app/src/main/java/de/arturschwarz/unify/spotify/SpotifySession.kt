package de.arturschwarz.unify.spotify

import android.content.res.Resources
import android.os.Build
import de.arturschwarz.unify.core.Http
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.Proto
import de.arturschwarz.unify.core.Vault
import de.arturschwarz.unify.core.appendingQuery
import de.arturschwarz.unify.core.await
import de.arturschwarz.unify.core.hex
import de.arturschwarz.unify.core.hexBytes
import de.arturschwarz.unify.core.json
import de.arturschwarz.unify.core.proto
import de.arturschwarz.unify.core.queryValue
import de.arturschwarz.unify.core.str
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.security.MessageDigest
import java.util.Base64
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean

/** The proof-of-work ClientToken and Login5 ask for. */
object Hashcash {
    fun seed(context: ByteArray): Long {
        val digest = MessageDigest.getInstance("SHA-1").digest(context)
        return (12 until 20).fold(0L) { value, index -> value shl 8 or (digest[index].toLong() and 0xff) }
    }

    fun isSolution(prefix: ByteArray, suffix: ByteArray, bits: Int): Boolean {
        val digest = MessageDigest.getInstance("SHA-1").digest(prefix + suffix)
        val last = (12 until 20).fold(0L) { value, index -> value shl 8 or (digest[index].toLong() and 0xff) }
        return java.lang.Long.numberOfTrailingZeros(last) >= bits
    }

    /** Searches disjoint counter ranges on several cores; gives up after 30 s (a local bound only). */
    suspend fun solve(context: ByteArray, prefix: ByteArray, bits: Int): ByteArray = withContext(Dispatchers.Default) {
        if (bits !in 0..64 || prefix.size !in 1..256) throw SpotifyFailure("Invalid Hashcash challenge.")
        val seed = seed(context)
        val workers = Runtime.getRuntime().availableProcessors().coerceIn(1, 4)
        val deadline = System.currentTimeMillis() + 30_000
        val stop = AtomicBoolean(false)
        val found = coroutineScope {
            (0 until workers).map { worker ->
                async { search(seed, prefix, bits, worker.toLong(), workers.toLong(), deadline, stop) }
            }.awaitAll().firstOrNull { it != null }
        }
        found ?: throw SpotifyFailure("Solving the Spotify challenge is taking too long. Try signing in again.")
    }

    private suspend fun search(seed: Long, prefix: ByteArray, bits: Int, start: Long, step: Long, deadline: Long,
                               stop: AtomicBoolean): ByteArray? = coroutineScope {
        val digest = MessageDigest.getInstance("SHA-1")
        val input = prefix + ByteArray(16)
        val offset = prefix.size
        var counter = start
        var iterations = 0
        while (true) {
            if (iterations and 1023 == 0) {
                if (stop.get() || !isActive || System.currentTimeMillis() > deadline) return@coroutineScope null
            }
            iterations++
            val first = seed + counter
            for (index in 0 until 8) {
                input[offset + index] = (first ushr (56 - 8 * index)).toByte()
                input[offset + 8 + index] = (counter ushr (56 - 8 * index)).toByte()
            }
            val hash = digest.digest(input)
            var last = 0L
            for (index in 12 until 20) last = last shl 8 or (hash[index].toLong() and 0xff)
            if (java.lang.Long.numberOfTrailingZeros(last) >= bits) {
                stop.set(true)
                return@coroutineScope input.copyOfRange(offset, input.size)
            }
            counter += step
        }
        @Suppress("UNREACHABLE_CODE")
        null
    }
}

/** The client constants of the analysed Spotify Android package (9.2.0.26). They identify that client in its own protocol. */
object SpotifyAndroid {
    const val CLIENT_ID = "9a8d2f0ce77a4e248bb71fefcb557637"
    const val VERSION = "9.2.0.26"
    val apiLevel: Int get() = Build.VERSION.SDK_INT

    val userAgent: String get() = "Spotify/$VERSION Android/$apiLevel (${Build.MODEL})"

    /** `NativeAndroidData` of the ClientToken request, filled with what this phone says about itself. */
    fun deviceData(): ByteArray {
        val metrics = Resources.getSystem().displayMetrics
        val width = metrics.widthPixels
        val height = metrics.heightPixels
        val density = metrics.densityDpi
        return proto {
            message(1) {
                int(1, width)
                int(2, height)
                int(3, (minOf(width, height) / metrics.density).toInt())
                int(4, density)
                int(5, density)
            }
            string(2, Build.VERSION.RELEASE)
            int(3, apiLevel)
            string(4, Build.DEVICE)
            string(5, Build.MODEL)
            string(6, Build.MANUFACTURER)
            string(7, Build.BRAND)
            int(8, 16)
        }
    }
}

class SpotifyFailure(
    message: String,
    val status: Int? = null,
    val kind: Kind = Kind.general,
) : Exception(message) {
    enum class Kind { general, authRequired, protocolRefused, rateLimited }

    companion object {
        fun auth(message: String = "Sign in to your Spotify account again.") = SpotifyFailure(message, 401, Kind.authRequired)
    }
}

/** Spotify's Google sign-in: Google's authorization page for Spotify's own Google client, and the redirect it sends back. */
object SpotifyGoogle {
    const val REDIRECT_URI = "https://accounts.spotify.com/login/google/redirect"
    private const val CLIENT = "1046568431490-ij1gi5shcp2gtorls09frkc56d4mjbe2.apps.googleusercontent.com"

    /** Google's authorization page, asking for a code and an ID token at once: Spotify signs in with either. */
    fun authorizationURL(state: String, nonce: String): String =
        "https://accounts.google.com/o/oauth2/v2/auth".appendingQuery(listOf(
            "response_type" to "code id_token", "client_id" to CLIENT, "scope" to "openid email profile",
            "redirect_uri" to REDIRECT_URI, "state" to state, "nonce" to nonce, "prompt" to "select_account",
        ))

    data class Redirect(val code: String? = null, val idToken: String? = null, val error: String? = null)

    /** The code and ID token Google returns to Spotify's page, or the error. Null for any other address. */
    fun redirect(url: String): Redirect? {
        val parsed = runCatching { java.net.URI(url) }.getOrNull() ?: return null
        if (parsed.scheme != "https" || parsed.host != "accounts.spotify.com" ||
            parsed.path?.trim('/') != "login/google/redirect") return null
        val fragment = parsed.rawFragment?.let { "https://x/?$it" }
        fun value(name: String): String? = (fragment?.queryValue(name) ?: url.substringBefore("#").queryValue(name))?.ifEmpty { null }
        val code = value("code")
        val idToken = value("id_token")
        if (code != null || idToken != null) return Redirect(code, idToken)
        return Redirect(error = value("error") ?: "no_code")
    }
}

/** `LoginRequest` field of `GoogleSignInCredential`. */
const val GOOGLE_SIGN_IN = 108

data class StoredCredential(val username: String, val bytes: ByteArray)

/**
 * The Spotify account: a ClientToken for this installation, then Login5 for the user. Only the stored
 * credential is kept (in the vault); access tokens are renewed from it when a request needs one.
 */
object SpotifySession {
    data class Headers(val client: String, val user: String)

    private class ClientGrant(val token: String, val validUntil: Long, val domains: Set<String>) {
        fun token(host: String): String {
            if (domains.isNotEmpty() && domains.none { host == it || host.endsWith(".$it") }) {
                throw SpotifyFailure("The client token does not cover the $host service.")
            }
            return token
        }
    }

    private class UserGrant(val access: String, val validUntil: Long, val credential: StoredCredential?)

    private const val VAULT_ACCOUNT = "spotify.login5"

    val deviceID: String by lazy {
        Prefs.string("spotify.deviceID") ?: UUID.randomUUID().toString().lowercase().also { Prefs.setString("spotify.deviceID", it) }
    }

    private val clientLock = Mutex()
    private val userLock = Mutex()
    @Volatile private var clientGrant: ClientGrant? = null
    @Volatile private var userGrant: UserGrant? = null
    @Volatile private var stored: StoredCredential? = null
    @Volatile private var loaded = false

    private fun loadStored() {
        if (loaded) return
        loaded = true
        val saved = Vault.loadJSON(VAULT_ACCOUNT) ?: return
        val username = saved.str("username") ?: return
        val bytes = saved.str("credential")?.let { runCatching { Base64.getDecoder().decode(it) }.getOrNull() } ?: return
        stored = StoredCredential(username, bytes)
    }

    val username: String?
        get() {
            loadStored()
            return stored?.username ?: userGrant?.credential?.username
        }

    fun requireUsername(): String = username ?: throw SpotifyFailure.auth("Sign in to your Spotify account first.")

    // Sign-in

    /** Login5 v4 with an email address (field 111): Spotify mails a code, asked for through [code]. */
    suspend fun signIn(email: String, code: suspend (Int) -> String) {
        val client = clientToken().token("login5.spotify.com")
        val credential = proto { string(1, email) }
        val grant = exchange(client, 111, credential, 4, UUID.randomUUID().toString().lowercase(), code)
        save(grant, null)
    }

    /** Password sign-in: `NativePassword` as field 101 of a v4 request, v3 only if v4 is refused as a protocol. */
    suspend fun signIn(username: String, password: String, code: suspend (Int) -> String) {
        val client = clientToken().token("login5.spotify.com")
        val credential = proto {
            string(1, username)
            string(2, password)
        }
        val grant = try {
            exchange(client, 101, credential, 4, UUID.randomUUID().toString().lowercase(), code)
        } catch (failure: SpotifyFailure) {
            if (failure.kind != SpotifyFailure.Kind.protocolRefused) throw failure
            exchange(client, 101, credential, 3, null, code)
        }
        save(grant, null)
    }

    /**
     * Sign-in with Google: `GoogleSignInCredential` as field 108. The ID token is tried first (v4 field 3),
     * then the auth code with its redirect (fields 1 and 2); v3 for the code if v4 is refused as a protocol.
     */
    suspend fun signInGoogle(authCode: String?, idToken: String?, redirectURI: String) {
        val client = clientToken().token("login5.spotify.com")
        val attempts = mutableListOf<Pair<String, ByteArray>>()
        if (!idToken.isNullOrEmpty()) attempts.add("id_token" to proto { string(3, idToken) })
        if (!authCode.isNullOrEmpty()) attempts.add("auth_code" to proto { string(1, authCode); string(2, redirectURI) })
        if (attempts.isEmpty()) throw SpotifyFailure("Google did not return a sign-in.")
        val noCode: suspend (Int) -> String = { throw SpotifyFailure("Spotify asked for a check Unify cannot show for a Google sign-in.") }
        var refused: Exception? = null
        for ((kind, credential) in attempts) {
            try {
                val grant = exchange(client, GOOGLE_SIGN_IN, credential, 4, UUID.randomUUID().toString().lowercase(), noCode)
                save(grant, null)
                return
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: SpotifyFailure) {
                refused = failure
                if (failure.kind == SpotifyFailure.Kind.protocolRefused && kind == "auth_code") {
                    val grant = exchange(client, GOOGLE_SIGN_IN, credential, 3, null, noCode)
                    save(grant, null)
                    return
                }
            } catch (error: Exception) {
                refused = error
            }
        }
        throw refused ?: SpotifyFailure("Spotify did not accept this Google account. It must be linked to a Spotify account.")
    }

    fun signOut() {
        stored = null
        userGrant = null
        loaded = true
        Vault.delete(VAULT_ACCOUNT)
    }

    // Requests

    /** The two tokens a spclient request carries. A token the server just refused ([rejected]) is renewed. */
    suspend fun headers(host: String, rejected: Headers? = null): Headers = userLock.withLock {
        loadStored()
        if (rejected != null && userGrant?.access == rejected.user) userGrant = null
        val client = clientToken().token(host)
        userGrant?.let { if (it.validUntil > System.currentTimeMillis()) return@withLock Headers(client, it.access) }
        val credential = stored ?: throw SpotifyFailure.auth()
        val login = clientToken().token("login5.spotify.com")
        val grant = exchange(login, 100, proto {
            string(1, credential.username)
            bytes(2, credential.bytes)
        }, 3, null) { throw SpotifyFailure.auth("Spotify requires signing in again.") }
        save(grant, credential)
        Headers(client, grant.access)
    }

    private fun save(grant: UserGrant, previous: StoredCredential?) {
        grant.credential?.let {
            Vault.saveJSON(json("username" to it.username, "credential" to Base64.getEncoder().encodeToString(it.bytes)), VAULT_ACCOUNT)
        }
        stored = grant.credential ?: previous
        loaded = true
        userGrant = grant
    }

    // ClientToken

    /** The domains the installation's client token covers; obtains one if needed. No account is involved. */
    suspend fun clientTokenDomains(): Set<String> = clientToken().domains

    private suspend fun clientToken(): ClientGrant = clientLock.withLock {
        clientGrant?.let { if (it.validUntil > System.currentTimeMillis()) return@withLock it }
        acquireClientToken().also { clientGrant = it }
    }

    private suspend fun acquireClientToken(): ClientGrant {
        val platform = SpotifyAndroid.deviceData()
        var request = proto {
            int(1, 1)
            message(2) {
                string(1, SpotifyAndroid.VERSION)
                string(2, SpotifyAndroid.CLIENT_ID)
                message(3) {
                    message(1) { bytes(1, platform) }
                    string(2, deviceID)
                }
            }
        }
        repeat(3) {
            val response = post("https://clienttoken.spotify.com/v1/clienttoken", request, "ClientToken")
            response.message(2)?.let { granted ->
                val token = granted.text(1)
                if (token == null || !isToken(token)) throw SpotifyFailure("The server returned an invalid token.")
                val expires = granted.number(2) ?: 0
                val refresh = granted.number(3)?.takeIf { it > 0 } ?: expires
                val domains = granted.messages(4).mapNotNull { it.text(1) }.map { it.trim('.').lowercase() }.filter { it.isNotEmpty() }.toSet()
                return ClientGrant(token, deadline(minOf(expires, refresh)), domains)
            }
            val challenges = response.message(3) ?: throw SpotifyFailure("ClientToken: unknown response.")
            val state = challenges.text(1)?.takeIf { it.isNotEmpty() } ?: throw SpotifyFailure("ClientToken: missing challenge state.")
            val answers = mutableListOf<ByteArray>()
            for (challenge in challenges.messages(2)) {
                val hashcash = challenge.message(4)
                if (challenge.number(1) != 3L || hashcash == null) {
                    throw SpotifyFailure("ClientToken: unsupported challenge ${challenge.number(1) ?: -1}.")
                }
                val prefix = hashcash.text(2)?.let(::hexBytes) ?: throw SpotifyFailure("Invalid Hashcash prefix.")
                val suffix = Hashcash.solve(ByteArray(0), prefix, (hashcash.number(1) ?: 0).toInt())
                answers.add(proto {
                    int(1, 3)
                    message(4) { string(1, suffix.hex.uppercase()) }
                })
            }
            if (answers.isEmpty()) throw SpotifyFailure("ClientToken: empty challenge.")
            request = proto {
                int(1, 2)
                message(3) {
                    string(1, state)
                    for (answer in answers) bytes(2, answer)
                }
            }
        }
        throw SpotifyFailure("ClientToken: the server keeps renewing the challenge.")
    }

    // Login5

    private suspend fun exchange(clientToken: String, method: Int, credential: ByteArray, version: Int, flowID: String?,
                                 requestCode: suspend (Int) -> String): UserGrant {
        var context: ByteArray? = null
        var solutions = listOf<ByteArray>()
        var codeSubmitted = false
        repeat(4) {
            val body = proto {
                message(1) {
                    string(1, SpotifyAndroid.CLIENT_ID)
                    string(2, deviceID)
                }
                context?.let { bytes(2, it) }
                if (solutions.isNotEmpty()) message(3) { solutions.forEach { bytes(1, it) } }
                if (version == 4 && flowID != null) string(6, flowID)
                bytes(method, credential)
            }
            val response = try {
                post("https://login5.spotify.com/v$version/login", body, "Spotify sign-in", mapOf("client-token" to clientToken))
            } catch (failure: SpotifyFailure) {
                if (failure.status == 400) throw SpotifyFailure("Spotify rejected login protocol v$version.", 400, SpotifyFailure.Kind.protocolRefused)
                throw failure
            }
            response.message(1)?.let { return readGrant(it) }
            response.number(2)?.let { error ->
                throw when (error.toInt()) {
                    1 -> SpotifyFailure(when {
                        method == 111 && codeSubmitted -> "Spotify rejected the login code. Start signing in again."
                        method == 111 -> "Spotify rejected the email sign-in."
                        else -> "Spotify rejected the credentials."
                    }, 401)
                    3 -> SpotifyFailure("Spotify rejected login protocol v$version.", kind = SpotifyFailure.Kind.protocolRefused)
                    5 -> SpotifyFailure("Spotify does not know this account.", 401)
                    6, 8 -> SpotifyFailure("Spotify asks to try again later.", 429, SpotifyFailure.Kind.rateLimited)
                    else -> SpotifyFailure("Spotify sign-in rejected (code $error).")
                }
            }
            val challengeContext = response.bytes(5) ?: throw SpotifyFailure("Missing Login5 context.")
            val challenges = response.message(3)?.messages(1) ?: emptyList()
            if (challenges.size !in 1..4) throw SpotifyFailure("Unexpected Login5 challenge.")
            context = challengeContext
            val next = mutableListOf<ByteArray>()
            for (challenge in challenges) {
                val hashcash = challenge.message(1)
                val code = challenge.message(2)
                if (hashcash != null) {
                    val prefix = hashcash.bytes(1) ?: throw SpotifyFailure("Invalid Hashcash challenge.")
                    val started = System.nanoTime()
                    val suffix = Hashcash.solve(challengeContext, prefix, (hashcash.number(2) ?: 0).toInt())
                    val elapsed = System.nanoTime() - started
                    next.add(proto {
                        message(1) {
                            bytes(1, suffix)
                            message(2) {
                                int(1, elapsed / 1_000_000_000)
                                int(2, elapsed % 1_000_000_000)
                            }
                        }
                    })
                } else if (code != null) {
                    val length = code.number(2)?.toInt()?.takeIf { it in 1..12 } ?: 6
                    val value = requestCode(length)
                    codeSubmitted = true
                    next.add(proto { message(2) { string(1, value) } })
                } else {
                    throw SpotifyFailure(if (method == 101)
                        "Spotify asks for a check Unify cannot show. Sign in with a code sent by email instead."
                    else "Spotify asks for a sign-in check that is not implemented.")
                }
            }
            solutions = next
        }
        throw SpotifyFailure("Spotify keeps renewing the login challenge.")
    }

    private fun readGrant(ok: Proto): UserGrant {
        val access = ok.text(2)
        if (access == null || !isToken(access)) throw SpotifyFailure("Invalid Login5 token.")
        val expiry = ok.number(4)?.takeIf { it > 0 } ?: throw SpotifyFailure("Invalid Login5 token lifetime.")
        val name = ok.text(1)
        val bytes = ok.bytes(3)
        val credential = if (!name.isNullOrEmpty() && bytes != null && bytes.isNotEmpty()) StoredCredential(name, bytes) else null
        return UserGrant(access, deadline(expiry), credential)
    }

    private suspend fun post(url: String, body: ByteArray, operation: String, headers: Map<String, String> = emptyMap()): Proto {
        val all = mutableMapOf("Accept" to "application/x-protobuf", "Content-Type" to "application/x-protobuf")
        all.putAll(headers)
        val data = SpotifyHttp.send(Http.request(url, "POST", all, body), operation)
        return Proto.parse(data) ?: throw SpotifyFailure("$operation: unreadable answer.")
    }

    /** Renewed a little early: 10 % of the lifetime, at most 30 s. */
    private fun deadline(seconds: Long): Long {
        if (seconds <= 0) throw SpotifyFailure("Invalid token lifetime.")
        return System.currentTimeMillis() + ((seconds - minOf(30.0, seconds / 10.0)) * 1000).toLong()
    }

    private fun isToken(text: String): Boolean = text.isNotEmpty() && text.all { it.code in 0x21..0x7e }
}

/** Spotify's own transport rules: the Android user agent, `Retry-After` on 429 (once), statuses as [SpotifyFailure]. */
object SpotifyHttp {
    suspend fun send(request: Request, operation: String): ByteArray = withContext(Dispatchers.IO) { sendHere(request, operation) }

    private suspend fun sendHere(request: Request, operation: String): ByteArray {
        val prepared = request.newBuilder().header("User-Agent", SpotifyAndroid.userAgent).build()
        var limited = false
        while (true) {
            val response = try {
                Http.client.newCall(prepared).await()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: IOException) {
                throw SpotifyFailure("$operation: connection unavailable.")
            }
            response.use {
                if (it.code == 429) {
                    val wait = (it.header("Retry-After")?.toDoubleOrNull() ?: 5.0).coerceIn(1.0, 15.0)
                    if (limited) throw SpotifyFailure("$operation: Spotify is limiting requests. Try again in a minute.", 429, SpotifyFailure.Kind.rateLimited)
                    limited = true
                    delay((wait * 1000).toLong())
                    return@use
                }
                if (it.code !in 200..299) throw SpotifyFailure("$operation: HTTP response ${it.code}.", it.code)
                return try {
                    it.body?.bytes() ?: ByteArray(0)
                } catch (error: IOException) {
                    throw SpotifyFailure("$operation: connection unavailable.")
                }
            }
        }
    }

    /** A spclient request with the bearer and client token; a 401 renews the access token and retries once. */
    suspend fun authenticated(path: String, query: List<Pair<String, String>> = emptyList(), operation: String, body: ByteArray? = null,
                              contentType: String = "application/x-protobuf"): ByteArray {
        var url = "https://spclient.wg.spotify.com/$path"
        if (query.isNotEmpty()) url = url.appendingQuery(query)
        val host = "spclient.wg.spotify.com"
        suspend fun send(headers: SpotifySession.Headers): ByteArray {
            val builder = Request.Builder().url(url)
                .header("Authorization", "Bearer ${headers.user}")
                .header("client-token", headers.client)
                .header("Accept", contentType)
            if (body != null) {
                builder.post(body.toRequestBody(null)).header("Content-Type", contentType)
            } else {
                builder.header("x-accept-list-items", "audio-track")
            }
            return send(builder.build(), operation)
        }
        val headers = SpotifySession.headers(host)
        return try {
            send(headers)
        } catch (failure: SpotifyFailure) {
            if (failure.status != 401) throw failure
            send(SpotifySession.headers(host, headers))
        }
    }
}
