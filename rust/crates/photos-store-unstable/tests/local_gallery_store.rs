use std::fs;

use ente_photos_store_unstable::{
    AndroidIdentity, AndroidLiveIdentity, AssetAvailability, CaptureTimeSource, DisplayTimeSource,
    Error, IosAlbumEvent, IosIncrementalBatch, LazyMetadataUpdate, LocalGalleryStore, MediaType,
    PlatformKind, PlaybackStyle, SCHEMA_VERSION, ScanCompletionOutcome, ScanKind, ScannedAlbum,
    ScannedAsset, UnseenPolicy,
};
use tempfile::tempdir;

type TestResult = Result<(), Box<dyn std::error::Error>>;

fn ios_asset(id: &str, capture_us: i64, rev: &str) -> ScannedAsset {
    ScannedAsset {
        platform_kind: PlatformKind::Ios,
        ios_local_id: Some(id.to_owned()),
        android_identity: None,
        media_type: MediaType::Image,
        subtypes_mask: 0,
        playback_style: PlaybackStyle::Image,
        source_type: 1,
        is_icloud_shared: false,
        is_hidden: false,
        is_favorite: false,
        is_drm: false,
        capture_time_us: Some(capture_us),
        capture_time_source: CaptureTimeSource::OsCapture,
        display_time_us: capture_us,
        display_time_source: DisplayTimeSource::Capture,
        modified_at_us: Some(capture_us),
        added_at_us: None,
        pixel_w: Some(4032),
        pixel_h: Some(3024),
        orientation: None,
        duration_ms: None,
        capture_fps_milli: None,
        relative_path: None,
        mime_type: None,
        document_id: None,
        original_document_id: None,
        instance_id: None,
        revision_stamp: Some(rev.to_owned()),
        generation_modified: None,
        burst_id: None,
        represents_burst: false,
        has_adjustments: false,
        display_name: None,
        size_bytes: None,
        cloud_id: None,
        availability: AssetAvailability::Available,
    }
}

fn android_asset(
    identity: AndroidIdentity,
    rel_path: &str,
    name: &str,
    size: i64,
    date_taken_us: Option<i64>,
    date_added_us: i64,
) -> ScannedAsset {
    let gen_mod = identity.generation_added;
    let (cap_src, disp_us, disp_src) = match date_taken_us {
        Some(t) => (CaptureTimeSource::OsCapture, t, DisplayTimeSource::Capture),
        None => (
            CaptureTimeSource::None,
            date_added_us,
            DisplayTimeSource::Added,
        ),
    };
    ScannedAsset {
        platform_kind: PlatformKind::Android,
        ios_local_id: None,
        android_identity: Some(identity),
        media_type: MediaType::Image,
        subtypes_mask: 0,
        playback_style: PlaybackStyle::Unknown,
        source_type: 0,
        is_icloud_shared: false,
        is_hidden: false,
        is_favorite: false,
        is_drm: false,
        capture_time_us: date_taken_us,
        capture_time_source: cap_src,
        display_time_us: disp_us,
        display_time_source: disp_src,
        modified_at_us: Some(date_added_us),
        added_at_us: Some(date_added_us),
        pixel_w: Some(4000),
        pixel_h: Some(3000),
        orientation: Some(0),
        duration_ms: None,
        capture_fps_milli: None,
        relative_path: Some(rel_path.to_owned()),
        mime_type: Some("image/jpeg".to_owned()),
        document_id: None,
        original_document_id: None,
        instance_id: None,
        revision_stamp: None,
        generation_modified: Some(gen_mod),
        burst_id: None,
        represents_burst: false,
        has_adjustments: false,
        display_name: Some(name.to_owned()),
        size_bytes: Some(size),
        cloud_id: None,
        availability: AssetAvailability::Available,
    }
}

