import EnteDeviceMedia
import Foundation

enum IosLocalGalleryConstants {
    static let scopeKey = "ios:photo_library"

    static let defaultScanOptions = LibraryScanOptions(
        batchSize: 500,
        albumMemberChunkSize: 2_000,
        includeAllBurstAssets: true,
        includeHiddenAssets: false,
        includeAlbums: true,
        includeCloudSharedAlbums: false,
        includeDerivableSmartAlbums: false
    )
}

func nowEpochMicros() -> Int64 {
    Int64((Date().timeIntervalSince1970 * 1_000_000.0).rounded())
}

func dateToEpochMicros(_ date: Date?) -> Int64? {
    guard let date else { return nil }
    let micros = date.timeIntervalSince1970 * 1_000_000.0
    guard micros.isFinite else { return nil }
    return Int64(micros.rounded())
}

extension DeviceMediaType {
    var localMediaType: LocalMediaType {
        switch self {
        case .image: return .image
        case .video: return .video
        case .livePhoto: return .livePhoto
        case .other: return .other
        }
    }
}

extension DeviceAssetSourceType {
    var localSourceTypeCode: Int64 {
        switch self {
        case .userLibrary: return 1
        case .cloudShared: return 2
        case .iTunesSynced: return 4
        case .unknown: return 0
        }
    }
}

extension PlaybackStyle {
    var localPlaybackStyle: LocalPlaybackStyle {
        switch self {
        case .image: return .image
        case .imageAnimated: return .imageAnimated
        case .livePhoto: return .livePhoto
        case .video: return .video
        case .videoLooping: return .videoLooping
        case .unsupported: return .unsupported
        }
    }
}

extension DeviceAsset {
    func toLocalScannedAsset(firstSeenFallbackUs: Int64) -> LocalScannedAsset {
        let captureUs = dateToEpochMicros(creationDate)
        let modifiedUs = dateToEpochMicros(modificationDate)
        let addedUs = dateToEpochMicros(addedDate)

        let captureSource: LocalCaptureTimeSource = captureUs != nil ? .osCapture : .none
        let displayUs: Int64
        let displaySource: LocalDisplayTimeSource
        if let captureUs {
            displayUs = captureUs
            displaySource = .capture
        } else if let modifiedUs {
            displayUs = modifiedUs
            displaySource = .modified
        } else if let addedUs {
            displayUs = addedUs
            displaySource = .added
        } else {
            displayUs = firstSeenFallbackUs
            displaySource = .firstSeen
        }

        let durationMs: Int64? =
            durationSeconds > 0 ? Int64((durationSeconds * 1_000.0).rounded()) : nil

        return LocalScannedAsset(
            platformKind: .ios,
            iosLocalId: localIdentifier,
            androidIdentity: nil,
            mediaType: mediaType.localMediaType,
            subtypesMask: Int64(subtypes.rawValue),
            playbackStyle: playbackStyle?.localPlaybackStyle ?? .unknown,
            sourceType: sourceType.localSourceTypeCode,
            isIcloudShared: sourceType == .cloudShared,
            isHidden: isHidden,
            isFavorite: isFavorite,
            isDrm: false,
            captureTimeUs: captureUs,
            captureTimeSource: captureSource,
            displayTimeUs: displayUs,
            displayTimeSource: displaySource,
            modifiedAtUs: modifiedUs,
            addedAtUs: addedUs,
            pixelW: pixelWidth > 0 ? Int32(pixelWidth) : nil,
            pixelH: pixelHeight > 0 ? Int32(pixelHeight) : nil,
            orientation: nil,
            durationMs: durationMs,
            captureFpsMilli: nil,
            relativePath: nil,
            mimeType: nil,
            documentId: nil,
            originalDocumentId: nil,
            instanceId: nil,
            revisionStamp: revisionStamp,
            generationModified: nil,
            burstId: burstIdentifier,
            representsBurst: representsBurst,
            hasAdjustments: hasAdjustments,
            displayName: nil,
            sizeBytes: nil,
            cloudId: nil,
            availability: .available
        )
    }
}

