package app.contrail.core.store

import java.time.Instant

// What the core needs from the device. The Android app supplies the real ones; tests and the desktop preview use memory.

/** Small text files that outlive the app's process. Writes replace the file in one step. */
interface FileStore {
    fun read(name: String): String?
    fun write(name: String, text: String)
    fun readBytes(name: String): ByteArray?
    fun writeBytes(name: String, bytes: ByteArray)
    fun delete(name: String)
}

/** The same for secrets (the feed key, the flight-data key, the plan): encrypted with a key the device keeps. */
interface SecretStore {
    fun read(name: String): String?
    fun write(name: String, value: String?)
}

fun interface Clock {
    fun now(): Instant

    companion object {
        val system = Clock { Instant.now() }
    }
}

/** True while the device has a usable connection. */
fun interface Connectivity {
    fun isOnline(): Boolean
}

class MemoryFileStore : FileStore {
    private val files = java.util.concurrent.ConcurrentHashMap<String, ByteArray>()
    override fun read(name: String) = files[name]?.toString(Charsets.UTF_8)
    override fun write(name: String, text: String) { files[name] = text.toByteArray() }
    override fun readBytes(name: String) = files[name]
    override fun writeBytes(name: String, bytes: ByteArray) { files[name] = bytes }
    override fun delete(name: String) { files.remove(name) }
}

class MemorySecretStore : SecretStore {
    private val values = java.util.concurrent.ConcurrentHashMap<String, String>()
    override fun read(name: String) = values[name]
    override fun write(name: String, value: String?) { if (value == null) values.remove(name) else values[name] = value }
}