#[test]
fn ios_full_scan_mid_crash_and_recorded_json_fixture() -> TestResult {
    let dir = tempdir()?;
    let db_path = dir.path().join("local_gallery.db");
    let store = LocalGalleryStore::open(&db_path)?;

    // Parse a recorded-style JSON batch payload matching EnteDeviceMedia output.
    let fixture_json = serde_json::to_string(&vec![
        ios_asset("IOS-A", 1_700_000_000_000_000, "100:0:4032x3024:image:0"),
        ios_asset("IOS-B", 1_700_000_100_000_000, "200:0:4032x3024:image:0"),
    ])?;
    let batch1: Vec<ScannedAsset> = serde_json::from_str(&fixture_json)?;

    // Full scan 1 succeeds with streamed albums.
    let t1 = store.begin_scan("ios:main", "scan-1", ScanKind::Full, None, 1000)?;
    store.apply_asset_batch(&t1, &batch1)?;
    store.apply_ios_album_event(
        &t1,
        &IosAlbumEvent::AlbumBegin {
            album: ScannedAlbum {
                album_key: "ALB-RECENTS".to_owned(),
                platform_kind: PlatformKind::Ios,
                title: "Recents".to_owned(),
                album_kind: "smart".to_owned(),
                relative_path: None,
                bucket_id: None,
                is_cloud_shared: false,
            },
        },
    )?;
    store.apply_ios_album_event(
        &t1,
        &IosAlbumEvent::AlbumMembersChunk {
            album_key: "ALB-RECENTS".to_owned(),
            ios_local_ids: vec!["IOS-A".to_owned(), "IOS-B".to_owned()],
        },
    )?;
    store.apply_ios_album_event(
        &t1,
        &IosAlbumEvent::AlbumEnd {
            album_key: "ALB-RECENTS".to_owned(),
        },
    )?;
    let r1 = store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"tok-1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 2000,
        },
    )?;
    assert!(r1.checkpoint_advanced);
    assert_eq!(r1.unseen_marked, 0);

    // Full scan 2 delivers page 1 (only IOS-A) and crashes before complete_scan.
    let t2 = store.begin_scan("ios:main", "scan-2", ScanKind::Full, None, 3000)?;
    store.apply_asset_batch(&t2, &batch1[..1])?;
    drop(store);

    // Reopen: checkpoint is STILL tok-1 and IOS-B was NOT prematurely tombstoned!
    let reopened = LocalGalleryStore::open(&db_path)?;
    let state = reopened
        .scope_state("ios:main")?
        .ok_or("missing scope state")?;
    assert_eq!(state.checkpoint_blob.as_deref(), Some(b"tok-1".as_slice()));
    let visible = reopened.query_visible_page(Some("ios:main"), None, 10)?;
    assert_eq!(visible.items.len(), 2);
    let albums = reopened.list_albums(Some("ios:main"))?;
    assert_eq!(albums.len(), 1);
    assert_eq!(albums[0].visible_count, 2);
    Ok(())
}

#[test]
fn permission_narrowed_quarantines_immediately_and_rejects_late_preview() -> TestResult {
    let dir = tempdir()?;
    let store = LocalGalleryStore::open(dir.path().join("local_gallery.db"))?;

    // Initial full scan shows A and B.
    let t1 = store.begin_scan("ios:main", "scan-1", ScanKind::Full, None, 1000)?;
    store.apply_asset_batch(
        &t1,
        &[
            ios_asset("IOS-A", 1_700_000_000_000_000, "r1"),
            ios_asset("IOS-B", 1_700_000_100_000_000, "r1"),
        ],
    )?;
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"tok-1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 2000,
        },
    )?;

    let initial = store.query_visible_page(Some("ios:main"), None, 10)?;
    assert_eq!(initial.items.len(), 2);
    let item_b = initial
        .items
        .iter()
        .find(|i| i.ios_local_id.as_deref() == Some("IOS-B"))
        .ok_or("missing IOS-B")?
        .clone();
    assert!(store.check_asset_visible(item_b.source_id, item_b.visibility_epoch)?);

    // Start scan 2, deliver last batch (A and B), then permission narrows to A only -> Invalidated!
    let t2 = store.begin_scan("ios:main", "scan-2", ScanKind::Full, None, 3000)?;
    store.apply_asset_batch(
        &t2,
        &[
            ios_asset("IOS-A", 1_700_000_000_000_000, "r1"),
            ios_asset("IOS-B", 1_700_000_100_000_000, "r1"),
        ],
    )?;
    let inv = store.complete_scan(
        &t2,
        &ScanCompletionOutcome::InvalidatedPermissionOrVisibility {
            completed_at_us: 4000,
        },
    )?;
    assert!(inv.evict_previews);
    assert!(!inv.checkpoint_advanced);
    assert_eq!(inv.visibility_epoch, item_b.visibility_epoch + 1);

    // Before rescan finishes:
    // 1. B disappears immediately from display queries.
    let quarantined = store.query_visible_page(Some("ios:main"), None, 10)?;
    assert!(quarantined.items.is_empty());
    // 2. Delayed preview of B fails visibility revalidation.
    assert!(!store.check_asset_visible(item_b.source_id, item_b.visibility_epoch)?);
    assert!(!store.check_asset_visible(item_b.source_id, inv.visibility_epoch)?);
    // 3. Old checkpoint stays intact.
    let st = store.scope_state("ios:main")?.ok_or("missing scope")?;
    assert_eq!(st.checkpoint_blob.as_deref(), Some(b"tok-1".as_slice()));
    // 4. B is NOT marked DeletedOrHidden.
    let changes = store.changes_since(&store.identity().store_id, 0, 100)?;
    let b_row = changes
        .sources
        .iter()
        .find(|s| s.source_id == item_b.source_id)
        .ok_or("missing B source")?;
    assert_ne!(b_row.availability, AssetAvailability::DeletedOrHidden);
    // 5. Late batch or completion from old scan ticket is rejected!
    assert!(matches!(
        store.apply_asset_batch(&t2, &[ios_asset("IOS-B", 1_700_000_100_000_000, "r1")]),
        Err(Error::StaleScan { .. })
    ));

    // Rescan under new visibility_epoch restores A and marks B LimitedUnseen (not deleted!).
    let t3 = store.begin_scan("ios:main", "scan-3", ScanKind::Full, None, 5000)?;
    assert_eq!(t3.visibility_epoch, inv.visibility_epoch);
    store.apply_asset_batch(&t3, &[ios_asset("IOS-A", 1_700_000_000_000_000, "r1")])?;
    let r3 = store.complete_scan(
        &t3,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"tok-limited".to_vec(),
            unseen_policy: UnseenPolicy::MarkAccessLost,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 6000,
        },
    )?;
    assert_eq!(r3.unseen_marked, 1);

    let after = store.query_visible_page(Some("ios:main"), None, 10)?;
    assert_eq!(after.items.len(), 1);
    assert_eq!(after.items[0].ios_local_id.as_deref(), Some("IOS-A"));
    let changes2 = store.changes_since(&store.identity().store_id, 0, 100)?;
    let b_after = changes2
        .sources
        .iter()
        .find(|s| s.source_id == item_b.source_id)
        .ok_or("missing B after")?;
    assert_eq!(b_after.availability, AssetAvailability::LimitedUnseen);

    // Reselecting B later revives the SAME source_id!
    let t4 = store.begin_scan("ios:main", "scan-4", ScanKind::Full, None, 7000)?;
    let rep = store.apply_asset_batch(
        &t4,
        &[
            ios_asset("IOS-A", 1_700_000_000_000_000, "r1"),
            ios_asset("IOS-B", 1_700_000_100_000_000, "r1"),
        ],
    )?;
    assert_eq!(rep.revived, 1);
    store.complete_scan(
        &t4,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"tok-full-2".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 8000,
        },
    )?;
    let revived_page = store.query_visible_page(Some("ios:main"), None, 10)?;
    let revived_b = revived_page
        .items
        .iter()
        .find(|i| i.ios_local_id.as_deref() == Some("IOS-B"))
        .ok_or("missing revived B")?;
    assert_eq!(revived_b.source_id, item_b.source_id);
    Ok(())
}