extension DeviceAlbum {
    func toLocalScannedAlbum() -> LocalScannedAlbum {
        LocalScannedAlbum(
            albumKey: localIdentifier,
            platformKind: .ios,
            title: title,
            albumKind: kind.rawValue,
            relativePath: nil,
            bucketId: nil,
            isCloudShared: isCloudShared
        )
    }
}

extension IncrementalAlbumEvent {
    func toLocalIosAlbumEvent() -> LocalIosAlbumEvent {
        switch self {
        case .albumBegin(let album):
            return .albumBegin(album: album.toLocalScannedAlbum())
        case .albumMembersChunk(let albumIdentifier, let assetIdentifiers):
            return .albumMembersChunk(albumKey: albumIdentifier, iosLocalIds: assetIdentifiers)
        case .albumEnd(let albumIdentifier):
            return .albumEnd(albumKey: albumIdentifier)
        }
    }
}

struct IosSyncMetrics: Sendable {
    let mode: String
    let outcome: String
    let scannedAssets: Int
    let scannedAlbums: Int
    let albumMembershipEdges: Int
    let unseenMarked: UInt64
    let visibilityEpoch: Int64
    let evictedPreviews: Bool
    let checkpointAdvanced: Bool
    let totalMs: Double
    let rustAssetsMs: Double
    let rustAlbumsMs: Double
    let rustCompleteMs: Double
}

