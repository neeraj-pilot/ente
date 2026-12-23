package io.ente.photos.lab

import androidx.test.platform.app.InstrumentationRegistry
import io.ente.photos.lab.bindings.LocalAndroidIdentity
import io.ente.photos.lab.bindings.LocalAssetAvailability
import io.ente.photos.lab.bindings.LocalCaptureTimeSource
import io.ente.photos.lab.bindings.LocalDisplayTimeSource
import io.ente.photos.lab.bindings.LocalMediaType
import io.ente.photos.lab.bindings.LocalPlatformKind
import io.ente.photos.lab.bindings.LocalPlaybackStyle
import io.ente.photos.lab.bindings.LocalScanCompletionOutcome
import io.ente.photos.lab.bindings.LocalScanKind
import io.ente.photos.lab.bindings.LocalScannedAsset
import io.ente.photos.lab.bindings.LocalUnseenPolicy
import io.ente.photos.lab.bindings.RustLocalGalleryStore
import java.io.File
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BindingTest {
    @Test
    fun testExternalLoginStoreAndLocalGalleryStoreRoundTrip() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val app = context.applicationContext as PhotosLab

        // Verify external-type RustLoginStore crosses the single libphotos_lab_unstable.so
        // boundary.
        LocalGalleryRoots.selectedLoginId(app.accounts)

        val tempDir = File(context.noBackupFilesDir, "binding-test-${UUID.randomUUID()}")
        try {
            val store =
                RustLocalGalleryStore.openOrReset(File(tempDir, "local_gallery.db").absolutePath)
            val id = store.identity()
            assertTrue(id.storeId.isNotEmpty())
            assertEquals(3L, id.schemaVersion)

            val ticket =
                store.beginScan(
                    scopeKey = "external_primary",
                    scanId = "scan-1",
                    kind = LocalScanKind.FULL,
                    mediaStoreVersion = "v1",
                    nowUs = 1000L,
                )
            val batch =
                listOf(
                    sampleAndroidAsset(10L, 100L, "IMG_10.jpg", 10_000L),
                    sampleAndroidAsset(20L, 101L, "IMG_20.jpg", 20_000L),
                )
            val report = store.applyAssetBatch(ticket, batch)
            assertEquals(2UL, report.upserted)

            val completed =
                store.completeScan(
                    ticket,
                    LocalScanCompletionOutcome.FullCompleted(
                        checkpointBlob = "cp-1".toByteArray(),
                        unseenPolicy = LocalUnseenPolicy.MARK_DELETED_OR_HIDDEN,
                        mediaStoreVersion = "v1",
                        androidAlbums = emptyList(),
                        completedAtUs = 2000L,
                    ),
                )
            assertTrue(completed.checkpointAdvanced)

            val page = store.queryVisiblePage("external_primary", null, 10u)
            assertEquals(2, page.items.size)
            val item20 = page.items.first { it.displayName == "IMG_20.jpg" }
            assertTrue(store.checkAssetVisible(item20.sourceId, item20.visibilityEpoch))

            val newEpoch = store.notifyPermissionNarrowed("external_primary", 3000L)
            assertEquals(item20.visibilityEpoch + 1L, newEpoch)
            assertTrue(store.queryVisiblePage("external_primary", null, 10u).items.isEmpty())
            assertFalse(store.checkAssetVisible(item20.sourceId, item20.visibilityEpoch))
        } finally {
            tempDir.deleteRecursively()
        }
    }

    private fun sampleAndroidAsset(
        mediaStoreId: Long,
        genAdded: Long,
        name: String,
        captureUs: Long,
    ): LocalScannedAsset =
        LocalScannedAsset(
            platformKind = LocalPlatformKind.ANDROID,
            iosLocalId = null,
            androidIdentity = LocalAndroidIdentity("external_primary", mediaStoreId, genAdded),
            mediaType = LocalMediaType.IMAGE,
            subtypesMask = 0L,
            playbackStyle = LocalPlaybackStyle.UNKNOWN,
            sourceType = 0L,
            isIcloudShared = false,
            isHidden = false,
            isFavorite = false,
            isDrm = false,
            captureTimeUs = captureUs,
            captureTimeSource = LocalCaptureTimeSource.OS_CAPTURE,
            displayTimeUs = captureUs,
            displayTimeSource = LocalDisplayTimeSource.CAPTURE,
            modifiedAtUs = captureUs,
            addedAtUs = captureUs,
            pixelW = 4000,
            pixelH = 3000,
            orientation = 0,
            durationMs = null,
            captureFpsMilli = null,
            relativePath = "DCIM/Camera/",
            mimeType = "image/jpeg",
            documentId = null,
            originalDocumentId = null,
            instanceId = null,
            revisionStamp = null,
            generationModified = genAdded,
            burstId = null,
            representsBurst = false,
            hasAdjustments = false,
            displayName = name,
            sizeBytes = 123_456L,
            cloudId = null,
            availability = LocalAssetAvailability.AVAILABLE,
        )
}