#[test]
fn ios_incremental_lazy_metadata_and_capture_time_update_same_stamp() -> TestResult {
    let dir = tempdir()?;
    let store = LocalGalleryStore::open(dir.path().join("local_gallery.db"))?;

    let t1 = store.begin_scan("ios:main", "s1", ScanKind::Full, None, 100)?;
    store.apply_asset_batch(&t1, &[ios_asset("IOS-1", 10_000, "same-stamp")])?;
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"c1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 200,
        },
    )?;

    let page = store.query_visible_page(Some("ios:main"), None, 10)?;
    let sid = page.items[0].source_id;

    // Populate lazily fetched filename, size, cloud_id, and content_hash.
    assert!(store.update_lazy_metadata(
        sid,
        &LazyMetadataUpdate {
            display_name: Some("IMG_0001.HEIC".to_owned()),
            size_bytes: Some(2_500_000),
            cloud_id: Some("CLOUD-XYZ".to_owned()),
            content_hash: Some("hash64".to_owned()),
            ..LazyMetadataUpdate::default()
        },
    )?);

    // Incremental scan delivers updated capture_time_us with the SAME revision_stamp
    // and NULL lazy fields -> capture_time_us updates AND lazy fields are NOT overwritten!
    let t2 = store.begin_scan("ios:main", "s2", ScanKind::Incremental, None, 300)?;
    let inc = IosIncrementalBatch {
        upserted_assets: vec![ios_asset("IOS-1", 99_000, "same-stamp")],
        deleted_asset_ids: vec![],
        unavailable_asset_ids: vec![],
        album_events: vec![],
        deleted_album_keys: vec![],
        checkpoint_blob: Some(b"c2".to_vec()),
    };
    store.apply_ios_incremental_batch(&t2, &inc)?;
    store.complete_scan(
        &t2,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"c2".to_vec(),
            media_store_version: None,
            completed_at_us: 400,
        },
    )?;

    let after = store.query_visible_page(Some("ios:main"), None, 10)?;
    assert_eq!(after.items[0].capture_time_us, Some(99_000));
    assert_eq!(
        after.items[0].display_name.as_deref(),
        Some("IMG_0001.HEIC")
    );
    let ch = store.changes_since(&store.identity().store_id, 0, 10)?;
    assert_eq!(ch.sources[0].cloud_id.as_deref(), Some("CLOUD-XYZ"));
    assert_eq!(ch.sources[0].content_hash.as_deref(), Some("hash64"));
    Ok(())
}

