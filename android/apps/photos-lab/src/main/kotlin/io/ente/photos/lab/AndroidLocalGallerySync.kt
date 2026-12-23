package io.ente.photos.lab

import io.ente.devicemedia.AndroidVolumeCheckpoint
import io.ente.devicemedia.DeviceAlbum
import io.ente.devicemedia.DeviceAsset
import io.ente.devicemedia.DeviceAssetStatus
import io.ente.devicemedia.DeviceMediaLibrary
import io.ente.devicemedia.DeviceMediaType
import io.ente.devicemedia.IdentitySweepOutcome
import io.ente.devicemedia.MediaFilter
import io.ente.devicemedia.VolumeFullScanOutcome
import io.ente.devicemedia.VolumeIncrementalOutcome
import io.ente.devicemedia.VolumeResetReason
import io.ente.devicemedia.VolumeSyncStatus
import io.ente.devicemedia.VolumeUnseenPolicy
import io.ente.localmedia.bindings.AndroidIdentity
import io.ente.localmedia.bindings.AndroidLiveIdentity
import io.ente.localmedia.bindings.AssetAvailability
import io.ente.localmedia.bindings.AssetLocator
import io.ente.localmedia.bindings.CaptureTimeSource
import io.ente.localmedia.bindings.DisplayTimeSource
import io.ente.localmedia.bindings.LocalStoreException
import io.ente.localmedia.bindings.MediaType
import io.ente.localmedia.bindings.PlaybackStyle
import io.ente.localmedia.bindings.RustLocalGalleryStore
import io.ente.localmedia.bindings.ScanCompletionOutcome
import io.ente.localmedia.bindings.ScanKind
import io.ente.localmedia.bindings.ScannedAlbum
import io.ente.localmedia.bindings.ScannedAsset
import io.ente.localmedia.bindings.SourceKind
import io.ente.localmedia.bindings.UnseenPolicy
import java.util.UUID
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

internal data class AndroidSyncMetrics(
    val volumesScanned: Int,
    val assetsUpserted: Int,
    val hardDeleted: Long,
    val elapsedMs: Long,
)

