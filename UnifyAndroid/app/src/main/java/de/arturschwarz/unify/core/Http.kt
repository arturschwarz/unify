package de.arturschwarz.unify.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.cancellation.CancellationException
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

open class HttpFailure(message: String, val status: Int? = null) : Exception(message)

/**
 * Plain HTTP over a client that keeps no cookies of its own: each service sends exactly the cookies
 * and tokens it is given, nothing a previous answer left behind.
 */
object Http {
    val client: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .writeTimeout(20, TimeUnit.SECONDS)
        .callTimeout(60, TimeUnit.SECONDS)
        .followRedirects(false)
        .followSslRedirects(false)
        // Plain HTTP is only for the Sonos server at home, which has a client of its own (see the network security configuration).
        .addInterceptor { chain -> if (chain.request().isHttps) chain.proceed(chain.request()) else throw IOException("Not over HTTPS.") }
        .addInterceptor(Redirects)
        .build()

    /** For many small reads that are all needed at once, and for media, which may take longer. */
    val media: OkHttpClient = client.newBuilder()
        .callTimeout(0, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .build()

    /** Sends [request]; any status outside 200–299 throws with the status attached. Bodies are read off the main thread. */
    suspend fun data(request: Request, operation: String): Pair<ByteArray, Response> = withContext(Dispatchers.IO) {
        val response = try {
            client.newCall(request).await()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: IOException) {
            throw HttpFailure("$operation: connection unavailable.")
        }
        response.use {
            if (it.code !in 200..299) throw HttpFailure("$operation: HTTP response ${it.code}.", it.code)
            val body = try {
                it.body?.bytes() ?: ByteArray(0)
            } catch (error: IOException) {
                throw HttpFailure("$operation: connection unavailable.")
            }
            body to it
        }
    }

    /** Sends [request] and gives the status and body whatever the status, for callers that decide. */
    suspend fun raw(request: Request, operation: String): Triple<Int, ByteArray, Response> = withContext(Dispatchers.IO) {
        val response = try {
            client.newCall(request).await()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: IOException) {
            throw HttpFailure("$operation: connection unavailable.")
        }
        response.use {
            val body = try {
                it.body?.bytes() ?: ByteArray(0)
            } catch (error: IOException) {
                throw HttpFailure("$operation: connection unavailable.")
            }
            Triple(it.code, body, it)
        }
    }

    fun request(url: String, method: String = "GET", headers: Map<String, String> = emptyMap(), body: ByteArray? = null,
                contentType: String? = null): Request {
        val builder = Request.Builder().url(url)
        for ((name, value) in headers) builder.header(name, value)
        val type = (contentType ?: headers.entries.firstOrNull { it.key.equals("Content-Type", true) }?.value)?.toMediaType()
        val resolvedMethod = if (body == null) method else if (method == "GET") "POST" else method
        when {
            body != null -> builder.method(resolvedMethod, body.toRequestBody(type))
            method == "PUT" || method == "POST" -> builder.method(method, ByteArray(0).toRequestBody(type))
            else -> builder.method(method, null)
        }
        return builder.build()
    }
}

/**
 * Credentials go where they were meant for: redirects are only followed to the same host, or from one
 * of YouTube's media servers to another, which hand a stream on among themselves.
 */
private object Redirects : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        var request = chain.request()
        var response = chain.proceed(request)
        var hops = 0
        while (response.code in setOf(301, 302, 303, 307, 308) && hops < 5) {
            val location = response.header("Location") ?: return response
            val target = request.url.resolve(location) ?: return response
            val next = redirected(request, target) ?: return response
            response.close()
            request = next
            response = chain.proceed(request)
            hops++
        }
        return response
    }

    private fun redirected(original: Request, to: HttpUrl): Request? {
        if (original.url.host == to.host) {
            val method = if (original.method != "GET" && original.method != "HEAD") original.method else original.method
            return original.newBuilder().url(to).method(method, original.body).build()
        }
        if (!isMediaServer(original.url) || !isMediaServer(to)) return null
        // The same request (range, identity and cookie) at the new address.
        return original.newBuilder().url(to).build()
    }

    private fun isMediaServer(url: HttpUrl): Boolean = url.scheme == "https" && url.host.endsWith(".googlevideo.com")
}

suspend fun Call.await(): Response = suspendCancellableCoroutine { continuation ->
    enqueue(object : Callback {
        override fun onResponse(call: Call, response: Response) {
            continuation.resume(response)
        }

        override fun onFailure(call: Call, e: IOException) {
            if (!continuation.isCancelled) continuation.resumeWithException(e)
        }
    })
    continuation.invokeOnCancellation { runCatching { cancel() } }
}

/** [this] address with [items] set in its query, each replacing a value of the same name. */
fun String.appendingQuery(items: List<Pair<String, String>>): String {
    val url = toHttpUrl().newBuilder()
    for ((name, value) in items) url.setQueryParameter(name, value)
    // `+` is a space for most servers' form decoding: OkHttp sends it encoded.
    return url.build().toString()
}

fun String.queryValue(name: String): String? = runCatching { toHttpUrl().queryParameter(name) }.getOrNull()

fun String.percentEncoded(): String = java.net.URLEncoder.encode(this, "UTF-8").replace("+", "%20")