#[test]
fn android_volume_offline_identity_sweep_albums_version_rematch_and_exif_tier2() -> TestResult {
    let dir = tempdir()?;
    let store = LocalGalleryStore::open(dir.path().join("local_gallery.db"))?;

    // Full scan on external_primary (version v1):
    // - id=10: normal photo with DATE_TAKEN
    // - id=20: old copied photo where MediaStore left DATE_TAKEN = NULL
    let t1 = store.begin_scan(
        "external_primary",
        "and-1",
        ScanKind::Full,
        Some("ms-v1"),
        1000,
    )?;
    store.apply_asset_batch(
        &t1,
        &[
            android_asset(
                AndroidIdentity {
                    volume_name: "external_primary".to_owned(),
                    media_store_id: 10,
                    generation_added: 100,
                },
                "DCIM/Camera/",
                "PXL_10.jpg",
                1_234_567,
                Some(1_700_000_000_000_000),
                1_700_000_000_000_000,
            ),
            android_asset(
                AndroidIdentity {
                    volume_name: "external_primary".to_owned(),
                    media_store_id: 20,
                    generation_added: 101,
                },
                "Pictures/Imports/",
                "OLD_2019.jpg",
                987_654,
                None,
                1_766_000_000_000_000,
            ),
        ],
    )?;
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"and-cp-1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: Some("ms-v1".to_owned()),
            android_albums: vec![ScannedAlbum {
                album_key: "external_primary:DCIM/Camera/".to_owned(),
                platform_kind: PlatformKind::Android,
                title: "Camera".to_owned(),
                album_kind: "folder".to_owned(),
                relative_path: Some("DCIM/Camera/".to_owned()),
                bucket_id: Some("123".to_owned()),
                is_cloud_shared: false,
            }],
            completed_at_us: 2000,
        },
    )?;

    // Android album membership derived from relative_path.
    let albums = store.list_albums(Some("external_primary"))?;
    assert_eq!(albums.len(), 2);
    assert!(
        albums
            .iter()
            .any(|a| a.title == "Camera" && a.visible_count == 1)
    );
    assert!(
        albums
            .iter()
            .any(|a| a.title == "Imports" && a.visible_count == 1)
    );

    // Verify DATE_TAKEN=NULL stays capture_time_us=None (excluded from unattended cutoff),
    // while display_time_us orders the gallery, then backfill Tier 2 EXIF DateTimeOriginal.
    let page = store.query_visible_page(Some("external_primary"), None, 10)?;
    let old_2019 = page
        .items
        .iter()
        .find(|i| i.display_name.as_deref() == Some("OLD_2019.jpg"))
        .ok_or("missing OLD_2019")?
        .clone();
    let pxl_10 = page
        .items
        .iter()
        .find(|i| i.display_name.as_deref() == Some("PXL_10.jpg"))
        .ok_or("missing PXL_10")?
        .clone();
    assert_eq!(old_2019.capture_time_us, None);
    assert_eq!(old_2019.capture_time_source, CaptureTimeSource::None);

    let real_2019_us = 1_550_000_000_000_000;
    assert!(store.update_exif_capture_time(old_2019.source_id, real_2019_us)?);

    // VolumeOffline marks rows VolumeOffline (never DeletedOrHidden) and keeps checkpoint.
    let t_off = store.begin_scan(
        "external_primary",
        "and-off",
        ScanKind::Incremental,
        Some("ms-v1"),
        2500,
    )?;
    store.complete_scan(
        &t_off,
        &ScanCompletionOutcome::InvalidatedTransient {
            volume_offline: true,
            completed_at_us: 2600,
        },
    )?;
    let ch_off = store.changes_since(&store.identity().store_id, 0, 50)?;
    assert!(
        ch_off
            .sources
            .iter()
            .all(|s| s.availability == AssetAvailability::VolumeOffline)
    );

    // MediaStore version bump (ms-v1 -> ms-v2):
    // - id=10 shifts to id=110 with new gen_added=500 -> unique cheap invariant rematch keeps source_id!
    // - id=20 keeps id=20/gen_added=101 -> direct match revives and keeps Tier 2 EXIF capture_time_us!
    let t_v2 = store.begin_scan(
        "external_primary",
        "and-v2",
        ScanKind::Full,
        Some("ms-v2"),
        3000,
    )?;
    assert!(t_v2.media_store_version_changed);
    let rep_v2 = store.apply_asset_batch(
        &t_v2,
        &[
            android_asset(
                AndroidIdentity {
                    volume_name: "external_primary".to_owned(),
                    media_store_id: 110,
                    generation_added: 500,
                },
                "DCIM/Camera/",
                "PXL_10.jpg",
                1_234_567,
                Some(1_700_000_000_000_000),
                1_700_000_000_000_000,
            ),
            android_asset(
                AndroidIdentity {
                    volume_name: "external_primary".to_owned(),
                    media_store_id: 20,
                    generation_added: 101,
                },
                "Pictures/Imports/",
                "OLD_2019.jpg",
                987_654,
                None,
                1_766_000_000_000_000,
            ),
        ],
    )?;
    assert_eq!(rep_v2.rematched, 1);
    assert_eq!(rep_v2.revived, 2);
    store.complete_scan(
        &t_v2,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"and-cp-v2".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: Some("ms-v2".to_owned()),
            android_albums: vec![],
            completed_at_us: 3500,
        },
    )?;

    let page_v2 = store.query_visible_page(Some("external_primary"), None, 10)?;
    assert_eq!(page_v2.items.len(), 2);
    let rematched_10 = page_v2
        .items
        .iter()
        .find(|i| i.display_name.as_deref() == Some("PXL_10.jpg"))
        .ok_or("missing rematched PXL_10")?;
    assert_eq!(rematched_10.source_id, pxl_10.source_id);
    let preserved_2019 = page_v2
        .items
        .iter()
        .find(|i| i.display_name.as_deref() == Some("OLD_2019.jpg"))
        .ok_or("missing preserved OLD_2019")?;
    assert_eq!(preserved_2019.source_id, old_2019.source_id);
    assert_eq!(preserved_2019.capture_time_us, Some(real_2019_us));
    assert_eq!(
        preserved_2019.capture_time_source,
        CaptureTimeSource::ExifDto
    );

    // Android streamLiveIdentities hard-delete anti-join: id=20 deleted on device, only id=110 live.
    let t_sweep = store.begin_scan(
        "external_primary",
        "and-sweep",
        ScanKind::IdentitySweep,
        Some("ms-v2"),
        4000,
    )?;
    let deleted = store.apply_android_identity_sweep_page(
        &t_sweep,
        0,
        None,
        &[AndroidLiveIdentity {
            media_store_id: 110,
            generation_added: 500,
        }],
    )?;
    assert_eq!(deleted, 1);
    store.complete_scan(
        &t_sweep,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"and-cp-v2".to_vec(),
            media_store_version: Some("ms-v2".to_owned()),
            completed_at_us: 4100,
        },
    )?;

    let page_after_sweep = store.query_visible_page(Some("external_primary"), None, 10)?;
    assert_eq!(page_after_sweep.items.len(), 1);
    assert_eq!(page_after_sweep.items[0].source_id, pxl_10.source_id);
    let albums_after = store.list_albums(Some("external_primary"))?;
    assert_eq!(albums_after.len(), 1);
    assert_eq!(albums_after[0].title, "Camera");
    Ok(())
}