internal class AndroidLocalGallerySync(
    private val store: RustLocalGalleryStore,
    private val library: DeviceMediaLibrary,
    private val filter: MediaFilter = MediaFilter(),
) {
    private val syncLock = Mutex()
    private val trackedVolumes = LinkedHashSet<String>()

    suspend fun notifyPermissionNarrowedOrRevoked() {
        withContext(Dispatchers.IO) {
            val nowUs = nowEpochMicros()
            val scopes = LinkedHashSet<String>(trackedVolumes)
            for (scope in store.listScopes()) {
                if (scope.sourceKind == SourceKind.MEDIA_STORE) {
                    scopes.add(scope.scopeKey)
                }
            }
            scopes.addAll(library.reader.mountedVolumes())
            trackedVolumes.addAll(scopes)
            for (scope in scopes) {
                store.notifyPermissionNarrowed(scope, SourceKind.MEDIA_STORE, nowUs)
            }
            library.clearCaches()
        }
    }

    suspend fun syncAllVolumes(
        forceFull: Boolean = false,
        runIdentitySweep: Boolean = false,
    ): AndroidSyncMetrics = syncLock.withLock {
        withContext(Dispatchers.IO) {
            val startedAt = System.nanoTime()
            library.staging.reclaimPriorRunsOnce()

            val perms = library.permissions.currentState().permissions
            if (!perms.hasAnyReadAccess) {
                notifyPermissionNarrowedOrRevoked()
                return@withContext AndroidSyncMetrics(0, 0, 0L, elapsedMs(startedAt))
            }

            // Rehydrate persisted MediaStore scopes so volumes unplugged while the
            // app was stopped are passed to inspectVolumes and marked offline.
            for (scope in store.listScopes()) {
                if (scope.sourceKind == SourceKind.MEDIA_STORE) {
                    trackedVolumes.add(scope.scopeKey)
                }
            }
            val mounted = library.reader.mountedVolumes()
            trackedVolumes.addAll(mounted)

            val previousCheckpoints = LinkedHashMap<String, AndroidVolumeCheckpoint>()
            for (volume in trackedVolumes) {
                val blob = store.scopeState(volume)?.checkpointBlob ?: continue
                val decoded = runCatching {
                    AndroidVolumeCheckpoint.decodeFromBytes(blob)
                }
                    .getOrNull()
                if (decoded != null) {
                    previousCheckpoints[volume] = decoded
                }
            }

            val inspections = library.scanner.inspectVolumes(previousCheckpoints, filter)
            var volumesScanned = 0
            var assetsUpserted = 0
            var hardDeleted = 0L

            for (inspection in inspections) {
                val volume = inspection.volumeName
                trackedVolumes.add(volume)
                when (inspection.status) {
                    VolumeSyncStatus.OFFLINE -> {
                        markVolumeOffline(volume)
                    }
                    VolumeSyncStatus.MOUNTED_READY -> {
                        val checkpoint = previousCheckpoints[volume]
                        if (!forceFull && checkpoint != null) {
                            val incResult = runIncrementalVolume(volume, checkpoint)
                            if (incResult == null) {
                                assetsUpserted +=
                                    runFullVolume(volume, inspection.currentMediaStoreVersion)
                            } else {
                                assetsUpserted += incResult.changed
                                if (runIdentitySweep) {
                                    hardDeleted += runIdentitySweep(volume, incResult.checkpoint)
                                }
                            }
                        } else {
                            assetsUpserted +=
                                runFullVolume(volume, inspection.currentMediaStoreVersion)
                        }
                        volumesScanned += 1
                    }
                    VolumeSyncStatus.MOUNTED_NEEDS_RESCAN -> {
                        assetsUpserted += runFullVolume(volume, inspection.currentMediaStoreVersion)
                        volumesScanned += 1
                    }
                }
            }

            AndroidSyncMetrics(
                volumesScanned = volumesScanned,
                assetsUpserted = assetsUpserted,
                hardDeleted = hardDeleted,
                elapsedMs = elapsedMs(startedAt),
            )
        }
    }

    private data class IncrementalResult(
        val checkpoint: AndroidVolumeCheckpoint,
        val changed: Int,
    )

    private suspend fun runIncrementalVolume(
        volumeName: String,
        checkpoint: AndroidVolumeCheckpoint,
    ): IncrementalResult? {
        val ticket =
            store.beginScan(
                scopeKey = volumeName,
                sourceKind = SourceKind.MEDIA_STORE,
                scanId = UUID.randomUUID().toString(),
                kind = ScanKind.INCREMENTAL,
                mediaStoreVersion = checkpoint.mediaStoreVersion,
                nowUs = nowEpochMicros(),
            )
        var changed = 0
        val outcome =
            try {
                library.scanner.scanVolumeIncremental(checkpoint = checkpoint, filter = filter) {
                    batch ->
                    val fallbackUs = nowEpochMicros()
                    val mapped = batch.assets.map { it.toLocalScannedAsset(fallbackUs) }
                    store.applyAssetBatch(ticket, mapped)
                    changed += mapped.size
                }
            } catch (_: LocalStoreException.StaleScan) {
                library.clearCaches()
                return null
            }

        return when (outcome) {
            is VolumeIncrementalOutcome.Applied -> {
                store.completeScan(
                    ticket,
                    ScanCompletionOutcome.IncrementalApplied(
                        checkpointBlob = outcome.checkpoint.encodeToBytes(),
                        mediaStoreVersion = outcome.checkpoint.mediaStoreVersion,
                        completedAtUs = nowEpochMicros(),
                    ),
                )
                IncrementalResult(outcome.checkpoint, changed)
            }
            is VolumeIncrementalOutcome.RequiresFullRescan -> {
                val report =
                    store.completeScan(
                        ticket,
                        resetCompletionOutcome(outcome.reason, volumeOffline = false),
                    )
                if (report.evictPreviews) library.clearCaches()
                null
            }
            is VolumeIncrementalOutcome.VolumeOffline -> {
                store.completeScan(
                    ticket,
                    ScanCompletionOutcome.InvalidatedTransient(
                        volumeOffline = true,
                        completedAtUs = nowEpochMicros(),
                    ),
                )
                IncrementalResult(checkpoint, changed)
            }
            is VolumeIncrementalOutcome.AccessLost -> {
                val report =
                    store.completeScan(
                        ticket,
                        ScanCompletionOutcome.AccessLost(completedAtUs = nowEpochMicros()),
                    )
                if (report.evictPreviews) library.clearCaches()
                IncrementalResult(checkpoint, 0)
            }
        }
    }

    private suspend fun runFullVolume(volumeName: String, mediaStoreVersion: String?): Int {
        val ticket =
            store.beginScan(
                scopeKey = volumeName,
                sourceKind = SourceKind.MEDIA_STORE,
                scanId = UUID.randomUUID().toString(),
                kind = ScanKind.FULL,
                mediaStoreVersion = mediaStoreVersion,
                nowUs = nowEpochMicros(),
            )
        var scanned = 0
        val outcome =
            try {
                library.scanner.scanVolumeFull(volumeName = volumeName, filter = filter) { batch ->
                    val fallbackUs = nowEpochMicros()
                    val mapped = batch.assets.map { it.toLocalScannedAsset(fallbackUs) }
                    store.applyAssetBatch(ticket, mapped)
                    scanned += mapped.size
                }
            } catch (_: LocalStoreException.StaleScan) {
                library.clearCaches()
                return 0
            }

        when (outcome) {
            is VolumeFullScanOutcome.Completed -> {
                val policy =
                    when (outcome.unseenPolicy) {
                        VolumeUnseenPolicy.MARK_ABSENT_FROM_INDEX ->
                            UnseenPolicy.MARK_DELETED_OR_HIDDEN
                        VolumeUnseenPolicy.MARK_ACCESS_LOST -> UnseenPolicy.MARK_ACCESS_LOST
                    }
                store.completeScan(
                    ticket,
                    ScanCompletionOutcome.FullCompleted(
                        checkpointBlob = outcome.checkpoint.encodeToBytes(),
                        unseenPolicy = policy,
                        mediaStoreVersion = outcome.checkpoint.mediaStoreVersion,
                        androidAlbums = outcome.albums.map { it.toLocalScannedAlbum() },
                        completedAtUs = nowEpochMicros(),
                    ),
                )
            }
            is VolumeFullScanOutcome.AccessLost -> {
                val report =
                    store.completeScan(
                        ticket,
                        ScanCompletionOutcome.AccessLost(completedAtUs = nowEpochMicros()),
                    )
                if (report.evictPreviews) library.clearCaches()
            }
            is VolumeFullScanOutcome.VolumeOffline -> {
                store.completeScan(
                    ticket,
                    ScanCompletionOutcome.InvalidatedTransient(
                        volumeOffline = true,
                        completedAtUs = nowEpochMicros(),
                    ),
                )
            }
            is VolumeFullScanOutcome.Invalidated -> {
                val report =
                    store.completeScan(
                        ticket,
                        resetCompletionOutcome(
                            outcome.reason,
                            volumeOffline =
                                outcome.reason == VolumeResetReason.VOLUME_UNMOUNTED_MID_SCAN,
                        ),
                    )
                if (report.evictPreviews) library.clearCaches()
            }
        }
        return scanned
    }

    private suspend fun runIdentitySweep(
        volumeName: String,
        checkpoint: AndroidVolumeCheckpoint,
    ): Long {
        val ticket =
            store.beginScan(
                scopeKey = volumeName,
                sourceKind = SourceKind.MEDIA_STORE,
                scanId = UUID.randomUUID().toString(),
                kind = ScanKind.IDENTITY_SWEEP,
                mediaStoreVersion = checkpoint.mediaStoreVersion,
                nowUs = nowEpochMicros(),
            )
        var minIdExclusive = 0L
        var deleted = 0L
        val outcome =
            try {
                library.scanner.streamLiveIdentities(
                    volumeName = volumeName,
                    expectedMediaStoreVersion = checkpoint.mediaStoreVersion,
                    filter = filter,
                ) { chunk ->
                    val maxId = chunk.last().mediaStoreId
                    val live = chunk.map {
                        AndroidLiveIdentity(
                            mediaStoreId = it.mediaStoreId,
                            generationAdded = it.generationAdded,
                        )
                    }
                    deleted +=
                        store
                            .applyAndroidIdentitySweepPage(ticket, minIdExclusive, maxId, live)
                            .toLong()
                    minIdExclusive = maxId
                }
            } catch (_: LocalStoreException.StaleScan) {
                library.clearCaches()
                return 0L
            }

        when (outcome) {
            is IdentitySweepOutcome.Completed -> {
                // Sweep any trailing IDs strictly greater than the last live MediaStore _ID.
                deleted +=
                    store
                        .applyAndroidIdentitySweepPage(ticket, minIdExclusive, null, emptyList())
                        .toLong()
                store.completeScan(
                    ticket,
                    ScanCompletionOutcome.IncrementalApplied(
                        checkpointBlob = checkpoint.encodeToBytes(),
                        mediaStoreVersion = outcome.mediaStoreVersion,
                        completedAtUs = nowEpochMicros(),
                    ),
                )
            }
            is IdentitySweepOutcome.RequiresFullRescan -> {
                val report =
                    store.completeScan(
                        ticket,
                        resetCompletionOutcome(outcome.reason, volumeOffline = false),
                    )
                if (report.evictPreviews) library.clearCaches()
            }
            is IdentitySweepOutcome.VolumeOffline -> {
                store.completeScan(
                    ticket,
                    ScanCompletionOutcome.InvalidatedTransient(
                        volumeOffline = true,
                        completedAtUs = nowEpochMicros(),
                    ),
                )
            }
            is IdentitySweepOutcome.AccessLost -> {
                val report =
                    store.completeScan(
                        ticket,
                        ScanCompletionOutcome.AccessLost(completedAtUs = nowEpochMicros()),
                    )
                if (report.evictPreviews) library.clearCaches()
            }
        }
        return deleted
    }

    private fun markVolumeOffline(volumeName: String) {
        val ticket =
            store.beginScan(
                scopeKey = volumeName,
                sourceKind = SourceKind.MEDIA_STORE,
                scanId = UUID.randomUUID().toString(),
                kind = ScanKind.INCREMENTAL,
                mediaStoreVersion = null,
                nowUs = nowEpochMicros(),
            )
        store.completeScan(
            ticket,
            ScanCompletionOutcome.InvalidatedTransient(
                volumeOffline = true,
                completedAtUs = nowEpochMicros(),
            ),
        )
    }

    private fun resetCompletionOutcome(
        reason: VolumeResetReason,
        volumeOffline: Boolean,
    ): ScanCompletionOutcome =
        when (reason) {
            VolumeResetReason.PERMISSION_SCOPE_CHANGED,
            VolumeResetReason.PARTIAL_ACCESS_REQUIRES_FULL_RECONCILIATION,
            VolumeResetReason.VISIBILITY_CHANGED_MID_SCAN ->
                ScanCompletionOutcome.InvalidatedPermissionOrVisibility(
                    completedAtUs = nowEpochMicros()
                )
            VolumeResetReason.VOLUME_NEW_OR_REMOUNTED,
            VolumeResetReason.MEDIA_STORE_VERSION_CHANGED,
            VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE,
            VolumeResetReason.FILTER_SCOPE_CHANGED,
            VolumeResetReason.VOLUME_UNMOUNTED_MID_SCAN,
            VolumeResetReason.MEDIA_STORE_CHANGED_MID_SCAN ->
                ScanCompletionOutcome.InvalidatedTransient(
                    volumeOffline = volumeOffline,
                    completedAtUs = nowEpochMicros(),
                )
        }
}

