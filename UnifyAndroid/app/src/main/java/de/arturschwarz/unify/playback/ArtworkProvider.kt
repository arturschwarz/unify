package de.arturschwarz.unify.playback

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Rect
import android.net.Uri
import android.os.ParcelFileDescriptor
import de.arturschwarz.unify.core.Http
import de.arturschwarz.unify.core.Unify
import de.arturschwarz.unify.library.LocalFiles
import okhttp3.Request
import java.io.File
import java.io.FileNotFoundException
import java.net.URI
import java.security.MessageDigest

/**
 * Covers for the media session and Android Auto, which read pictures as documents of this app rather
 * than from the web: a cover is fetched once and kept in the cache, and a playlist's cover of four
 * pictures is composed here as Spotify draws it.
 */
class ArtworkProvider : ContentProvider() {
    override fun onCreate(): Boolean = true

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val addresses = uri.getQueryParameters("u")
        if (mode != "r" || uri.path != "/cover" || addresses.size !in setOf(1, 4) ||
            addresses.any { !it.startsWith("https://") && localCover(it) == null }) {
            throw FileNotFoundException("No picture.")
        }
        val file = picture(addresses) ?: throw FileNotFoundException("The picture could not be read.")
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun getType(uri: Uri): String = "image/jpeg"
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0

    companion object {
        const val AUTHORITY = "de.arturschwarz.unify.artwork"

        /** The address the session gives for [covers]: one picture, or four in a grid. Null without any. */
        fun uri(covers: List<String>): Uri? {
            val usable = covers.filter { it.startsWith("https://") || it.startsWith("file:") }.take(4)
            if (usable.isEmpty()) return null
            val builder = Uri.Builder().scheme("content").authority(AUTHORITY).path("cover")
            (if (usable.size == 4) usable else usable.take(1)).forEach { builder.appendQueryParameter("u", it) }
            return builder.build()
        }

        private val folder: File by lazy { File(Unify.context.cacheDir, "car-artwork").apply { mkdirs() } }

        private fun key(text: String): String = MessageDigest.getInstance("SHA-1").digest(text.toByteArray()).joinToString("") { "%02x".format(it) }

        private fun picture(addresses: List<String>): File? {
            val target = File(folder, key(addresses.joinToString("|")) + ".jpg")
            if (target.exists() && target.length() > 0) return target
            if (addresses.size == 1) return fetch(addresses[0], target)
            val parts = addresses.mapNotNull { address -> fetch(address, File(folder, key(address) + ".jpg"))?.let { BitmapFactory.decodeFile(it.path) } }
            if (parts.size != 4) return parts.firstOrNull()?.let { save(it, target) }
            val side = 512
            val grid = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(grid)
            parts.forEachIndexed { index, part ->
                val half = side / 2
                val x = (index % 2) * half
                val y = (index / 2) * half
                val edge = minOf(part.width, part.height)
                val source = Rect((part.width - edge) / 2, (part.height - edge) / 2, (part.width + edge) / 2, (part.height + edge) / 2)
                canvas.drawBitmap(part, source, Rect(x, y, x + half, y + half), null)
            }
            return save(grid, target)
        }

        private fun save(bitmap: Bitmap, target: File): File? = runCatching {
            target.outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, 90, it) }
            target
        }.getOrNull()

        private fun localCover(address: String): File? = runCatching {
            File(URI(address)).canonicalFile.takeIf {
                it.parentFile == LocalFiles.artworkDirectory.canonicalFile && it.extension == "jpg" && it.isFile
            }
        }.getOrNull()

        private fun fetch(address: String, target: File): File? {
            if (target.exists() && target.length() > 0) return target
            if (address.startsWith("file:")) return localCover(address)
            return runCatching {
                Http.client.newCall(Request.Builder().url(address).build()).execute().use { response ->
                    if (!response.isSuccessful) return null
                    val bytes = response.body?.bytes() ?: return null
                    val temporary = File(target.path + ".tmp")
                    temporary.writeBytes(bytes)
                    temporary.renameTo(target)
                    target
                }
            }.getOrNull()
        }
    }
}