#[test]
fn store_id_reset_rollback_detection_and_keyset_pagination() -> TestResult {
    let dir = tempdir()?;
    let db_path = dir.path().join("local_gallery.db");
    let backup_path = dir.path().join("local_gallery.backup.db");

    let store = LocalGalleryStore::open(&db_path)?;
    let id1 = store.identity();
    assert_eq!(id1.schema_version, SCHEMA_VERSION);

    // Equal timestamps test tie-breaking by source_id DESC.
    let t1 = store.begin_scan("ios:main", "s1", ScanKind::Full, None, 100)?;
    store.apply_asset_batch(
        &t1,
        &[
            ios_asset("A", 5000, "r1"),
            ios_asset("B", 5000, "r1"),
            ios_asset("C", 5000, "r1"),
        ],
    )?;
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"c1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 200,
        },
    )?;

    // Keyset pagination across identical timestamps yields all 3 distinct items.
    let p1 = store.query_visible_page(Some("ios:main"), None, 2)?;
    assert_eq!(p1.items.len(), 2);
    assert!(p1.next_cursor.is_some());
    let p2 = store.query_visible_page(Some("ios:main"), p1.next_cursor, 2)?;
    assert_eq!(p2.items.len(), 1);
    assert!(p2.next_cursor.is_none());
    let mut seen_ids: Vec<i64> = p1
        .items
        .iter()
        .chain(p2.items.iter())
        .map(|i| i.source_id)
        .collect();
    seen_ids.sort_unstable();
    seen_ids.dedup();
    assert_eq!(seen_ids.len(), 3);

    // Snapshot an older copy of the DB before adding more mutations.
    drop(store);
    fs::copy(&db_path, &backup_path)?;

    let store2 = LocalGalleryStore::open(&db_path)?;
    let t2 = store2.begin_scan("ios:main", "s2", ScanKind::Incremental, None, 300)?;
    store2.apply_asset_batch(&t2, &[ios_asset("D", 6000, "r1")])?;
    store2.complete_scan(
        &t2,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"c2".to_vec(),
            media_store_version: None,
            completed_at_us: 400,
        },
    )?;
    let advanced = store2.changes_since(&id1.store_id, 0, 100)?;
    let high_cursor = advanced.max_change_seq;
    drop(store2);

    // Restoring an older copy triggers CursorAheadOfStore!
    let rolled_back = LocalGalleryStore::open(&backup_path)?;
    assert!(matches!(
        rolled_back.changes_since(&id1.store_id, high_cursor, 100),
        Err(Error::CursorAheadOfStore { .. })
    ));

    // Deleting and recreating local_gallery.db mints a new store_id -> StoreIdMismatch!
    fs::remove_file(&db_path)?;
    let recreated = LocalGalleryStore::open_or_reset(&db_path)?;
    assert_ne!(recreated.identity().store_id, id1.store_id);
    assert!(matches!(
        recreated.changes_since(&id1.store_id, 0, 100),
        Err(Error::StoreIdMismatch { .. })
    ));
    Ok(())
}

