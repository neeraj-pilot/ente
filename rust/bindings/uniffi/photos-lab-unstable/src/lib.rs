uniffi::setup_scaffolding!("photos_lab_unstable");
accounts::uniffi_reexport_scaffolding!();

use std::sync::{Arc, Once};

use ente_photos_store_unstable::{self as store, LocalGalleryStore};

static PANIC_HOOK: Once = Once::new();

/// Installs an app-local panic hook that aborts directly on the panicking thread
/// so native crash handlers capture symbolicated Rust frames with zero panic text
/// crossing the UniFFI boundary.
#[uniffi::export]
pub fn install_abort_panic_hook() {
    PANIC_HOOK.call_once(|| {
        std::panic::set_hook(Box::new(|_| {
            std::process::abort();
        }));
    });
}

/// Cross-component binding entry proving `accounts::RustLoginStore` can be shared
/// in-process inside the single Photos Lab native binary.
#[uniffi::export]
pub fn selected_login_id(
    store: Arc<accounts::RustLoginStore>,
) -> Result<Option<String>, LocalStoreError> {
    let snapshot = store
        .inner()
        .snapshot()
        .map_err(|_| LocalStoreError::AccountStore)?;
    Ok(snapshot.selected.map(|id| id.to_string()))
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum LocalStoreError {
    #[error("Storage error")]
    Storage,
    #[error("Local store lock poisoned")]
    LockPoisoned,
    #[error("Local store schema reset required")]
    SchemaResetRequired,
    #[error("Stale scan or visibility epoch")]
    StaleScan,
    #[error("Invalid scan asset locator")]
    InvalidLocator,
    #[error("Local store identity mismatch")]
    StoreIdMismatch,
    #[error("Local store cursor ahead of store")]
    CursorAheadOfStore,
    #[error("Account store error")]
    AccountStore,
}

impl From<store::Error> for LocalStoreError {
    fn from(err: store::Error) -> Self {
        match err {
            store::Error::Sqlite(_) | store::Error::Io(_) => Self::Storage,
            store::Error::LockPoisoned => Self::LockPoisoned,
            store::Error::SchemaResetRequired { .. } => Self::SchemaResetRequired,
            store::Error::StaleScan { .. } => Self::StaleScan,
            store::Error::InvalidLocator(_) => Self::InvalidLocator,
            store::Error::StoreIdMismatch { .. } => Self::StoreIdMismatch,
            store::Error::CursorAheadOfStore { .. } => Self::CursorAheadOfStore,
        }
    }
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum LocalPlatformKind {
    Ios,
    Android,
}

impl From<LocalPlatformKind> for store::PlatformKind {
    fn from(v: LocalPlatformKind) -> Self {
        match v {
            LocalPlatformKind::Ios => Self::Ios,
            LocalPlatformKind::Android => Self::Android,
        }
    }
}

impl From<store::PlatformKind> for LocalPlatformKind {
    fn from(v: store::PlatformKind) -> Self {
        match v {
            store::PlatformKind::Ios => Self::Ios,
            store::PlatformKind::Android => Self::Android,
        }
    }
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum LocalMediaType {
    Other,
    Image,
    Video,
    LivePhoto,
}

impl From<LocalMediaType> for store::MediaType {
    fn from(v: LocalMediaType) -> Self {
        match v {
            LocalMediaType::Other => Self::Other,
            LocalMediaType::Image => Self::Image,
            LocalMediaType::Video => Self::Video,
            LocalMediaType::LivePhoto => Self::LivePhoto,
        }
    }
}

impl From<store::MediaType> for LocalMediaType {
    fn from(v: store::MediaType) -> Self {
        match v {
            store::MediaType::Other => Self::Other,
            store::MediaType::Image => Self::Image,
            store::MediaType::Video => Self::Video,
            store::MediaType::LivePhoto => Self::LivePhoto,
        }
    }
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum LocalPlaybackStyle {
    Unknown,
    Image,
    ImageAnimated,
    LivePhoto,
    Video,
    VideoLooping,
    Unsupported,
}

impl From<LocalPlaybackStyle> for store::PlaybackStyle {
    fn from(v: LocalPlaybackStyle) -> Self {
        match v {
            LocalPlaybackStyle::Unknown => Self::Unknown,
            LocalPlaybackStyle::Image => Self::Image,
            LocalPlaybackStyle::ImageAnimated => Self::ImageAnimated,
            LocalPlaybackStyle::LivePhoto => Self::LivePhoto,
            LocalPlaybackStyle::Video => Self::Video,
            LocalPlaybackStyle::VideoLooping => Self::VideoLooping,
            LocalPlaybackStyle::Unsupported => Self::Unsupported,
        }
    }
}

impl From<store::PlaybackStyle> for LocalPlaybackStyle {
    fn from(v: store::PlaybackStyle) -> Self {
        match v {
            store::PlaybackStyle::Unknown => Self::Unknown,
            store::PlaybackStyle::Image => Self::Image,
            store::PlaybackStyle::ImageAnimated => Self::ImageAnimated,
            store::PlaybackStyle::LivePhoto => Self::LivePhoto,
            store::PlaybackStyle::Video => Self::Video,
            store::PlaybackStyle::VideoLooping => Self::VideoLooping,
            store::PlaybackStyle::Unsupported => Self::Unsupported,
        }
    }
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum LocalAssetAvailability {
    Available,
    LimitedUnseen,
    DeletedOrHidden,
    TrashedOnDevice,
    PendingOnDevice,
    VolumeOffline,
}

impl From<LocalAssetAvailability> for store::AssetAvailability {
    fn from(v: LocalAssetAvailability) -> Self {
        match v {
            LocalAssetAvailability::Available => Self::Available,
            LocalAssetAvailability::LimitedUnseen => Self::LimitedUnseen,
            LocalAssetAvailability::DeletedOrHidden => Self::DeletedOrHidden,
            LocalAssetAvailability::TrashedOnDevice => Self::TrashedOnDevice,
            LocalAssetAvailability::PendingOnDevice => Self::PendingOnDevice,
            LocalAssetAvailability::VolumeOffline => Self::VolumeOffline,
        }
    }
}

impl From<store::AssetAvailability> for LocalAssetAvailability {
    fn from(v: store::AssetAvailability) -> Self {
        match v {
            store::AssetAvailability::Available => Self::Available,
            store::AssetAvailability::LimitedUnseen => Self::LimitedUnseen,
            store::AssetAvailability::DeletedOrHidden => Self::DeletedOrHidden,
            store::AssetAvailability::TrashedOnDevice => Self::TrashedOnDevice,
            store::AssetAvailability::PendingOnDevice => Self::PendingOnDevice,
            store::AssetAvailability::VolumeOffline => Self::VolumeOffline,
        }
    }
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum LocalCaptureTimeSource {
    OsCapture,
    ExifDto,
    None,
}

impl From<LocalCaptureTimeSource> for store::CaptureTimeSource {
    fn from(v: LocalCaptureTimeSource) -> Self {
        match v {
            LocalCaptureTimeSource::OsCapture => Self::OsCapture,
            LocalCaptureTimeSource::ExifDto => Self::ExifDto,
            LocalCaptureTimeSource::None => Self::None,
        }
    }
}

impl From<store::CaptureTimeSource> for LocalCaptureTimeSource {
    fn from(v: store::CaptureTimeSource) -> Self {
        match v {
            store::CaptureTimeSource::OsCapture => Self::OsCapture,
            store::CaptureTimeSource::ExifDto => Self::ExifDto,
            store::CaptureTimeSource::None => Self::None,
        }
    }
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum LocalDisplayTimeSource {
    Capture,
    Modified,
    Added,
    FirstSeen,
}

impl From<LocalDisplayTimeSource> for store::DisplayTimeSource {
    fn from(v: LocalDisplayTimeSource) -> Self {
        match v {
            LocalDisplayTimeSource::Capture => Self::Capture,
            LocalDisplayTimeSource::Modified => Self::Modified,
            LocalDisplayTimeSource::Added => Self::Added,
            LocalDisplayTimeSource::FirstSeen => Self::FirstSeen,
        }
    }
}

impl From<store::DisplayTimeSource> for LocalDisplayTimeSource {
    fn from(v: store::DisplayTimeSource) -> Self {
        match v {
            store::DisplayTimeSource::Capture => Self::Capture,
            store::DisplayTimeSource::Modified => Self::Modified,
            store::DisplayTimeSource::Added => Self::Added,
            store::DisplayTimeSource::FirstSeen => Self::FirstSeen,
        }
    }
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum LocalScanKind {
    Full,
    Incremental,
    IdentitySweep,
}

impl From<LocalScanKind> for store::ScanKind {
    fn from(v: LocalScanKind) -> Self {
        match v {
            LocalScanKind::Full => Self::Full,
            LocalScanKind::Incremental => Self::Incremental,
            LocalScanKind::IdentitySweep => Self::IdentitySweep,
        }
    }
}

impl From<store::ScanKind> for LocalScanKind {
    fn from(v: store::ScanKind) -> Self {
        match v {
            store::ScanKind::Full => Self::Full,
            store::ScanKind::Incremental => Self::Incremental,
            store::ScanKind::IdentitySweep => Self::IdentitySweep,
        }
    }
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum LocalUnseenPolicy {
    MarkDeletedOrHidden,
    MarkAccessLost,
}

impl From<LocalUnseenPolicy> for store::UnseenPolicy {
    fn from(v: LocalUnseenPolicy) -> Self {
        match v {
            LocalUnseenPolicy::MarkDeletedOrHidden => Self::MarkDeletedOrHidden,
            LocalUnseenPolicy::MarkAccessLost => Self::MarkAccessLost,
        }
    }
}

#[derive(uniffi::Record)]
pub struct LocalStoreIdentity {
    pub store_id: String,
    pub schema_version: i64,
}

#[derive(uniffi::Record)]
pub struct LocalScopeState {
    pub scope_key: String,
    pub library_epoch: i64,
    pub visibility_epoch: i64,
    pub media_store_version: Option<String>,
    pub checkpoint_blob: Option<Vec<u8>>,
    pub active_scan_id: Option<String>,
    pub last_full_reconcile_at: Option<i64>,
}

#[derive(uniffi::Record)]
pub struct LocalScanTicket {
    pub scope_key: String,
    pub scan_id: String,
    pub kind: LocalScanKind,
    pub library_epoch: i64,
    pub visibility_epoch: i64,
    pub media_store_version_changed: bool,
}

impl From<store::ScanTicket> for LocalScanTicket {
    fn from(v: store::ScanTicket) -> Self {
        Self {
            scope_key: v.scope_key,
            scan_id: v.scan_id,
            kind: v.kind.into(),
            library_epoch: v.library_epoch,
            visibility_epoch: v.visibility_epoch,
            media_store_version_changed: v.media_store_version_changed,
        }
    }
}

impl From<&LocalScanTicket> for store::ScanTicket {
    fn from(v: &LocalScanTicket) -> Self {
        Self {
            scope_key: v.scope_key.clone(),
            scan_id: v.scan_id.clone(),
            kind: v.kind.into(),
            library_epoch: v.library_epoch,
            visibility_epoch: v.visibility_epoch,
            media_store_version_changed: v.media_store_version_changed,
        }
    }
}

#[derive(uniffi::Record)]
pub struct LocalAndroidIdentity {
    pub volume_name: String,
    pub media_store_id: i64,
    pub generation_added: i64,
}

impl From<LocalAndroidIdentity> for store::AndroidIdentity {
    fn from(v: LocalAndroidIdentity) -> Self {
        Self {
            volume_name: v.volume_name,
            media_store_id: v.media_store_id,
            generation_added: v.generation_added,
        }
    }
}

impl From<store::AndroidIdentity> for LocalAndroidIdentity {
    fn from(v: store::AndroidIdentity) -> Self {
        Self {
            volume_name: v.volume_name,
            media_store_id: v.media_store_id,
            generation_added: v.generation_added,
        }
    }
}

#[derive(uniffi::Record)]
pub struct LocalAndroidLiveIdentity {
    pub media_store_id: i64,
    pub generation_added: i64,
}

impl From<LocalAndroidLiveIdentity> for store::AndroidLiveIdentity {
    fn from(v: LocalAndroidLiveIdentity) -> Self {
        Self {
            media_store_id: v.media_store_id,
            generation_added: v.generation_added,
        }
    }
}

#[derive(uniffi::Record)]
pub struct LocalScannedAsset {
    pub platform_kind: LocalPlatformKind,
    pub ios_local_id: Option<String>,
    pub android_identity: Option<LocalAndroidIdentity>,
    pub media_type: LocalMediaType,
    pub subtypes_mask: i64,
    pub playback_style: LocalPlaybackStyle,
    pub source_type: i64,
    pub is_icloud_shared: bool,
    pub is_hidden: bool,
    pub is_favorite: bool,
    pub is_drm: bool,
    pub capture_time_us: Option<i64>,
    pub capture_time_source: LocalCaptureTimeSource,
    pub display_time_us: i64,
    pub display_time_source: LocalDisplayTimeSource,
    pub modified_at_us: Option<i64>,
    pub added_at_us: Option<i64>,
    pub pixel_w: Option<i32>,
    pub pixel_h: Option<i32>,
    pub orientation: Option<i32>,
    pub duration_ms: Option<i64>,
    pub capture_fps_milli: Option<i32>,
    pub relative_path: Option<String>,
    pub mime_type: Option<String>,
    pub document_id: Option<String>,
    pub original_document_id: Option<String>,
    pub instance_id: Option<String>,
    pub revision_stamp: Option<String>,
    pub generation_modified: Option<i64>,
    pub burst_id: Option<String>,
    pub represents_burst: bool,
    pub has_adjustments: bool,
    pub display_name: Option<String>,
    pub size_bytes: Option<i64>,
    pub cloud_id: Option<String>,
    pub availability: LocalAssetAvailability,
}

impl From<LocalScannedAsset> for store::ScannedAsset {
    fn from(v: LocalScannedAsset) -> Self {
        Self {
            platform_kind: v.platform_kind.into(),
            ios_local_id: v.ios_local_id,
            android_identity: v.android_identity.map(Into::into),
            media_type: v.media_type.into(),
            subtypes_mask: v.subtypes_mask,
            playback_style: v.playback_style.into(),
            source_type: v.source_type,
            is_icloud_shared: v.is_icloud_shared,
            is_hidden: v.is_hidden,
            is_favorite: v.is_favorite,
            is_drm: v.is_drm,
            capture_time_us: v.capture_time_us,
            capture_time_source: v.capture_time_source.into(),
            display_time_us: v.display_time_us,
            display_time_source: v.display_time_source.into(),
            modified_at_us: v.modified_at_us,
            added_at_us: v.added_at_us,
            pixel_w: v.pixel_w,
            pixel_h: v.pixel_h,
            orientation: v.orientation,
            duration_ms: v.duration_ms,
            capture_fps_milli: v.capture_fps_milli,
            relative_path: v.relative_path,
            mime_type: v.mime_type,
            document_id: v.document_id,
            original_document_id: v.original_document_id,
            instance_id: v.instance_id,
            revision_stamp: v.revision_stamp,
            generation_modified: v.generation_modified,
            burst_id: v.burst_id,
            represents_burst: v.represents_burst,
            has_adjustments: v.has_adjustments,
            display_name: v.display_name,
            size_bytes: v.size_bytes,
            cloud_id: v.cloud_id,
            availability: v.availability.into(),
        }
    }
}

#[derive(uniffi::Record)]
pub struct LocalScannedAlbum {
    pub album_key: String,
    pub platform_kind: LocalPlatformKind,
    pub title: String,
    pub album_kind: String,
    pub relative_path: Option<String>,
    pub bucket_id: Option<String>,
    pub is_cloud_shared: bool,
}

impl From<LocalScannedAlbum> for store::ScannedAlbum {
    fn from(v: LocalScannedAlbum) -> Self {
        Self {
            album_key: v.album_key,
            platform_kind: v.platform_kind.into(),
            title: v.title,
            album_kind: v.album_kind,
            relative_path: v.relative_path,
            bucket_id: v.bucket_id,
            is_cloud_shared: v.is_cloud_shared,
        }
    }
}

#[derive(uniffi::Enum)]
pub enum LocalIosAlbumEvent {
    AlbumBegin {
        album: LocalScannedAlbum,
    },
    AlbumMembersChunk {
        album_key: String,
        ios_local_ids: Vec<String>,
    },
    AlbumEnd {
        album_key: String,
    },
}

impl From<LocalIosAlbumEvent> for store::IosAlbumEvent {
    fn from(v: LocalIosAlbumEvent) -> Self {
        match v {
            LocalIosAlbumEvent::AlbumBegin { album } => Self::AlbumBegin {
                album: album.into(),
            },
            LocalIosAlbumEvent::AlbumMembersChunk {
                album_key,
                ios_local_ids,
            } => Self::AlbumMembersChunk {
                album_key,
                ios_local_ids,
            },
            LocalIosAlbumEvent::AlbumEnd { album_key } => Self::AlbumEnd { album_key },
        }
    }
}

#[derive(uniffi::Record)]
pub struct LocalIosIncrementalBatch {
    pub upserted_assets: Vec<LocalScannedAsset>,
    pub deleted_asset_ids: Vec<String>,
    pub unavailable_asset_ids: Vec<String>,
    pub album_events: Vec<LocalIosAlbumEvent>,
    pub deleted_album_keys: Vec<String>,
    pub checkpoint_blob: Option<Vec<u8>>,
}

impl From<LocalIosIncrementalBatch> for store::IosIncrementalBatch {
    fn from(v: LocalIosIncrementalBatch) -> Self {
        Self {
            upserted_assets: v.upserted_assets.into_iter().map(Into::into).collect(),
            deleted_asset_ids: v.deleted_asset_ids,
            unavailable_asset_ids: v.unavailable_asset_ids,
            album_events: v.album_events.into_iter().map(Into::into).collect(),
            deleted_album_keys: v.deleted_album_keys,
            checkpoint_blob: v.checkpoint_blob,
        }
    }
}

#[derive(uniffi::Enum)]
pub enum LocalScanCompletionOutcome {
    FullCompleted {
        checkpoint_blob: Vec<u8>,
        unseen_policy: LocalUnseenPolicy,
        media_store_version: Option<String>,
        android_albums: Vec<LocalScannedAlbum>,
        completed_at_us: i64,
    },
    IncrementalApplied {
        checkpoint_blob: Vec<u8>,
        media_store_version: Option<String>,
        completed_at_us: i64,
    },
    AccessLost {
        completed_at_us: i64,
    },
    InvalidatedPermissionOrVisibility {
        completed_at_us: i64,
    },
    InvalidatedTransient {
        volume_offline: bool,
        completed_at_us: i64,
    },
}

impl From<LocalScanCompletionOutcome> for store::ScanCompletionOutcome {
    fn from(v: LocalScanCompletionOutcome) -> Self {
        match v {
            LocalScanCompletionOutcome::FullCompleted {
                checkpoint_blob,
                unseen_policy,
                media_store_version,
                android_albums,
                completed_at_us,
            } => Self::FullCompleted {
                checkpoint_blob,
                unseen_policy: unseen_policy.into(),
                media_store_version,
                android_albums: android_albums.into_iter().map(Into::into).collect(),
                completed_at_us,
            },
            LocalScanCompletionOutcome::IncrementalApplied {
                checkpoint_blob,
                media_store_version,
                completed_at_us,
            } => Self::IncrementalApplied {
                checkpoint_blob,
                media_store_version,
                completed_at_us,
            },
            LocalScanCompletionOutcome::AccessLost { completed_at_us } => {
                Self::AccessLost { completed_at_us }
            }
            LocalScanCompletionOutcome::InvalidatedPermissionOrVisibility { completed_at_us } => {
                Self::InvalidatedPermissionOrVisibility { completed_at_us }
            }
            LocalScanCompletionOutcome::InvalidatedTransient {
                volume_offline,
                completed_at_us,
            } => Self::InvalidatedTransient {
                volume_offline,
                completed_at_us,
            },
        }
    }
}

#[derive(uniffi::Record)]
pub struct LocalBatchApplyReport {
    pub upserted: u64,
    pub revived: u64,
    pub rematched: u64,
    pub deleted: u64,
    pub marked_unavailable: u64,
}

#[derive(uniffi::Record)]
pub struct LocalScanCompleteReport {
    pub unseen_marked: u64,
    pub visibility_epoch: i64,
    pub evict_previews: bool,
    pub checkpoint_advanced: bool,
}

#[derive(uniffi::Record)]
pub struct LocalTimelineCursor {
    pub display_time_us: i64,
    pub source_id: i64,
}

#[derive(uniffi::Record)]
pub struct LocalVisibleAsset {
    pub source_id: i64,
    pub scope_key: String,
    pub library_epoch: i64,
    pub visibility_epoch: i64,
    pub platform_kind: LocalPlatformKind,
    pub ios_local_id: Option<String>,
    pub android_identity: Option<LocalAndroidIdentity>,
    pub media_type: LocalMediaType,
    pub subtypes_mask: i64,
    pub playback_style: LocalPlaybackStyle,
    pub is_favorite: bool,
    pub is_drm: bool,
    pub capture_time_us: Option<i64>,
    pub capture_time_source: LocalCaptureTimeSource,
    pub display_time_us: i64,
    pub display_time_source: LocalDisplayTimeSource,
    pub pixel_w: Option<i32>,
    pub pixel_h: Option<i32>,
    pub duration_ms: Option<i64>,
    pub capture_fps_milli: Option<i32>,
    pub display_name: Option<String>,
    pub relative_path: Option<String>,
    pub mime_type: Option<String>,
    pub revision_stamp: Option<String>,
    pub burst_id: Option<String>,
    pub represents_burst: bool,
    pub has_adjustments: bool,
    pub original_document_id: Option<String>,
}

#[derive(uniffi::Record)]
pub struct LocalVisiblePage {
    pub items: Vec<LocalVisibleAsset>,
    pub next_cursor: Option<LocalTimelineCursor>,
}

#[derive(uniffi::Record)]
pub struct LocalDeviceAlbumSummary {
    pub album_key: String,
    pub scope_key: String,
    pub platform_kind: LocalPlatformKind,
    pub title: String,
    pub album_kind: String,
    pub relative_path: Option<String>,
    pub visible_count: u64,
    pub cover_source_id: Option<i64>,
}

#[derive(uniffi::Record)]
pub struct LocalLazyMetadataUpdate {
    pub display_name: Option<String>,
    pub size_bytes: Option<i64>,
    pub cloud_id: Option<String>,
    pub adjustment_hash: Option<String>,
    pub content_hash: Option<String>,
    pub image_hash: Option<String>,
    pub video_hash: Option<String>,
    pub hash_obs_gen: Option<i64>,
}

#[derive(uniffi::Object)]
pub struct RustLocalGalleryStore(LocalGalleryStore);

#[uniffi::export]
impl RustLocalGalleryStore {
    #[uniffi::constructor]
    pub fn open_or_reset(path: String) -> Result<Arc<Self>, LocalStoreError> {
        Ok(Arc::new(Self(LocalGalleryStore::open_or_reset(path)?)))
    }

    pub fn identity(&self) -> LocalStoreIdentity {
        let id = self.0.identity();
        LocalStoreIdentity {
            store_id: id.store_id,
            schema_version: id.schema_version,
        }
    }

    pub fn scope_state(
        &self,
        scope_key: String,
    ) -> Result<Option<LocalScopeState>, LocalStoreError> {
        Ok(self.0.scope_state(&scope_key)?.map(|s| LocalScopeState {
            scope_key: s.scope_key,
            library_epoch: s.library_epoch,
            visibility_epoch: s.visibility_epoch,
            media_store_version: s.media_store_version,
            checkpoint_blob: s.checkpoint_blob,
            active_scan_id: s.active_scan_id,
            last_full_reconcile_at: s.last_full_reconcile_at,
        }))
    }

    pub fn notify_permission_narrowed(
        &self,
        scope_key: String,
        now_us: i64,
    ) -> Result<i64, LocalStoreError> {
        Ok(self.0.notify_permission_narrowed(&scope_key, now_us)?)
    }

    pub fn begin_scan(
        &self,
        scope_key: String,
        scan_id: String,
        kind: LocalScanKind,
        media_store_version: Option<String>,
        now_us: i64,
    ) -> Result<LocalScanTicket, LocalStoreError> {
        let ticket = self.0.begin_scan(
            &scope_key,
            &scan_id,
            kind.into(),
            media_store_version.as_deref(),
            now_us,
        )?;
        Ok(ticket.into())
    }

    pub fn apply_asset_batch(
        &self,
        ticket: LocalScanTicket,
        assets: Vec<LocalScannedAsset>,
    ) -> Result<LocalBatchApplyReport, LocalStoreError> {
        let core_ticket = store::ScanTicket::from(&ticket);
        let core_assets: Vec<store::ScannedAsset> = assets.into_iter().map(Into::into).collect();
        let rep = self.0.apply_asset_batch(&core_ticket, &core_assets)?;
        Ok(LocalBatchApplyReport {
            upserted: rep.upserted,
            revived: rep.revived,
            rematched: rep.rematched,
            deleted: rep.deleted,
            marked_unavailable: rep.marked_unavailable,
        })
    }

    pub fn apply_ios_album_event(
        &self,
        ticket: LocalScanTicket,
        event: LocalIosAlbumEvent,
    ) -> Result<(), LocalStoreError> {
        let core_ticket = store::ScanTicket::from(&ticket);
        let core_event = store::IosAlbumEvent::from(event);
        Ok(self.0.apply_ios_album_event(&core_ticket, &core_event)?)
    }

    pub fn apply_ios_incremental_batch(
        &self,
        ticket: LocalScanTicket,
        batch: LocalIosIncrementalBatch,
    ) -> Result<LocalBatchApplyReport, LocalStoreError> {
        let core_ticket = store::ScanTicket::from(&ticket);
        let core_batch = store::IosIncrementalBatch::from(batch);
        let rep = self
            .0
            .apply_ios_incremental_batch(&core_ticket, &core_batch)?;
        Ok(LocalBatchApplyReport {
            upserted: rep.upserted,
            revived: rep.revived,
            rematched: rep.rematched,
            deleted: rep.deleted,
            marked_unavailable: rep.marked_unavailable,
        })
    }

    pub fn apply_android_identity_sweep_page(
        &self,
        ticket: LocalScanTicket,
        min_id_exclusive: i64,
        max_id_inclusive: Option<i64>,
        live_identities: Vec<LocalAndroidLiveIdentity>,
    ) -> Result<u64, LocalStoreError> {
        let core_ticket = store::ScanTicket::from(&ticket);
        let core_ids: Vec<store::AndroidLiveIdentity> =
            live_identities.into_iter().map(Into::into).collect();
        Ok(self.0.apply_android_identity_sweep_page(
            &core_ticket,
            min_id_exclusive,
            max_id_inclusive,
            &core_ids,
        )?)
    }

    pub fn complete_scan(
        &self,
        ticket: LocalScanTicket,
        outcome: LocalScanCompletionOutcome,
    ) -> Result<LocalScanCompleteReport, LocalStoreError> {
        let core_ticket = store::ScanTicket::from(&ticket);
        let core_outcome = store::ScanCompletionOutcome::from(outcome);
        let rep = self.0.complete_scan(&core_ticket, &core_outcome)?;
        Ok(LocalScanCompleteReport {
            unseen_marked: rep.unseen_marked,
            visibility_epoch: rep.visibility_epoch,
            evict_previews: rep.evict_previews,
            checkpoint_advanced: rep.checkpoint_advanced,
        })
    }

    pub fn query_visible_page(
        &self,
        scope_key: Option<String>,
        cursor: Option<LocalTimelineCursor>,
        limit: u32,
    ) -> Result<LocalVisiblePage, LocalStoreError> {
        let core_cursor = cursor.map(|c| store::TimelineCursor {
            display_time_us: c.display_time_us,
            source_id: c.source_id,
        });
        let page = self
            .0
            .query_visible_page(scope_key.as_deref(), core_cursor, limit)?;
        Ok(LocalVisiblePage {
            items: page
                .items
                .into_iter()
                .map(|i| LocalVisibleAsset {
                    source_id: i.source_id,
                    scope_key: i.scope_key,
                    library_epoch: i.library_epoch,
                    visibility_epoch: i.visibility_epoch,
                    platform_kind: i.platform_kind.into(),
                    ios_local_id: i.ios_local_id,
                    android_identity: i.android_identity.map(Into::into),
                    media_type: i.media_type.into(),
                    subtypes_mask: i.subtypes_mask,
                    playback_style: i.playback_style.into(),
                    is_favorite: i.is_favorite,
                    is_drm: i.is_drm,
                    capture_time_us: i.capture_time_us,
                    capture_time_source: i.capture_time_source.into(),
                    display_time_us: i.display_time_us,
                    display_time_source: i.display_time_source.into(),
                    pixel_w: i.pixel_w,
                    pixel_h: i.pixel_h,
                    duration_ms: i.duration_ms,
                    capture_fps_milli: i.capture_fps_milli,
                    display_name: i.display_name,
                    relative_path: i.relative_path,
                    mime_type: i.mime_type,
                    revision_stamp: i.revision_stamp,
                    burst_id: i.burst_id,
                    represents_burst: i.represents_burst,
                    has_adjustments: i.has_adjustments,
                    original_document_id: i.original_document_id,
                })
                .collect(),
            next_cursor: page.next_cursor.map(|c| LocalTimelineCursor {
                display_time_us: c.display_time_us,
                source_id: c.source_id,
            }),
        })
    }

    pub fn check_asset_visible(
        &self,
        source_id: i64,
        expected_visibility_epoch: i64,
    ) -> Result<bool, LocalStoreError> {
        Ok(self
            .0
            .check_asset_visible(source_id, expected_visibility_epoch)?)
    }

    pub fn list_albums(
        &self,
        scope_key: Option<String>,
    ) -> Result<Vec<LocalDeviceAlbumSummary>, LocalStoreError> {
        Ok(self
            .0
            .list_albums(scope_key.as_deref())?
            .into_iter()
            .map(|a| LocalDeviceAlbumSummary {
                album_key: a.album_key,
                scope_key: a.scope_key,
                platform_kind: a.platform_kind.into(),
                title: a.title,
                album_kind: a.album_kind,
                relative_path: a.relative_path,
                visible_count: a.visible_count,
                cover_source_id: a.cover_source_id,
            })
            .collect())
    }

    pub fn update_lazy_metadata(
        &self,
        source_id: i64,
        update: LocalLazyMetadataUpdate,
    ) -> Result<bool, LocalStoreError> {
        Ok(self.0.update_lazy_metadata(
            source_id,
            &store::LazyMetadataUpdate {
                display_name: update.display_name,
                size_bytes: update.size_bytes,
                cloud_id: update.cloud_id,
                adjustment_hash: update.adjustment_hash,
                content_hash: update.content_hash,
                image_hash: update.image_hash,
                video_hash: update.video_hash,
                hash_obs_gen: update.hash_obs_gen,
            },
        )?)
    }

    pub fn update_exif_capture_time(
        &self,
        source_id: i64,
        capture_time_us: i64,
    ) -> Result<bool, LocalStoreError> {
        Ok(self
            .0
            .update_exif_capture_time(source_id, capture_time_us)?)
    }
}
