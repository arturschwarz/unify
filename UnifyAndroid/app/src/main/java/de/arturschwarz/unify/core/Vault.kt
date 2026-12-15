package de.arturschwarz.unify.core

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Secrets (the Spotify stored credential, the Google and SoundCloud sessions) live here, never in
 * the settings or logs: each entry is encrypted with a key of the Android Keystore that never leaves
 * it, and the files are kept out of backups.
 */
object Vault {
    private const val KEY_ALIAS = "$APP_IDENTIFIER.vault"
    private val lock = Any()

    /** Under unit tests there is no keystore: entries stay in memory. */
    private val memory = HashMap<String, ByteArray>()
    var inMemory = false

    private fun folder(): File = File(Unify.context.noBackupFilesDir, "vault").apply { mkdirs() }

    private fun file(account: String): File = File(folder(), account.replace(Regex("[^A-Za-z0-9._-]"), "_"))

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return generator.generateKey()
    }

    fun save(data: ByteArray, account: String) = synchronized(lock) {
        if (inMemory) {
            memory[account] = data
            return@synchronized
        }
        runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key())
            val sealed = cipher.doFinal(data)
            val iv = cipher.iv
            val target = file(account)
            val temporary = File(target.path + ".tmp")
            temporary.writeBytes(byteArrayOf(iv.size.toByte()) + iv + sealed)
            temporary.renameTo(target)
        }
    }

    fun load(account: String): ByteArray? = synchronized(lock) {
        if (inMemory) return@synchronized memory[account]
        val target = file(account)
        if (!target.exists()) return@synchronized null
        runCatching {
            val bytes = target.readBytes()
            val ivLength = bytes[0].toInt()
            val iv = bytes.copyOfRange(1, 1 + ivLength)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, iv))
            cipher.doFinal(bytes.copyOfRange(1 + ivLength, bytes.size))
        }.getOrNull()
    }

    fun delete(account: String) = synchronized(lock) {
        if (inMemory) {
            memory.remove(account)
            return@synchronized
        }
        file(account).delete()
    }

    fun saveJSON(obj: JSONObject, account: String) = save(obj.bytes(), account)

    fun loadJSON(account: String): JSONObject? = load(account)?.let { runCatching { parseJSONObject(it) }.getOrNull() }
}