#[test]
fn noop_incremental_upsert_suppresses_change_seq_and_adjustment_hash_lifecycle() -> TestResult {
    let dir = tempdir()?;
    let store = LocalGalleryStore::open(dir.path().join("local_gallery.db"))?;
    let store_id = store.identity().store_id;

    let mut asset = ios_asset(
        "IOS-EDIT",
        1_700_000_000_000_000,
        "1700000000000:0:4032x3024",
    );
    asset.modified_at_us = Some(1_700_000_100_000_000);

    let t1 = store.begin_scan("ios:main", "s1", ScanKind::Full, None, 1000)?;
    store.apply_asset_batch(&t1, std::slice::from_ref(&asset))?;
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"c1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 1100,
        },
    )?;

    let initial = store.changes_since(&store_id, 0, 50)?;
    assert_eq!(initial.sources.len(), 1);
    let source_id = initial.sources[0].source_id;
    let seq1 = initial.max_change_seq;
    assert_eq!(initial.sources[0].observation_gen, 1);

    // Identical incremental upsert (simulating iCloud download cache noise) must NOT bump change_seq or observation_gen!
    let t_noop = store.begin_scan("ios:main", "s-noop", ScanKind::Incremental, None, 1200)?;
    store.apply_ios_incremental_batch(
        &t_noop,
        &IosIncrementalBatch {
            upserted_assets: vec![asset.clone()],
            deleted_asset_ids: vec![],
            unavailable_asset_ids: vec![],
            album_events: vec![],
            deleted_album_keys: vec![],
            checkpoint_blob: Some(b"c2".to_vec()),
        },
    )?;
    store.complete_scan(
        &t_noop,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"c2".to_vec(),
            media_store_version: None,
            completed_at_us: 1250,
        },
    )?;
    let after_noop = store.changes_since(&store_id, seq1, 50)?;
    assert!(after_noop.sources.is_empty());
    assert_eq!(after_noop.max_change_seq, seq1);

    // Cross-device crop where modificationDate moves BACKWARDS still increments observation_gen!
    let mut cropped = asset.clone();
    cropped.has_adjustments = true;
    cropped.pixel_w = Some(3024);
    cropped.pixel_h = Some(3024);
    cropped.modified_at_us = Some(1_700_000_050_000_000);
    cropped.revision_stamp = Some("1700000050000:1:3024x3024".to_owned());

    let t_crop = store.begin_scan("ios:main", "s-crop", ScanKind::Incremental, None, 1300)?;
    store.apply_ios_incremental_batch(
        &t_crop,
        &IosIncrementalBatch {
            upserted_assets: vec![cropped.clone()],
            deleted_asset_ids: vec![],
            unavailable_asset_ids: vec![],
            album_events: vec![],
            deleted_album_keys: vec![],
            checkpoint_blob: Some(b"c3".to_vec()),
        },
    )?;
    store.complete_scan(
        &t_crop,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"c3".to_vec(),
            media_store_version: None,
            completed_at_us: 1350,
        },
    )?;
    let after_crop = store.changes_since(&store_id, seq1, 50)?;
    assert_eq!(after_crop.sources.len(), 1);
    assert_eq!(after_crop.sources[0].observation_gen, 2);
    assert!(after_crop.sources[0].has_adjustments);

    // Lazily store adjustment_hash and verify metadata-only edit preserves it.
    assert!(store.update_lazy_metadata(
        source_id,
        &LazyMetadataUpdate {
            adjustment_hash: Some("b647c691".to_owned()),
            ..LazyMetadataUpdate::default()
        }
    )?);

    let mut fav_on_edited = cropped;
    fav_on_edited.modified_at_us = Some(1_700_000_200_000_000);
    fav_on_edited.revision_stamp = Some("1700000200000:1:3024x3024".to_owned());
    let t_fav = store.begin_scan("ios:main", "s-fav", ScanKind::Incremental, None, 1400)?;
    store.apply_asset_batch(&t_fav, &[fav_on_edited])?;
    store.complete_scan(
        &t_fav,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"c4".to_vec(),
            media_store_version: None,
            completed_at_us: 1450,
        },
    )?;
    let after_fav = store.changes_since(&store_id, seq1, 50)?;
    assert_eq!(
        after_fav.sources[0].adjustment_hash.as_deref(),
        Some("b647c691")
    );

    // Revert to Original (has_adjustments: true -> false) clears adjustment_hash automatically!
    let mut reverted = asset;
    reverted.modified_at_us = Some(1_700_000_300_000_000);
    reverted.revision_stamp = Some("1700000300000:0:4032x3024".to_owned());
    let t_rev = store.begin_scan("ios:main", "s-rev", ScanKind::Incremental, None, 1500)?;
    store.apply_asset_batch(&t_rev, &[reverted])?;
    store.complete_scan(
        &t_rev,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"c5".to_vec(),
            media_store_version: None,
            completed_at_us: 1550,
        },
    )?;
    let after_rev = store.changes_since(&store_id, seq1, 50)?;
    assert!(!after_rev.sources[0].has_adjustments);
    assert_eq!(after_rev.sources[0].adjustment_hash, None);
    Ok(())
}

