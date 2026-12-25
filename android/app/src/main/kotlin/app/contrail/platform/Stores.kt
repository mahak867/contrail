package app.contrail.platform

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.util.Base64
import app.contrail.core.store.Connectivity
import app.contrail.core.store.FileStore
import app.contrail.core.store.SecretStore
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.conflate
import java.io.File
import java.io.IOException
import java.security.KeyStore
import java.security.UnrecoverableKeyException
import javax.crypto.BadPaddingException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Files in the app's private folder. A write either replaces the file whole or leaves the old one. */
class DiskFiles(context: Context) : FileStore {
    private val folder = File(context.filesDir, "contrail")
    private val lock = Any()

    override fun read(name: String): String? = readBytes(name)?.toString(Charsets.UTF_8)

    override fun write(name: String, text: String) = writeBytes(name, text.toByteArray())

    override fun readBytes(name: String): ByteArray? = synchronized(lock) {
        try {
            file(name).readFully()
        } catch (_: IOException) {
            null
        }
    }

    /** Throws when the phone refuses (a full disk), so the store knows to try again. */
    override fun writeBytes(name: String, bytes: ByteArray) = synchronized(lock) {
        folder.mkdirs()
        val file = file(name)
        val out = file.startWrite()
        try {
            out.write(bytes)
            file.finishWrite(out)
        } catch (e: IOException) {
            file.failWrite(out)
            throw e
        }
    }

    override fun delete(name: String) = synchronized(lock) { file(name).delete() }

    private fun file(name: String) = AtomicFile(File(folder, safe(name)))

    /** Some names carry ids from a server, so anything that isn't plain is spelled out and none can leave the folder. */
    private fun safe(name: String): String = buildString {
        name.forEachIndexed { i, c ->
            if (c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c == '-' || (c == '.' && i > 0)) append(c) else append('_').append(c.code.toString(16)).append('_')
        }
    }
}

/**
 * Secrets, encrypted with a key that never leaves the phone's key store. A value that can't be opened any more (the key
 * went with a restored or reset phone) is dropped, and the app asks for it again.
 */
class KeystoreSecrets(context: Context) : SecretStore {
    private val saved = context.getSharedPreferences("contrail.secrets", Context.MODE_PRIVATE)
    private val lock = Any()

    override fun read(name: String): String? = synchronized(lock) {
        val text = saved.getString(name, null) ?: return@synchronized null
        try {
            patiently { open(name, text) }
        } catch (e: Exception) {
            if (isLost(e)) saved.edit().remove(name).commit()
            null
        }
    }

    override fun write(name: String, value: String?) {
        synchronized(lock) {
            if (value == null) {
                saved.edit().remove(name).commit()
                return
            }
            // Never fatal: a value that can't be kept is asked for again next time.
            val sealed = runCatching { patiently { seal(name, value) } }.getOrElse { e ->
                if (!isLost(e) && e !is UnrecoverableKeyException) return
                // The old key opens nothing any more, so a new one takes its place.
                runCatching { keys().deleteEntry(ALIAS) }
                runCatching { seal(name, value) }.getOrNull() ?: return
            }
            saved.edit().putString(name, sealed).commit()
        }
    }

    private fun seal(name: String, value: String): String {
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.ENCRYPT_MODE, key() ?: makeKey())
        cipher.updateAAD(name.toByteArray())
        val body = cipher.doFinal(value.toByteArray())
        return Base64.encodeToString(cipher.iv + body, Base64.NO_WRAP)
    }

    private fun open(name: String, text: String): String {
        val bytes = Base64.decode(text, Base64.NO_WRAP)
        val key = key()
        if (key == null || bytes.size <= IV_BYTES) throw BadPaddingException("Unreadable")
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, bytes, 0, IV_BYTES))
        cipher.updateAAD(name.toByteArray())
        return cipher.doFinal(bytes, IV_BYTES, bytes.size - IV_BYTES).toString(Charsets.UTF_8)
    }

    /** The key store is sometimes just busy. Giving up on the feed key for that would cost someone their account. */
    private inline fun <T> patiently(block: () -> T): T {
        repeat(2) {
            try {
                return block()
            } catch (e: Exception) {
                if (isLost(e)) throw e
                Thread.sleep(60)
            }
        }
        return block()
    }

    /** True when trying again can't help. A key that can't be reached for another reason comes with a cause. */
    private fun isLost(e: Throwable): Boolean = e is BadPaddingException || e is KeyPermanentlyInvalidatedException ||
        e is IllegalArgumentException || (e is UnrecoverableKeyException && e.cause == null)

    private fun keys(): KeyStore = KeyStore.getInstance(PROVIDER).apply { load(null) }

    private fun key(): SecretKey? = keys().getKey(ALIAS, null) as? SecretKey

    private fun makeKey(): SecretKey = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER).run {
        init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        generateKey()
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        const val ALIAS = "contrail.secrets"
        const val TRANSFORM = "AES/GCM/NoPadding"
        const val IV_BYTES = 12
        const val TAG_BITS = 128
    }
}

class PhoneConnectivity(context: Context) : Connectivity {
    private val manager = context.getSystemService(ConnectivityManager::class.java)

    /**
     * Connected, and not held at a hotel's sign-in page. Not whether Google's own check passed: some networks block
     * that and work fine.
     */
    override fun isOnline(): Boolean {
        val now = manager.getNetworkCapabilities(manager.activeNetwork ?: return false) ?: return false
        return now.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) && !now.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL)
    }

    /** Something about the connection changed. Ask [isOnline] a moment later: during the call it can still give the old answer. */
    val changes: Flow<Unit> = callbackFlow {
        val listener = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) { trySend(Unit) }
            override fun onLost(network: Network) { trySend(Unit) }
            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) { trySend(Unit) }
        }
        manager.registerDefaultNetworkCallback(listener)
        awaitClose { manager.unregisterNetworkCallback(listener) }
    }.conflate()
}
