package io.ente.photos.lab

import android.graphics.Bitmap
import android.util.Size
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import io.ente.devicemedia.DeviceAssetIdentity
import io.ente.devicemedia.DeviceMediaLibrary
import io.ente.devicemedia.MediaAccessLevel
import io.ente.devicemedia.MediaPermissions
import io.ente.localmedia.bindings.AssetLocator
import io.ente.localmedia.bindings.DeviceAlbumSummary
import io.ente.localmedia.bindings.RustLocalGalleryStore
import io.ente.localmedia.bindings.TimelineCursor
import io.ente.localmedia.bindings.VisibleAsset
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal class LocalGalleryModel(
    val library: DeviceMediaLibrary,
    private val store: RustLocalGalleryStore,
) : ViewModel() {
    var permissions by mutableStateOf(library.permissions.currentPermissions())
        private set

    var items by mutableStateOf<List<VisibleAsset>>(emptyList())
        private set

    var albums by mutableStateOf<List<DeviceAlbumSummary>>(emptyList())
        private set

    var isSyncing by mutableStateOf(false)
        private set

    var lastSync by mutableStateOf<AndroidSyncMetrics?>(null)
        private set

    var errorMessage by mutableStateOf<String?>(null)
        private set

    private val syncEngine = AndroidLocalGallerySync(store, library)
    private var nextCursor: TimelineCursor? = null
    private var lastObservedVisibilityRevision = library.permissions.currentVisibilityRevision()
    private var observerJob: Job? = null

    init {
        reloadVisiblePage()
        startObserving()
    }

    private fun startObserving() {
        if (observerJob != null) return
        observerJob = viewModelScope.launch {
            library.observer.changes().collectLatest { signal ->
                val state = library.permissions.currentState()
                handleVisibilityUpdate(
                    nextPermissions = state.permissions,
                    visibilityRevision = signal.visibilityRevision,
                    triggerSync = state.permissions.hasAnyReadAccess,
                    runIdentitySweep = signal.isDeleteHint || signal.requiresVolumeRefresh,
                )
            }
        }
    }

    fun onForegroundResume() {
        val state = library.refreshOnForegroundResume()
        viewModelScope.launch {
            handleVisibilityUpdate(
                nextPermissions = state.permissions,
                visibilityRevision = state.visibilityRevision,
                triggerSync = state.permissions.hasAnyReadAccess,
                runIdentitySweep = false,
            )
        }
    }

    fun onPermissionResult() {
        val state = library.permissions.markVisibilityChanged()
        viewModelScope.launch {
            handleVisibilityUpdate(
                nextPermissions = state.permissions,
                visibilityRevision = state.visibilityRevision,
                triggerSync = state.permissions.hasAnyReadAccess,
                runIdentitySweep = false,
            )
        }
    }

    fun syncNow(forceFull: Boolean = false, runIdentitySweep: Boolean = false) {
        if (isSyncing) return
        viewModelScope.launch {
            isSyncing = true
            errorMessage = null
            try {
                lastSync =
                    syncEngine.syncAllVolumes(
                        forceFull = forceFull,
                        runIdentitySweep = runIdentitySweep,
                    )
                reloadVisiblePage()
            } catch (error: Exception) {
                errorMessage = error.message ?: error.javaClass.simpleName
            } finally {
                isSyncing = false
            }
        }
    }

    fun loadMoreIfNeeded(currentItem: VisibleAsset) {
        val cursor = nextCursor ?: return
        if (items.lastOrNull()?.sourceId != currentItem.sourceId) return
        viewModelScope.launch {
            try {
                val page =
                    withContext(Dispatchers.IO) { store.queryVisiblePage(null, cursor, 120u) }
                items = items + page.items
                nextCursor = page.nextCursor
            } catch (error: Exception) {
                errorMessage = error.message ?: error.javaClass.simpleName
            }
        }
    }

    suspend fun loadVisibleThumbnail(asset: VisibleAsset): Bitmap? {
        val identity = (asset.locator as? AssetLocator.MediaStore)?.identity ?: return null
        return withContext(Dispatchers.IO) {
            if (!store.checkAssetVisible(asset.sourceId, asset.visibilityEpoch)) {
                return@withContext null
            }
            val deviceIdentity =
                DeviceAssetIdentity(
                    volumeName = identity.volumeName,
                    mediaStoreId = identity.mediaStoreId,
                    generationAdded = identity.generationAdded,
                )
            val deviceAsset = library.reader.fetchAsset(deviceIdentity) ?: return@withContext null
            val bitmap =
                runCatching { library.thumbnails.loadThumbnail(deviceAsset, Size(250, 250)) }
                    .getOrNull() ?: return@withContext null
            if (!store.checkAssetVisible(asset.sourceId, asset.visibilityEpoch)) {
                return@withContext null
            }
            bitmap
        }
    }

    private fun reloadVisiblePage() {
        viewModelScope.launch {
            try {
                val (page, listedAlbums) =
                    withContext(Dispatchers.IO) {
                        store.queryVisiblePage(null, null, 120u) to store.listAlbums(null)
                    }
                items = page.items
                nextCursor = page.nextCursor
                albums = listedAlbums
            } catch (error: Exception) {
                errorMessage = error.message ?: error.javaClass.simpleName
            }
        }
    }

    private suspend fun handleVisibilityUpdate(
        nextPermissions: MediaPermissions,
        visibilityRevision: Long,
        triggerSync: Boolean,
        runIdentitySweep: Boolean,
    ) {
        val previous = permissions
        val revisionChanged = visibilityRevision != lastObservedVisibilityRevision
        val narrowed =
            !nextPermissions.hasAnyReadAccess ||
                (previous.images == MediaAccessLevel.FULL &&
                    nextPermissions.images != MediaAccessLevel.FULL) ||
                (previous.videos == MediaAccessLevel.FULL &&
                    nextPermissions.videos != MediaAccessLevel.FULL) ||
                (nextPermissions.isPartialAccess && revisionChanged)
        permissions = nextPermissions
        lastObservedVisibilityRevision = visibilityRevision

        if (narrowed) {
            syncEngine.notifyPermissionNarrowedOrRevoked()
            items = emptyList()
            albums = emptyList()
            nextCursor = null
        }
        if (
            triggerSync &&
                nextPermissions.hasAnyReadAccess &&
                (narrowed || previous != nextPermissions || revisionChanged || items.isNotEmpty())
        ) {
            syncNow(forceFull = narrowed, runIdentitySweep = runIdentitySweep)
        }
    }
}