actor IosLocalGallerySync {
    private let store: RustLocalGalleryStore
    private let library: DeviceMediaLibrary
    private let options: LibraryScanOptions
    private let scopeKey: String

    init(
        store: RustLocalGalleryStore,
        library: DeviceMediaLibrary = .shared,
        options: LibraryScanOptions = IosLocalGalleryConstants.defaultScanOptions,
        scopeKey: String = IosLocalGalleryConstants.scopeKey
    ) {
        self.store = store
        self.library = library
        self.options = options
        self.scopeKey = scopeKey
    }

    func handlePermissionNarrowedOrRevoked() throws -> Int64 {
        let epoch = try store.notifyPermissionNarrowed(
            scopeKey: scopeKey, nowUs: nowEpochMicros())
        library.clearCaches()
        return epoch
    }

    func sync(forceFull: Bool = false) async throws -> IosSyncMetrics {
        let state = library.permissions.currentState()
        guard state.permissions.canRead else {
            let epoch = try handlePermissionNarrowedOrRevoked()
            return IosSyncMetrics(
                mode: "none",
                outcome: "access_lost(\(state.permissions.readAccess.rawValue))",
                scannedAssets: 0,
                scannedAlbums: 0,
                albumMembershipEdges: 0,
                unseenMarked: 0,
                visibilityEpoch: epoch,
                evictedPreviews: true,
                checkpointAdvanced: false,
                totalMs: 0,
                rustAssetsMs: 0,
                rustAlbumsMs: 0,
                rustCompleteMs: 0
            )
        }

        if !forceFull,
            state.permissions.readAccess == .full,
            let scope = try store.scopeState(scopeKey: scopeKey),
            let blob = scope.checkpointBlob,
            let checkpoint = try? LibraryScanCheckpoint.decode(from: blob),
            checkpoint.matchesOptions(options)
        {
            if let incremental = try await runIncrementalScan(since: checkpoint) {
                return incremental
            }
        }

        return try await runFullScan()
    }

    private func runIncrementalScan(since checkpoint: LibraryScanCheckpoint) async throws
        -> IosSyncMetrics?
    {
        let start = ContinuousClock.now
        let ticket = try store.beginScan(
            scopeKey: scopeKey,
            scanId: UUID().uuidString,
            kind: .incremental,
            mediaStoreVersion: nil,
            nowUs: nowEpochMicros()
        )
        let stats = BatchTimingAccumulator()
        let storeRef = store

        let outcome: IncrementalScanOutcome
        do {
            outcome = try await library.scanner.scanIncremental(
                since: checkpoint,
                options: options
            ) { batch in
                let batchStart = ContinuousClock.now
                let fallbackUs = nowEpochMicros()
                let encodedCheckpoint = try batch.checkpoint?.encoded()
                let mapped = LocalIosIncrementalBatch(
                    upsertedAssets: batch.upsertedAssets.map {
                        $0.toLocalScannedAsset(firstSeenFallbackUs: fallbackUs)
                    },
                    deletedAssetIds: batch.deletedAssetIdentifiers,
                    unavailableAssetIds: batch.unavailableAssetIdentifiers,
                    albumEvents: batch.albumEvents.map { $0.toLocalIosAlbumEvent() },
                    deletedAlbumKeys: batch.deletedAlbumIdentifiers,
                    checkpointBlob: encodedCheckpoint
                )
                _ = try storeRef.applyIosIncrementalBatch(ticket: ticket, batch: mapped)
                stats.recordAssets(
                    count: batch.upsertedAssets.count,
                    duration: batchStart.duration(to: .now)
                )
            }
        } catch LocalStoreError.StaleScan {
            library.clearCaches()
            return nil
        }

        let completeStart = ContinuousClock.now
        switch outcome {
        case .upToDate(let latest):
            let report = try store.completeScan(
                ticket: ticket,
                outcome: .incrementalApplied(
                    checkpointBlob: try latest.encoded(),
                    mediaStoreVersion: nil,
                    completedAtUs: nowEpochMicros()
                )
            )
            let snap = stats.snapshot()
            return IosSyncMetrics(
                mode: "incremental",
                outcome: "up_to_date",
                scannedAssets: snap.assets,
                scannedAlbums: snap.albums,
                albumMembershipEdges: snap.edges,
                unseenMarked: report.unseenMarked,
                visibilityEpoch: report.visibilityEpoch,
                evictedPreviews: report.evictPreviews,
                checkpointAdvanced: report.checkpointAdvanced,
                totalMs: durationMs(start.duration(to: .now)),
                rustAssetsMs: snap.rustAssetsMs,
                rustAlbumsMs: snap.rustAlbumsMs,
                rustCompleteMs: durationMs(completeStart.duration(to: .now))
            )

        case .applied(let latest, let batchCount):
            let report = try store.completeScan(
                ticket: ticket,
                outcome: .incrementalApplied(
                    checkpointBlob: try latest.encoded(),
                    mediaStoreVersion: nil,
                    completedAtUs: nowEpochMicros()
                )
            )
            let snap = stats.snapshot()
            return IosSyncMetrics(
                mode: "incremental",
                outcome: "applied(batches=\(batchCount))",
                scannedAssets: snap.assets,
                scannedAlbums: snap.albums,
                albumMembershipEdges: snap.edges,
                unseenMarked: report.unseenMarked,
                visibilityEpoch: report.visibilityEpoch,
                evictedPreviews: report.evictPreviews,
                checkpointAdvanced: report.checkpointAdvanced,
                totalMs: durationMs(start.duration(to: .now)),
                rustAssetsMs: snap.rustAssetsMs,
                rustAlbumsMs: snap.rustAlbumsMs,
                rustCompleteMs: durationMs(completeStart.duration(to: .now))
            )

        case .accessLost(let readAccess):
            let report = try store.completeScan(
                ticket: ticket,
                outcome: .accessLost(completedAtUs: nowEpochMicros())
            )
            if report.evictPreviews { library.clearCaches() }
            let snap = stats.snapshot()
            return IosSyncMetrics(
                mode: "incremental",
                outcome: "access_lost(\(readAccess.rawValue))",
                scannedAssets: snap.assets,
                scannedAlbums: snap.albums,
                albumMembershipEdges: snap.edges,
                unseenMarked: report.unseenMarked,
                visibilityEpoch: report.visibilityEpoch,
                evictedPreviews: report.evictPreviews,
                checkpointAdvanced: report.checkpointAdvanced,
                totalMs: durationMs(start.duration(to: .now)),
                rustAssetsMs: snap.rustAssetsMs,
                rustAlbumsMs: snap.rustAlbumsMs,
                rustCompleteMs: durationMs(completeStart.duration(to: .now))
            )

        case .requiresFullRescan(let reason):
            let completionOutcome: LocalScanCompletionOutcome
            switch reason {
            case .permissionChangedMidScan, .visibilityChangedMidScan,
                .limitedAccessRequiresFullReconciliation:
                completionOutcome = .invalidatedPermissionOrVisibility(
                    completedAtUs: nowEpochMicros())
            case .tokenExpired, .changeDetailsUnavailable, .scopeChanged,
                .optionsChanged, .invalidCheckpoint:
                completionOutcome = .invalidatedTransient(
                    volumeOffline: false, completedAtUs: nowEpochMicros())
            }
            let report = try store.completeScan(ticket: ticket, outcome: completionOutcome)
            if report.evictPreviews { library.clearCaches() }
            return nil
        }
    }

    private func runFullScan() async throws -> IosSyncMetrics {
        let start = ContinuousClock.now
        let ticket = try store.beginScan(
            scopeKey: scopeKey,
            scanId: UUID().uuidString,
            kind: .full,
            mediaStoreVersion: nil,
            nowUs: nowEpochMicros()
        )
        let stats = BatchTimingAccumulator()
        let storeRef = store

        let outcome: FullScanOutcome
        do {
            outcome = try await library.scanner.scanFull(options: options) { batch in
                switch batch {
                case .assets(_, let items):
                    let t0 = ContinuousClock.now
                    let fallbackUs = nowEpochMicros()
                    let mapped = items.map {
                        $0.toLocalScannedAsset(firstSeenFallbackUs: fallbackUs)
                    }
                    _ = try storeRef.applyAssetBatch(ticket: ticket, assets: mapped)
                    stats.recordAssets(count: items.count, duration: t0.duration(to: .now))

                case .albumBegin(_, let album):
                    let t0 = ContinuousClock.now
                    try storeRef.applyIosAlbumEvent(
                        ticket: ticket, event: .albumBegin(album: album.toLocalScannedAlbum()))
                    stats.recordAlbumBegin(duration: t0.duration(to: .now))

                case .albumMembersChunk(_, let albumId, let memberIds):
                    let t0 = ContinuousClock.now
                    try storeRef.applyIosAlbumEvent(
                        ticket: ticket,
                        event: .albumMembersChunk(albumKey: albumId, iosLocalIds: memberIds))
                    stats.recordAlbumEdges(count: memberIds.count, duration: t0.duration(to: .now))

                case .albumEnd(_, let albumId):
                    let t0 = ContinuousClock.now
                    try storeRef.applyIosAlbumEvent(
                        ticket: ticket, event: .albumEnd(albumKey: albumId))
                    stats.recordAlbumEnd(duration: t0.duration(to: .now))
                }
            }
        } catch LocalStoreError.StaleScan {
            library.clearCaches()
            let currentEpoch =
                (try? store.scopeState(scopeKey: scopeKey)?.visibilityEpoch)
                ?? ticket.visibilityEpoch
            let snap = stats.snapshot()
            return IosSyncMetrics(
                mode: "full",
                outcome: "stale_scan",
                scannedAssets: snap.assets,
                scannedAlbums: snap.albums,
                albumMembershipEdges: snap.edges,
                unseenMarked: 0,
                visibilityEpoch: currentEpoch,
                evictedPreviews: true,
                checkpointAdvanced: false,
                totalMs: durationMs(start.duration(to: .now)),
                rustAssetsMs: snap.rustAssetsMs,
                rustAlbumsMs: snap.rustAlbumsMs,
                rustCompleteMs: 0
            )
        }

        let completeStart = ContinuousClock.now
        switch outcome {
        case .completed(_, let checkpoint, let unseenPolicy, let scannedAssets, let scannedAlbums):
            let mappedPolicy: LocalUnseenPolicy =
                unseenPolicy == .markDeletedOrHidden ? .markDeletedOrHidden : .markAccessLost
            let report = try store.completeScan(
                ticket: ticket,
                outcome: .fullCompleted(
                    checkpointBlob: try checkpoint.encoded(),
                    unseenPolicy: mappedPolicy,
                    mediaStoreVersion: nil,
                    androidAlbums: [],
                    completedAtUs: nowEpochMicros()
                )
            )
            let snap = stats.snapshot()
            return IosSyncMetrics(
                mode: "full",
                outcome: "completed",
                scannedAssets: scannedAssets,
                scannedAlbums: scannedAlbums,
                albumMembershipEdges: snap.edges,
                unseenMarked: report.unseenMarked,
                visibilityEpoch: report.visibilityEpoch,
                evictedPreviews: report.evictPreviews,
                checkpointAdvanced: report.checkpointAdvanced,
                totalMs: durationMs(start.duration(to: .now)),
                rustAssetsMs: snap.rustAssetsMs,
                rustAlbumsMs: snap.rustAlbumsMs,
                rustCompleteMs: durationMs(completeStart.duration(to: .now))
            )

        case .accessLost(_, let readAccess):
            let report = try store.completeScan(
                ticket: ticket,
                outcome: .accessLost(completedAtUs: nowEpochMicros())
            )
            if report.evictPreviews { library.clearCaches() }
            let snap = stats.snapshot()
            return IosSyncMetrics(
                mode: "full",
                outcome: "access_lost(\(readAccess.rawValue))",
                scannedAssets: snap.assets,
                scannedAlbums: snap.albums,
                albumMembershipEdges: snap.edges,
                unseenMarked: report.unseenMarked,
                visibilityEpoch: report.visibilityEpoch,
                evictedPreviews: report.evictPreviews,
                checkpointAdvanced: report.checkpointAdvanced,
                totalMs: durationMs(start.duration(to: .now)),
                rustAssetsMs: snap.rustAssetsMs,
                rustAlbumsMs: snap.rustAlbumsMs,
                rustCompleteMs: durationMs(completeStart.duration(to: .now))
            )

        case .invalidated(_, let reason):
            let report = try store.completeScan(
                ticket: ticket,
                outcome: .invalidatedPermissionOrVisibility(completedAtUs: nowEpochMicros())
            )
            if report.evictPreviews { library.clearCaches() }
            let snap = stats.snapshot()
            return IosSyncMetrics(
                mode: "full",
                outcome: "invalidated(\(reason.rawValue))",
                scannedAssets: snap.assets,
                scannedAlbums: snap.albums,
                albumMembershipEdges: snap.edges,
                unseenMarked: report.unseenMarked,
                visibilityEpoch: report.visibilityEpoch,
                evictedPreviews: report.evictPreviews,
                checkpointAdvanced: report.checkpointAdvanced,
                totalMs: durationMs(start.duration(to: .now)),
                rustAssetsMs: snap.rustAssetsMs,
                rustAlbumsMs: snap.rustAlbumsMs,
                rustCompleteMs: durationMs(completeStart.duration(to: .now))
            )
        }
    }
}

