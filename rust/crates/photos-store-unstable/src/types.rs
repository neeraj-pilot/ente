use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PlatformKind {
    Ios,
    Android,
}

impl PlatformKind {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Self::Ios => "ios",
            Self::Android => "android",
        }
    }

    pub(crate) fn parse(raw: &str) -> Self {
        match raw {
            "ios" => Self::Ios,
            _ => Self::Android,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MediaType {
    Other,
    Image,
    Video,
    LivePhoto,
}

impl MediaType {
    pub(crate) fn to_i64(self) -> i64 {
        match self {
            Self::Other => 0,
            Self::Image => 1,
            Self::Video => 2,
            Self::LivePhoto => 3,
        }
    }

    pub(crate) fn from_i64(value: i64) -> Self {
        match value {
            1 => Self::Image,
            2 => Self::Video,
            3 => Self::LivePhoto,
            _ => Self::Other,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PlaybackStyle {
    #[default]
    Unknown,
    Image,
    ImageAnimated,
    LivePhoto,
    Video,
    VideoLooping,
    Unsupported,
}

impl PlaybackStyle {
    pub(crate) fn to_i64(self) -> i64 {
        match self {
            Self::Unknown => 0,
            Self::Image => 1,
            Self::ImageAnimated => 2,
            Self::LivePhoto => 3,
            Self::Video => 4,
            Self::VideoLooping => 5,
            Self::Unsupported => 6,
        }
    }

    pub(crate) fn from_i64(value: i64) -> Self {
        match value {
            1 => Self::Image,
            2 => Self::ImageAnimated,
            3 => Self::LivePhoto,
            4 => Self::Video,
            5 => Self::VideoLooping,
            6 => Self::Unsupported,
            _ => Self::Unknown,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AssetAvailability {
    Available,
    LimitedUnseen,
    DeletedOrHidden,
    TrashedOnDevice,
    PendingOnDevice,
    VolumeOffline,
}

impl AssetAvailability {
    pub(crate) fn to_i64(self) -> i64 {
        match self {
            Self::Available => 0,
            Self::LimitedUnseen => 1,
            Self::DeletedOrHidden => 2,
            Self::TrashedOnDevice => 3,
            Self::PendingOnDevice => 4,
            Self::VolumeOffline => 5,
        }
    }

    pub(crate) fn from_i64(value: i64) -> Self {
        match value {
            0 => Self::Available,
            1 => Self::LimitedUnseen,
            2 => Self::DeletedOrHidden,
            3 => Self::TrashedOnDevice,
            4 => Self::PendingOnDevice,
            _ => Self::VolumeOffline,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CaptureTimeSource {
    OsCapture,
    ExifDto,
    None,
}

impl CaptureTimeSource {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Self::OsCapture => "os_capture",
            Self::ExifDto => "exif_dto",
            Self::None => "none",
        }
    }

    pub(crate) fn parse(raw: &str) -> Self {
        match raw {
            "os_capture" => Self::OsCapture,
            "exif_dto" => Self::ExifDto,
            _ => Self::None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DisplayTimeSource {
    Capture,
    Modified,
    Added,
    FirstSeen,
}

impl DisplayTimeSource {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Self::Capture => "capture",
            Self::Modified => "modified",
            Self::Added => "added",
            Self::FirstSeen => "first_seen",
        }
    }

    pub(crate) fn parse(raw: &str) -> Self {
        match raw {
            "capture" => Self::Capture,
            "modified" => Self::Modified,
            "added" => Self::Added,
            _ => Self::FirstSeen,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ScanKind {
    Full,
    Incremental,
    IdentitySweep,
}

impl ScanKind {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Self::Full => "full",
            Self::Incremental => "incremental",
            Self::IdentitySweep => "identity_sweep",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UnseenPolicy {
    MarkDeletedOrHidden,
    MarkAccessLost,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LocalStoreIdentity {
    pub store_id: String,
    pub schema_version: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScopeState {
    pub scope_key: String,
    pub library_epoch: i64,
    pub visibility_epoch: i64,
    pub media_store_version: Option<String>,
    pub checkpoint_blob: Option<Vec<u8>>,
    pub active_scan_id: Option<String>,
    pub last_full_reconcile_at: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScanTicket {
    pub scope_key: String,
    pub scan_id: String,
    pub kind: ScanKind,
    pub library_epoch: i64,
    pub visibility_epoch: i64,
    pub media_store_version_changed: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct AndroidIdentity {
    pub volume_name: String,
    pub media_store_id: i64,
    pub generation_added: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct AndroidLiveIdentity {
    pub media_store_id: i64,
    pub generation_added: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScannedAsset {
    pub platform_kind: PlatformKind,
    pub ios_local_id: Option<String>,
    pub android_identity: Option<AndroidIdentity>,
    pub media_type: MediaType,
    pub subtypes_mask: i64,
    pub playback_style: PlaybackStyle,
    pub source_type: i64,
    pub is_icloud_shared: bool,
    pub is_hidden: bool,
    pub is_favorite: bool,
    pub is_drm: bool,
    /// Authoritative OS/EXIF capture timestamp in UTC microseconds.
    /// `None` when absent or uncertain; excluded from unattended cutoff backup.
    pub capture_time_us: Option<i64>,
    pub capture_time_source: CaptureTimeSource,
    /// Non-null timeline instant in UTC microseconds for gallery sorting.
    pub display_time_us: i64,
    pub display_time_source: DisplayTimeSource,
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
    pub availability: AssetAvailability,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScannedAlbum {
    pub album_key: String,
    pub platform_kind: PlatformKind,
    pub title: String,
    pub album_kind: String,
    pub relative_path: Option<String>,
    pub bucket_id: Option<String>,
    pub is_cloud_shared: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum IosAlbumEvent {
    AlbumBegin {
        album: ScannedAlbum,
    },
    AlbumMembersChunk {
        album_key: String,
        ios_local_ids: Vec<String>,
    },
    AlbumEnd {
        album_key: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct IosIncrementalBatch {
    pub upserted_assets: Vec<ScannedAsset>,
    pub deleted_asset_ids: Vec<String>,
    pub unavailable_asset_ids: Vec<String>,
    pub album_events: Vec<IosAlbumEvent>,
    pub deleted_album_keys: Vec<String>,
    pub checkpoint_blob: Option<Vec<u8>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum ScanCompletionOutcome {
    FullCompleted {
        checkpoint_blob: Vec<u8>,
        unseen_policy: UnseenPolicy,
        media_store_version: Option<String>,
        android_albums: Vec<ScannedAlbum>,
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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BatchApplyReport {
    pub upserted: u64,
    pub revived: u64,
    pub rematched: u64,
    pub deleted: u64,
    pub marked_unavailable: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScanCompleteReport {
    pub unseen_marked: u64,
    pub visibility_epoch: i64,
    pub evict_previews: bool,
    pub checkpoint_advanced: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct TimelineCursor {
    pub display_time_us: i64,
    pub source_id: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VisibleAsset {
    pub source_id: i64,
    pub scope_key: String,
    pub library_epoch: i64,
    pub visibility_epoch: i64,
    pub platform_kind: PlatformKind,
    pub ios_local_id: Option<String>,
    pub android_identity: Option<AndroidIdentity>,
    pub media_type: MediaType,
    pub subtypes_mask: i64,
    pub playback_style: PlaybackStyle,
    pub is_favorite: bool,
    pub is_drm: bool,
    pub capture_time_us: Option<i64>,
    pub capture_time_source: CaptureTimeSource,
    pub display_time_us: i64,
    pub display_time_source: DisplayTimeSource,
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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VisiblePage {
    pub items: Vec<VisibleAsset>,
    pub next_cursor: Option<TimelineCursor>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeviceAlbumSummary {
    pub album_key: String,
    pub scope_key: String,
    pub platform_kind: PlatformKind,
    pub title: String,
    pub album_kind: String,
    pub relative_path: Option<String>,
    pub visible_count: u64,
    pub cover_source_id: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChangedSource {
    pub source_id: i64,
    pub change_seq: i64,
    pub scope_key: String,
    pub library_epoch: i64,
    pub verified_visibility_epoch: i64,
    pub platform_kind: PlatformKind,
    pub ios_local_id: Option<String>,
    pub android_identity: Option<AndroidIdentity>,
    pub media_type: MediaType,
    pub subtypes_mask: i64,
    pub playback_style: PlaybackStyle,
    pub is_favorite: bool,
    pub is_drm: bool,
    pub capture_time_us: Option<i64>,
    pub capture_time_source: CaptureTimeSource,
    pub display_time_us: i64,
    pub display_time_source: DisplayTimeSource,
    pub availability: AssetAvailability,
    pub observation_gen: i64,
    pub has_adjustments: bool,
    pub burst_id: Option<String>,
    pub represents_burst: bool,
    pub mime_type: Option<String>,
    pub capture_fps_milli: Option<i32>,
    pub document_id: Option<String>,
    pub original_document_id: Option<String>,
    pub instance_id: Option<String>,
    pub revision_stamp: Option<String>,
    pub cloud_id: Option<String>,
    pub adjustment_hash: Option<String>,
    pub content_hash: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChangedAlbum {
    pub album_key: String,
    pub change_seq: i64,
    pub scope_key: String,
    pub title: String,
    pub relative_path: Option<String>,
    pub is_deleted: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChangesBatch {
    pub store_id: String,
    pub max_change_seq: i64,
    pub sources: Vec<ChangedSource>,
    pub albums: Vec<ChangedAlbum>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct LazyMetadataUpdate {
    pub display_name: Option<String>,
    pub size_bytes: Option<i64>,
    pub cloud_id: Option<String>,
    pub adjustment_hash: Option<String>,
    pub content_hash: Option<String>,
    pub image_hash: Option<String>,
    pub video_hash: Option<String>,
    pub hash_obs_gen: Option<i64>,
}