private fun nowEpochMicros(): Long = System.currentTimeMillis() * 1_000L

private fun elapsedMs(startedNanos: Long): Long = (System.nanoTime() - startedNanos) / 1_000_000L

private fun DeviceAsset.toLocalScannedAsset(firstSeenFallbackUs: Long): ScannedAsset {
    val captureUs = dateTakenMillis?.takeIf { it > 0L }?.times(1_000L)
    val modifiedUs = dateModifiedSeconds?.takeIf { it > 0L }?.times(1_000_000L)
    val addedUs = dateAddedSeconds?.takeIf { it > 0L }?.times(1_000_000L)

    val captureSource =
        if (captureUs != null) CaptureTimeSource.OS_CAPTURE else CaptureTimeSource.NONE
    val (displayUs, displaySource) =
        when {
            captureUs != null -> captureUs to DisplayTimeSource.CAPTURE
            modifiedUs != null -> modifiedUs to DisplayTimeSource.MODIFIED
            addedUs != null -> addedUs to DisplayTimeSource.ADDED
            else -> firstSeenFallbackUs to DisplayTimeSource.FIRST_SEEN
        }

    val mappedAvailability =
        when (status) {
            DeviceAssetStatus.AVAILABLE -> AssetAvailability.AVAILABLE
            DeviceAssetStatus.TRASHED -> AssetAvailability.TRASHED_ON_DEVICE
            DeviceAssetStatus.PENDING -> AssetAvailability.PENDING_ON_DEVICE
            DeviceAssetStatus.UNKNOWN -> AssetAvailability.PENDING_ON_DEVICE
        }

    val mappedMediaType =
        when (mediaType) {
            DeviceMediaType.IMAGE -> MediaType.IMAGE
            DeviceMediaType.VIDEO -> MediaType.VIDEO
        }

    val captureFpsMilli =
        captureFrameRate?.takeIf { it.isFinite() && it > 0f }?.let { (it * 1_000f).roundToInt() }

    return ScannedAsset(
        locator =
            AssetLocator.MediaStore(
                identity =
                    AndroidIdentity(
                        volumeName = identity.volumeName,
                        mediaStoreId = identity.mediaStoreId,
                        generationAdded = identity.generationAdded,
                    )
            ),
        mediaType = mappedMediaType,
        subtypesMask = 0L,
        playbackStyle = PlaybackStyle.UNKNOWN,
        sourceType = 0L,
        isIcloudShared = false,
        isHidden = false,
        isFavorite = isFavorite,
        isDrm = isDrm,
        captureTimeUs = captureUs,
        captureTimeSource = captureSource,
        displayTimeUs = displayUs,
        displayTimeSource = displaySource,
        modifiedAtUs = modifiedUs,
        addedAtUs = addedUs,
        pixelW = width?.takeIf { it > 0 },
        pixelH = height?.takeIf { it > 0 },
        orientation = orientationDegrees,
        durationMs = durationMillis?.takeIf { it > 0L },
        captureFpsMilli = captureFpsMilli,
        relativePath = relativePath,
        mimeType = mimeType,
        documentId = documentId,
        originalDocumentId = originalDocumentId,
        instanceId = instanceId,
        revisionStamp = null,
        generationModified = generationModified,
        burstId = null,
        representsBurst = false,
        hasAdjustments = false,
        displayName = displayName,
        sizeBytes = sizeBytes,
        cloudId = null,
        availability = mappedAvailability,
    )
}

private fun DeviceAlbum.toLocalScannedAlbum(): ScannedAlbum =
    ScannedAlbum(
        albumKey = stableKey,
        sourceKind = SourceKind.MEDIA_STORE,
        title = displayName,
        albumKind = "folder",
        relativePath = relativePath,
        bucketId = bucketId,
        isCloudShared = false,
    )