private final class BatchTimingAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var assets = 0
    private var albums = 0
    private var edges = 0
    private var rustAssetsMs: Double = 0
    private var rustAlbumsMs: Double = 0

    func recordAssets(count: Int, duration: Duration) {
        lock.lock()
        assets += count
        rustAssetsMs += durationMs(duration)
        lock.unlock()
    }

    func recordAlbumBegin(duration: Duration) {
        lock.lock()
        albums += 1
        rustAlbumsMs += durationMs(duration)
        lock.unlock()
    }

    func recordAlbumEdges(count: Int, duration: Duration) {
        lock.lock()
        edges += count
        rustAlbumsMs += durationMs(duration)
        lock.unlock()
    }

    func recordAlbumEnd(duration: Duration) {
        lock.lock()
        rustAlbumsMs += durationMs(duration)
        lock.unlock()
    }

    func snapshot() -> (
        assets: Int, albums: Int, edges: Int, rustAssetsMs: Double, rustAlbumsMs: Double
    ) {
        lock.lock()
        defer { lock.unlock() }
        return (assets, albums, edges, rustAssetsMs, rustAlbumsMs)
    }
}

func durationMs(_ duration: Duration) -> Double {
    let comps = duration.components
    return Double(comps.seconds) * 1_000.0 + Double(comps.attoseconds) / 1e15
}