#[test]
fn captures_ios_playback_bursts_favorites_and_android_raw_jpeg_lineage() -> TestResult {
    let dir = tempdir()?;
    let store = LocalGalleryStore::open(dir.path().join("local_gallery.db"))?;
    let store_id = store.identity().store_id;

    // 1. iOS animated + burst + favorite metadata round-trip and favorite toggle change_seq.
    let mut burst_cover = ios_asset("IOS-BURST-1", 1_700_000_000_000_000, "r1");
    burst_cover.media_type = MediaType::LivePhoto;
    burst_cover.subtypes_mask = (1 << 3) | (1 << 4);
    burst_cover.playback_style = PlaybackStyle::VideoLooping;
    burst_cover.is_favorite = false;
    burst_cover.burst_id = Some("BURST-UUID-1".to_owned());
    burst_cover.represents_burst = true;

    let mut burst_member = ios_asset("IOS-BURST-2", 1_700_000_000_100_000, "r1");
    burst_member.playback_style = PlaybackStyle::ImageAnimated;
    burst_member.burst_id = Some("BURST-UUID-1".to_owned());
    burst_member.represents_burst = false;

    let t1 = store.begin_scan("ios:main", "ios-1", ScanKind::Full, None, 1000)?;
    store.apply_asset_batch(&t1, &[burst_cover.clone(), burst_member])?;
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"ios-cp-1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 1100,
        },
    )?;

    let ios_page = store.query_visible_page(Some("ios:main"), None, 10)?;
    assert_eq!(ios_page.items.len(), 2);
    let cover_row = ios_page
        .items
        .iter()
        .find(|i| i.ios_local_id.as_deref() == Some("IOS-BURST-1"))
        .ok_or("missing burst cover")?;
    assert_eq!(cover_row.subtypes_mask, (1 << 3) | (1 << 4));
    assert_eq!(cover_row.playback_style, PlaybackStyle::VideoLooping);
    assert_eq!(cover_row.burst_id.as_deref(), Some("BURST-UUID-1"));
    assert!(cover_row.represents_burst);
    assert!(!cover_row.is_favorite);

    let seq_before_fav = store.changes_since(&store_id, 0, 50)?.max_change_seq;
    burst_cover.is_favorite = true;
    let t2 = store.begin_scan("ios:main", "ios-2", ScanKind::Incremental, None, 1200)?;
    store.apply_asset_batch(&t2, &[burst_cover])?;
    store.complete_scan(
        &t2,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"ios-cp-2".to_vec(),
            media_store_version: None,
            completed_at_us: 1250,
        },
    )?;
    let fav_delta = store.changes_since(&store_id, seq_before_fav, 50)?;
    assert_eq!(fav_delta.sources.len(), 1);
    assert!(fav_delta.sources[0].is_favorite);
    assert_eq!(fav_delta.sources[0].observation_gen, 1);

    // 2. Android Pixel RAW+JPEG pair sharing original_document_id + slo-mo capture_fps_milli + instance_id edit.
    let mut raw_cover = android_asset(
        AndroidIdentity {
            volume_name: "external_primary".to_owned(),
            media_store_id: 501,
            generation_added: 10,
        },
        "DCIM/Camera/",
        "PXL_20261223_120000000.RAW-01.COVER.jpg",
        4_100_000,
        Some(1_700_100_000_000_000),
        1_700_100_000_000_000,
    );
    raw_cover.is_favorite = true;
    raw_cover.document_id = Some("xmp.did:cover-1".to_owned());
    raw_cover.original_document_id = Some("xmp.did:raw-pair-1".to_owned());
    raw_cover.instance_id = Some("xmp.iid:v1".to_owned());

    let mut raw_dng = android_asset(
        AndroidIdentity {
            volume_name: "external_primary".to_owned(),
            media_store_id: 502,
            generation_added: 10,
        },
        "DCIM/Camera/",
        "PXL_20261223_120000000.RAW-02.ORIGINAL.dng",
        24_500_000,
        Some(1_700_100_000_000_000),
        1_700_100_000_000_000,
    );
    raw_dng.mime_type = Some("image/x-adobe-dng".to_owned());
    raw_dng.document_id = Some("xmp.did:dng-1".to_owned());
    raw_dng.original_document_id = Some("xmp.did:raw-pair-1".to_owned());
    raw_dng.instance_id = Some("xmp.iid:dng-v1".to_owned());

    let mut slomo = android_asset(
        AndroidIdentity {
            volume_name: "external_primary".to_owned(),
            media_store_id: 503,
            generation_added: 11,
        },
        "DCIM/Camera/",
        "PXL_20261223_120500000.mp4",
        55_000_000,
        Some(1_700_200_000_000_000),
        1_700_200_000_000_000,
    );
    slomo.media_type = MediaType::Video;
    slomo.mime_type = Some("video/mp4".to_owned());
    slomo.duration_ms = Some(12_500);
    slomo.capture_fps_milli = Some(240_000);
    slomo.is_drm = true;

    let ta1 = store.begin_scan(
        "external_primary",
        "and-raw-1",
        ScanKind::Full,
        Some("ms-1"),
        2000,
    )?;
    store.apply_asset_batch(&ta1, &[raw_cover.clone(), raw_dng, slomo])?;
    store.complete_scan(
        &ta1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"and-cp-raw-1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: Some("ms-1".to_owned()),
            android_albums: vec![],
            completed_at_us: 2100,
        },
    )?;

    let and_page = store.query_visible_page(Some("external_primary"), None, 10)?;
    assert_eq!(and_page.items.len(), 3);
    let paired_count = and_page
        .items
        .iter()
        .filter(|i| i.original_document_id.as_deref() == Some("xmp.did:raw-pair-1"))
        .count();
    assert_eq!(paired_count, 2);
    let slomo_row = and_page
        .items
        .iter()
        .find(|i| i.media_type == MediaType::Video)
        .ok_or("missing slomo")?;
    assert_eq!(slomo_row.capture_fps_milli, Some(240_000));
    assert!(slomo_row.is_drm);

    // Editing raw_cover changes instance_id -> bumps observation_gen.
    let seq_before_edit = store.changes_since(&store_id, 0, 50)?.max_change_seq;
    raw_cover.instance_id = Some("xmp.iid:v2".to_owned());
    let ta2 = store.begin_scan(
        "external_primary",
        "and-raw-2",
        ScanKind::Incremental,
        Some("ms-1"),
        2200,
    )?;
    store.apply_asset_batch(&ta2, &[raw_cover])?;
    store.complete_scan(
        &ta2,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"and-cp-raw-2".to_vec(),
            media_store_version: Some("ms-1".to_owned()),
            completed_at_us: 2250,
        },
    )?;
    let edit_delta = store.changes_since(&store_id, seq_before_edit, 50)?;
    assert_eq!(edit_delta.sources.len(), 1);
    assert_eq!(edit_delta.sources[0].observation_gen, 2);
    assert_eq!(
        edit_delta.sources[0].instance_id.as_deref(),
        Some("xmp.iid:v2")
    );
    Ok(())
}

