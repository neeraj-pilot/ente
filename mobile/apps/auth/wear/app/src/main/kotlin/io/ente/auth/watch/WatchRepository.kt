package io.ente.auth.watch

import android.content.Context
import io.ente.auth.watch.rust.WatchException
import io.ente.auth.watch.rust.WatchRead
import io.ente.auth.watch.rust.generateKey
import io.ente.auth.watch.rust.readWatch
import io.ente.auth.watch.rust.shouldStore
import java.io.File

internal class WatchRepository(context: Context) {
    class Local(val read: WatchRead, val hasEnvelope: Boolean, val invalidIncoming: Boolean)
    private val keys = ProtectedKeyStore(context)
    private val envelope = DeviceFile(File(context.noBackupFilesDir, "watch/snapshot"))

    fun read(items: List<DataLayer.Item>): Local = synchronized(lock) {
        val key = keys.read()
        try {
            var read = load(key)
            var invalidIncoming = false
            val path = read.enrollmentId?.let { DataLayer.snapshot(it) }
            for (item in items.filter { it.path == path }) {
                try {
                    if (shouldStore(key, envelope.read(), item.data)) {
                        envelope.write(item.data)
                        read = load(key)
                    }
                } catch (_: WatchException.WrongEnrollment) {
                } catch (_: WatchException) {
                    invalidIncoming = true
                }
            }
            Local(read, envelope.exists, invalidIncoming)
        } finally {
            key?.fill(0)
        }
    }

    fun enroll() {
        synchronized(lock) {
            if (keys.exists) return
            val key = generateKey()
            try {
                envelope.remove()
                keys.write(key.secret)
            } finally {
                key.secret.fill(0)
            }
        }
    }

    fun erase() = synchronized(lock) {
        keys.remove()
        envelope.remove()
    }

    private fun load(key: ByteArray?): WatchRead {
        val read = readWatch(key, envelope.read())
        if (read.removeEnvelope) envelope.remove()
        if (read.removeKey) keys.remove()
        return read
    }

    private companion object {
        val lock = Any()
    }
}
