package io.ente.photos.lab

import android.content.Context
import io.ente.accounts.LoginStore
import io.ente.localmedia.bindings.RustLocalGalleryStore
import io.ente.photos.lab.bindings.installAbortPanicHook
import io.ente.photos.lab.bindings.selectedLoginId
import java.io.File

internal object LocalGalleryRoots {
    fun ensureLocalDirectory(context: Context): File {
        val dir = File(context.noBackupFilesDir, "local")
        check(dir.exists() || dir.mkdirs()) { "Unable to create local gallery root: ${dir.path}" }
        return dir
    }

    fun openLocalGalleryStore(context: Context): RustLocalGalleryStore {
        installAbortPanicHook()
        val dbFile = File(ensureLocalDirectory(context), "local_gallery.db")
        return RustLocalGalleryStore.openOrReset(dbFile.absolutePath)
    }

    fun selectedLoginId(store: LoginStore): String? = selectedLoginId(store.rustStore)
}