#[test]
fn ddl_hash_mismatch_and_legacy_meta_trigger_schema_reset() -> TestResult {
    let dir = tempdir()?;
    let db_path = dir.path().join("local_gallery.db");

    let store = LocalGalleryStore::open(&db_path)?;
    let original_id = store.identity();
    assert_eq!(original_id.schema_version, 1);
    drop(store);

    // Mutating ddl_hash simulates any DDL change during -unstable development.
    let conn = rusqlite::Connection::open(&db_path)?;
    conn.execute(
        "UPDATE local_library_meta SET ddl_hash = '0000000000000000' WHERE singleton = 1",
        [],
    )?;
    drop(conn);

    assert!(matches!(
        LocalGalleryStore::open(&db_path),
        Err(Error::SchemaResetRequired { .. })
    ));
    let reset = LocalGalleryStore::open_or_reset(&db_path)?;
    assert_ne!(reset.identity().store_id, original_id.store_id);
    assert_eq!(reset.identity().schema_version, 1);
    drop(reset);

    // Legacy pre-ddl_hash DB on disk also triggers SchemaResetRequired and resets cleanly.
    let legacy_path = dir.path().join("legacy_local_gallery.db");
    let legacy = rusqlite::Connection::open(&legacy_path)?;
    legacy.execute_batch(
        "CREATE TABLE local_library_meta (
             singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
             store_id TEXT NOT NULL,
             schema_version INTEGER NOT NULL,
             next_change_seq INTEGER NOT NULL DEFAULT 1
         );
         INSERT INTO local_library_meta VALUES (1, 'old-store', 2, 1);",
    )?;
    drop(legacy);

    assert!(matches!(
        LocalGalleryStore::open(&legacy_path),
        Err(Error::SchemaResetRequired { .. })
    ));
    let rebuilt = LocalGalleryStore::open_or_reset(&legacy_path)?;
    assert_ne!(rebuilt.identity().store_id, "old-store");
    assert_eq!(rebuilt.identity().schema_version, 1);
    Ok(())
}
