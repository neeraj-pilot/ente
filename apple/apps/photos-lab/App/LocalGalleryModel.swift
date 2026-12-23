import EnteAccounts
import EnteDeviceMedia
import Foundation

@MainActor
final class LocalGalleryModel: ObservableObject {
    @Published private(set) var readAccess: MediaReadAccess
    @Published private(set) var items: [LocalVisibleAsset] = []
    @Published private(set) var albums: [LocalDeviceAlbumSummary] = []
    @Published private(set) var isSyncing = false
    @Published private(set) var lastSync: IosSyncMetrics?
    @Published private(set) var errorMessage: String?

    let library: DeviceMediaLibrary
    private var store: RustLocalGalleryStore?
    private var syncEngine: IosLocalGallerySync?
    private var nextCursor: LocalTimelineCursor?
    private var lastObservedVisibilityRevision: UInt64
    private var observerTask: Task<Void, Never>?

    init(library: DeviceMediaLibrary = .shared) {
        self.library = library
        let initial = library.permissions.currentState()
        self.readAccess = initial.permissions.readAccess
        self.lastObservedVisibilityRevision = initial.visibilityRevision
        reopenStore()
    }

    deinit {
        observerTask?.cancel()
    }

    func startObserving() {
        guard observerTask == nil else { return }
        observerTask = Task { [weak self] in
            guard let self else { return }
            _ = try? await library.staging.reclaimPriorRunsOnce()
            for await signal in library.observer.changes() {
                if Task.isCancelled { break }
                await self.handleVisibilityUpdate(
                    access: signal.readAccess,
                    visibilityRevision: signal.visibilityRevision,
                    triggerSync: true
                )
            }
        }
    }

    func handleForegroundResume() {
        let state = library.refreshOnForegroundResume()
        Task {
            await handleVisibilityUpdate(
                access: state.permissions.readAccess,
                visibilityRevision: state.visibilityRevision,
                triggerSync: state.permissions.canRead
            )
        }
    }

    func requestAccessAndSync() async {
        let perms = await library.permissions.requestReadWritePermission()
        let state = library.permissions.currentState()
        readAccess = perms.readAccess
        lastObservedVisibilityRevision = state.visibilityRevision
        if perms.canRead {
            await syncNow(forceFull: false)
        }
    }

    func openSettings() async {
        _ = await library.permissions.openAppSettings()
    }

    func syncNow(forceFull: Bool = false) async {
        guard !isSyncing else { return }
        if syncEngine == nil { reopenStore() }
        guard let syncEngine else { return }
        isSyncing = true
        errorMessage = nil
        defer { isSyncing = false }

        do {
            let metrics = try await syncEngine.sync(forceFull: forceFull)
            lastSync = metrics
            reloadVisiblePage()
        } catch {
            errorMessage = String(describing: error)
        }
    }

    func loadMoreIfNeeded(currentItem: LocalVisibleAsset) {
        guard let last = items.last, last.sourceId == currentItem.sourceId,
            let cursor = nextCursor, let store
        else { return }
        do {
            let page = try store.queryVisiblePage(scopeKey: nil, cursor: cursor, limit: 120)
            items.append(contentsOf: page.items)
            nextCursor = page.nextCursor
        } catch {
            errorMessage = String(describing: error)
        }
    }

    func isAssetStillVisible(_ asset: LocalVisibleAsset) -> Bool {
        guard let store else { return false }
        return
            (try? store.checkAssetVisible(
                sourceId: asset.sourceId, expectedVisibilityEpoch: asset.visibilityEpoch
            )) ?? false
    }

    private func reopenStore() {
        do {
            let opened = try LocalGalleryRoots.openLocalGalleryStore()
            self.store = opened
            self.syncEngine = IosLocalGallerySync(store: opened, library: library)
            reloadVisiblePage()
        } catch {
            self.errorMessage = String(describing: error)
        }
    }

    private func reloadVisiblePage() {
        guard let store else { return }
        do {
            let page = try store.queryVisiblePage(scopeKey: nil, cursor: nil, limit: 120)
            items = page.items
            nextCursor = page.nextCursor
            albums = try store.listAlbums(scopeKey: nil)
        } catch {
            errorMessage = String(describing: error)
        }
    }

    private func handleVisibilityUpdate(
        access: MediaReadAccess,
        visibilityRevision: UInt64,
        triggerSync: Bool
    ) async {
        let accessChanged = access != readAccess
        let revisionChanged = visibilityRevision != lastObservedVisibilityRevision
        let narrowed =
            !access.canRead || (readAccess == .full && access == .limited)
            || (access == .limited && revisionChanged)
        readAccess = access
        lastObservedVisibilityRevision = visibilityRevision

        if narrowed, let syncEngine {
            _ = try? await syncEngine.handlePermissionNarrowedOrRevoked()
            items = []
            albums = []
            nextCursor = nil
        }
        if triggerSync && access.canRead && (accessChanged || revisionChanged || !items.isEmpty) {
            await syncNow(forceFull: narrowed)
        }
    }
}
