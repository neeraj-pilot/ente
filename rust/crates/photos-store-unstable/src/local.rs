use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::sync::Mutex;

use rusqlite::{Connection, OptionalExtension, Transaction, params};

use crate::schema::init_or_validate;
use crate::{
    AndroidIdentity, AndroidLiveIdentity, AssetAvailability, BatchApplyReport, CaptureTimeSource,
    ChangedAlbum, ChangedSource, ChangesBatch, DeviceAlbumSummary, DisplayTimeSource, Error,
    IosAlbumEvent, IosIncrementalBatch, LazyMetadataUpdate, LocalStoreIdentity, MediaType,
    PlatformKind, PlaybackStyle, Result, ScanCompleteReport, ScanCompletionOutcome, ScanKind,
    ScanTicket, ScannedAlbum, ScannedAsset, ScopeState, TimelineCursor, UnseenPolicy, VisibleAsset,
    VisiblePage,
};

pub struct LocalGalleryStore {
    conn: Mutex<Connection>,
    identity: LocalStoreIdentity,
}

impl LocalGalleryStore {
    /// Wraps a consumer-opened `rusqlite::Connection` (encryption-agnostic).
    pub fn from_connection(mut conn: Connection) -> Result<Self> {
        let identity = init_or_validate(&mut conn)?;
        Ok(Self {
            conn: Mutex::new(conn),
            identity,
        })
    }

    /// Opens `local/local_gallery.db`, failing with `Error::SchemaResetRequired`
    /// if the on-disk schema version does not match.
    pub fn open(path: impl AsRef<Path>) -> Result<Self> {
        let path = path.as_ref();
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        let conn = Connection::open(path)?;
        Self::from_connection(conn)
    }

    /// Opens `local/local_gallery.db`, dropping and rebuilding the file with a
    /// fresh `store_id` UUID on schema-version mismatch or corrupt `-unstable` DB.
    pub fn open_or_reset(path: impl AsRef<Path>) -> Result<Self> {
        let path = path.as_ref();
        match Self::open(path) {
            Ok(store) => Ok(store),
            Err(Error::SchemaResetRequired { .. } | Error::Sqlite(_)) => {
                remove_sqlite_files(path)?;
                Self::open(path)
            }
            Err(other) => Err(other),
        }
    }

    pub fn identity(&self) -> LocalStoreIdentity {
        self.identity.clone()
    }

    pub fn scope_state(&self, scope_key: &str) -> Result<Option<ScopeState>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT scope_key, library_epoch, visibility_epoch, media_store_version, \
                    checkpoint_blob, active_scan_id, last_full_reconcile_at \
             FROM local_library_state WHERE scope_key = ?1",
            params![scope_key],
            |row| {
                Ok(ScopeState {
                    scope_key: row.get(0)?,
                    library_epoch: row.get(1)?,
                    visibility_epoch: row.get(2)?,
                    media_store_version: row.get(3)?,
                    checkpoint_blob: row.get(4)?,
                    active_scan_id: row.get(5)?,
                    last_full_reconcile_at: row.get(6)?,
                })
            },
        )
        .optional()
        .map_err(Into::into)
    }

    /// Immediately bumps `visibility_epoch` for `scope_key`, clearing any active
    /// scan and quarantining unverified rows from display without marking them
    /// permanently deleted or advancing the checkpoint.
    pub fn notify_permission_narrowed(&self, scope_key: &str, now_us: i64) -> Result<i64> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        ensure_scope_row(&tx, scope_key, now_us)?;
        tx.execute(
            "UPDATE local_library_state \
             SET visibility_epoch = visibility_epoch + 1, \
                 active_scan_id = NULL, \
                 active_scan_kind = NULL, \
                 updated_at = ?2 \
             WHERE scope_key = ?1",
            params![scope_key, now_us],
        )?;
        let new_epoch: i64 = tx.query_row(
            "SELECT visibility_epoch FROM local_library_state WHERE scope_key = ?1",
            params![scope_key],
            |row| row.get(0),
        )?;
        tx.commit()?;
        Ok(new_epoch)
    }

    pub fn begin_scan(
        &self,
        scope_key: &str,
        scan_id: &str,
        kind: ScanKind,
        media_store_version: Option<&str>,
        now_us: i64,
    ) -> Result<ScanTicket> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        ensure_scope_row(&tx, scope_key, now_us)?;
        let (library_epoch, visibility_epoch, stored_ms_ver): (i64, i64, Option<String>) = tx
            .query_row(
                "SELECT library_epoch, visibility_epoch, media_store_version \
                 FROM local_library_state WHERE scope_key = ?1",
                params![scope_key],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )?;
        let media_store_version_changed = match (stored_ms_ver.as_deref(), media_store_version) {
            (Some(prev), Some(curr)) => prev != curr,
            _ => false,
        };
        tx.execute(
            "UPDATE local_library_state \
             SET active_scan_id = ?2, active_scan_kind = ?3, updated_at = ?4 \
             WHERE scope_key = ?1",
            params![scope_key, scan_id, kind.as_str(), now_us],
        )?;
        tx.commit()?;
        Ok(ScanTicket {
            scope_key: scope_key.to_owned(),
            scan_id: scan_id.to_owned(),
            kind,
            library_epoch,
            visibility_epoch,
            media_store_version_changed,
        })
    }

    pub fn apply_asset_batch(
        &self,
        ticket: &ScanTicket,
        assets: &[ScannedAsset],
    ) -> Result<BatchApplyReport> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        verify_active_ticket(&tx, ticket)?;

        let mut report = BatchApplyReport {
            upserted: 0,
            revived: 0,
            rematched: 0,
            deleted: 0,
            marked_unavailable: 0,
        };
        for asset in assets {
            let outcome = upsert_asset(&tx, ticket, asset)?;
            report.upserted += 1;
            if outcome.revived {
                report.revived += 1;
            }
            if outcome.rematched {
                report.rematched += 1;
            }
        }
        tx.commit()?;
        Ok(report)
    }

    pub fn apply_ios_album_event(&self, ticket: &ScanTicket, event: &IosAlbumEvent) -> Result<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        verify_active_ticket(&tx, ticket)?;
        apply_ios_album_event_tx(&tx, ticket, event, ticket.kind == ScanKind::Incremental)?;
        tx.commit()?;
        Ok(())
    }

    pub fn apply_ios_incremental_batch(
        &self,
        ticket: &ScanTicket,
        batch: &IosIncrementalBatch,
    ) -> Result<BatchApplyReport> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        verify_active_ticket(&tx, ticket)?;

        let mut report = BatchApplyReport {
            upserted: 0,
            revived: 0,
            rematched: 0,
            deleted: 0,
            marked_unavailable: 0,
        };

        for asset in &batch.upserted_assets {
            let outcome = upsert_asset(&tx, ticket, asset)?;
            report.upserted += 1;
            if outcome.revived {
                report.revived += 1;
            }
            if outcome.rematched {
                report.rematched += 1;
            }
        }

        for deleted_id in &batch.deleted_asset_ids {
            let seq = next_change_seq(&tx)?;
            let changed = tx.execute(
                "UPDATE local_sources \
                 SET availability = ?1, change_seq = ?2 \
                 WHERE library_epoch = ?3 AND ios_local_id = ?4 AND availability != ?1",
                params![
                    AssetAvailability::DeletedOrHidden.to_i64(),
                    seq,
                    ticket.library_epoch,
                    deleted_id,
                ],
            )?;
            report.deleted += changed as u64;
        }

        for unavail_id in &batch.unavailable_asset_ids {
            let seq = next_change_seq(&tx)?;
            let changed = tx.execute(
                "UPDATE local_sources \
                 SET availability = ?1, change_seq = ?2 \
                 WHERE library_epoch = ?3 AND ios_local_id = ?4 AND availability != ?1",
                params![
                    AssetAvailability::LimitedUnseen.to_i64(),
                    seq,
                    ticket.library_epoch,
                    unavail_id,
                ],
            )?;
            report.marked_unavailable += changed as u64;
        }

        for event in &batch.album_events {
            apply_ios_album_event_tx(&tx, ticket, event, true)?;
        }

        for album_key in &batch.deleted_album_keys {
            let seq = next_change_seq(&tx)?;
            tx.execute(
                "UPDATE device_albums SET is_deleted = 1, change_seq = ?2 WHERE album_key = ?1",
                params![album_key, seq],
            )?;
            tx.execute(
                "DELETE FROM device_album_memberships WHERE album_key = ?1",
                params![album_key],
            )?;
        }

        if let Some(checkpoint) = &batch.checkpoint_blob {
            tx.execute(
                "UPDATE local_library_state SET checkpoint_blob = ?2 WHERE scope_key = ?1",
                params![ticket.scope_key, checkpoint],
            )?;
        }

        tx.commit()?;
        Ok(report)
    }

    /// Streams an Android `streamLiveIdentities` page ordered by `_ID > ?` and
    /// tombstones stored Android rows in `(min_id_exclusive, max_id_inclusive]`
    /// whose `(media_store_id, generation_added)` is absent from `live_identities`.
    pub fn apply_android_identity_sweep_page(
        &self,
        ticket: &ScanTicket,
        min_id_exclusive: i64,
        max_id_inclusive: Option<i64>,
        live_identities: &[AndroidLiveIdentity],
    ) -> Result<u64> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        verify_active_ticket(&tx, ticket)?;

        let live_set: HashSet<(i64, i64)> = live_identities
            .iter()
            .map(|id| (id.media_store_id, id.generation_added))
            .collect();

        let existing: Vec<(i64, i64, i64)> = match max_id_inclusive {
            Some(max_id) => {
                let mut stmt = tx.prepare(
                    "SELECT source_id, media_store_id, generation_added \
                     FROM local_sources \
                     WHERE scope_key = ?1 AND library_epoch = ?2 \
                       AND media_store_id IS NOT NULL \
                       AND media_store_id > ?3 AND media_store_id <= ?4 \
                       AND availability != ?5",
                )?;
                let rows = stmt.query_map(
                    params![
                        ticket.scope_key,
                        ticket.library_epoch,
                        min_id_exclusive,
                        max_id,
                        AssetAvailability::DeletedOrHidden.to_i64(),
                    ],
                    |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
                )?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            }
            None => {
                let mut stmt = tx.prepare(
                    "SELECT source_id, media_store_id, generation_added \
                     FROM local_sources \
                     WHERE scope_key = ?1 AND library_epoch = ?2 \
                       AND media_store_id IS NOT NULL \
                       AND media_store_id > ?3 \
                       AND availability != ?4",
                )?;
                let rows = stmt.query_map(
                    params![
                        ticket.scope_key,
                        ticket.library_epoch,
                        min_id_exclusive,
                        AssetAvailability::DeletedOrHidden.to_i64(),
                    ],
                    |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
                )?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            }
        };

        let mut tombstoned = 0_u64;
        for (source_id, media_store_id, generation_added) in existing {
            if !live_set.contains(&(media_store_id, generation_added)) {
                let seq = next_change_seq(&tx)?;
                tx.execute(
                    "UPDATE local_sources SET availability = ?2, change_seq = ?3 \
                     WHERE source_id = ?1",
                    params![source_id, AssetAvailability::DeletedOrHidden.to_i64(), seq],
                )?;
                tombstoned += 1;
            }
        }

        tx.commit()?;
        Ok(tombstoned)
    }

    pub fn complete_scan(
        &self,
        ticket: &ScanTicket,
        outcome: &ScanCompletionOutcome,
    ) -> Result<ScanCompleteReport> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        verify_active_ticket(&tx, ticket)?;

        let report = match outcome {
            ScanCompletionOutcome::FullCompleted {
                checkpoint_blob,
                unseen_policy,
                media_store_version,
                android_albums,
                completed_at_us,
            } => {
                let target_avail = match unseen_policy {
                    UnseenPolicy::MarkDeletedOrHidden => AssetAvailability::DeletedOrHidden,
                    UnseenPolicy::MarkAccessLost => AssetAvailability::LimitedUnseen,
                };
                let unseen_ids: Vec<i64> = {
                    let mut stmt = tx.prepare(
                        "SELECT source_id FROM local_sources \
                         WHERE scope_key = ?1 AND library_epoch = ?2 \
                           AND (last_seen_scan_id IS NULL OR last_seen_scan_id != ?3) \
                           AND availability != ?4",
                    )?;
                    let rows = stmt.query_map(
                        params![
                            ticket.scope_key,
                            ticket.library_epoch,
                            ticket.scan_id,
                            target_avail.to_i64(),
                        ],
                        |row| row.get(0),
                    )?;
                    rows.collect::<std::result::Result<Vec<_>, _>>()?
                };
                let unseen_marked = unseen_ids.len() as u64;
                for source_id in unseen_ids {
                    let seq = next_change_seq(&tx)?;
                    tx.execute(
                        "UPDATE local_sources SET availability = ?2, change_seq = ?3 \
                         WHERE source_id = ?1",
                        params![source_id, target_avail.to_i64(), seq],
                    )?;
                }

                // Finalize albums for this scope.
                let is_android: bool = tx.query_row(
                    "SELECT EXISTS(SELECT 1 FROM local_sources \
                     WHERE scope_key = ?1 AND platform_kind = 'android')",
                    params![ticket.scope_key],
                    |row| row.get(0),
                )?;
                if is_android || !android_albums.is_empty() {
                    rebuild_android_albums_tx(&tx, ticket, android_albums)?;
                } else {
                    finalize_ios_albums_full_tx(&tx, ticket)?;
                }

                tx.execute(
                    "UPDATE local_library_state \
                     SET checkpoint_blob = ?2, \
                         media_store_version = COALESCE(?3, media_store_version), \
                         active_scan_id = NULL, \
                         active_scan_kind = NULL, \
                         last_full_reconcile_at = ?4, \
                         updated_at = ?4 \
                     WHERE scope_key = ?1",
                    params![
                        ticket.scope_key,
                        checkpoint_blob,
                        media_store_version,
                        completed_at_us,
                    ],
                )?;

                ScanCompleteReport {
                    unseen_marked,
                    visibility_epoch: ticket.visibility_epoch,
                    evict_previews: false,
                    checkpoint_advanced: true,
                }
            }
            ScanCompletionOutcome::IncrementalApplied {
                checkpoint_blob,
                media_store_version,
                completed_at_us,
            } => {
                let is_android: bool = tx.query_row(
                    "SELECT EXISTS(SELECT 1 FROM local_sources \
                     WHERE scope_key = ?1 AND platform_kind = 'android')",
                    params![ticket.scope_key],
                    |row| row.get(0),
                )?;
                if is_android {
                    rebuild_android_albums_tx(&tx, ticket, &[])?;
                }
                tx.execute(
                    "UPDATE local_library_state \
                     SET checkpoint_blob = ?2, \
                         media_store_version = COALESCE(?3, media_store_version), \
                         active_scan_id = NULL, \
                         active_scan_kind = NULL, \
                         updated_at = ?4 \
                     WHERE scope_key = ?1",
                    params![
                        ticket.scope_key,
                        checkpoint_blob,
                        media_store_version,
                        completed_at_us,
                    ],
                )?;
                ScanCompleteReport {
                    unseen_marked: 0,
                    visibility_epoch: ticket.visibility_epoch,
                    evict_previews: false,
                    checkpoint_advanced: true,
                }
            }
            ScanCompletionOutcome::AccessLost { completed_at_us } => {
                let new_epoch = ticket.visibility_epoch + 1;
                let affected_ids: Vec<i64> = {
                    let mut stmt = tx.prepare(
                        "SELECT source_id FROM local_sources \
                         WHERE scope_key = ?1 AND library_epoch = ?2 AND availability != ?3",
                    )?;
                    let rows = stmt.query_map(
                        params![
                            ticket.scope_key,
                            ticket.library_epoch,
                            AssetAvailability::LimitedUnseen.to_i64(),
                        ],
                        |row| row.get(0),
                    )?;
                    rows.collect::<std::result::Result<Vec<_>, _>>()?
                };
                let unseen_marked = affected_ids.len() as u64;
                for source_id in affected_ids {
                    let seq = next_change_seq(&tx)?;
                    tx.execute(
                        "UPDATE local_sources SET availability = ?2, change_seq = ?3 \
                         WHERE source_id = ?1",
                        params![source_id, AssetAvailability::LimitedUnseen.to_i64(), seq],
                    )?;
                }
                tx.execute(
                    "UPDATE local_library_state \
                     SET visibility_epoch = ?2, \
                         active_scan_id = NULL, \
                         active_scan_kind = NULL, \
                         updated_at = ?3 \
                     WHERE scope_key = ?1",
                    params![ticket.scope_key, new_epoch, completed_at_us],
                )?;
                ScanCompleteReport {
                    unseen_marked,
                    visibility_epoch: new_epoch,
                    evict_previews: true,
                    checkpoint_advanced: false,
                }
            }
            ScanCompletionOutcome::InvalidatedPermissionOrVisibility { completed_at_us } => {
                // Keep old checkpoint and never mark deleted. Bump visibility_epoch so
                // unverified rows vanish from display immediately until re-attested.
                let new_epoch = ticket.visibility_epoch + 1;
                tx.execute(
                    "UPDATE local_library_state \
                     SET visibility_epoch = ?2, \
                         active_scan_id = NULL, \
                         active_scan_kind = NULL, \
                         updated_at = ?3 \
                     WHERE scope_key = ?1",
                    params![ticket.scope_key, new_epoch, completed_at_us],
                )?;
                ScanCompleteReport {
                    unseen_marked: 0,
                    visibility_epoch: new_epoch,
                    evict_previews: true,
                    checkpoint_advanced: false,
                }
            }
            ScanCompletionOutcome::InvalidatedTransient {
                volume_offline,
                completed_at_us,
            } => {
                let mut marked_offline = 0_u64;
                if *volume_offline {
                    let ids: Vec<i64> = {
                        let mut stmt = tx.prepare(
                            "SELECT source_id FROM local_sources \
                             WHERE scope_key = ?1 AND library_epoch = ?2 AND availability = ?3",
                        )?;
                        let rows = stmt.query_map(
                            params![
                                ticket.scope_key,
                                ticket.library_epoch,
                                AssetAvailability::Available.to_i64(),
                            ],
                            |row| row.get(0),
                        )?;
                        rows.collect::<std::result::Result<Vec<_>, _>>()?
                    };
                    marked_offline = ids.len() as u64;
                    for source_id in ids {
                        let seq = next_change_seq(&tx)?;
                        tx.execute(
                            "UPDATE local_sources SET availability = ?2, change_seq = ?3 \
                             WHERE source_id = ?1",
                            params![source_id, AssetAvailability::VolumeOffline.to_i64(), seq],
                        )?;
                    }
                }
                tx.execute(
                    "UPDATE local_library_state \
                     SET active_scan_id = NULL, active_scan_kind = NULL, updated_at = ?2 \
                     WHERE scope_key = ?1",
                    params![ticket.scope_key, completed_at_us],
                )?;
                ScanCompleteReport {
                    unseen_marked: marked_offline,
                    visibility_epoch: ticket.visibility_epoch,
                    evict_previews: false,
                    checkpoint_advanced: false,
                }
            }
        };

        tx.commit()?;
        Ok(report)
    }

    pub fn query_visible_page(
        &self,
        scope_key: Option<&str>,
        cursor: Option<TimelineCursor>,
        limit: u32,
    ) -> Result<VisiblePage> {
        let conn = self.lock()?;
        let fetch_limit = i64::from(limit.max(1)) + 1;
        let items = match (scope_key, cursor) {
            (Some(scope), Some(cur)) => {
                let mut stmt = conn.prepare(
                    "SELECT ls.source_id, ls.scope_key, ls.library_epoch, st.visibility_epoch, \
                            ls.platform_kind, ls.ios_local_id, ls.volume_name, ls.media_store_id, \
                            ls.generation_added, ls.media_type, ls.subtypes_mask, \
                            ls.playback_style, ls.is_favorite, ls.is_drm, ls.capture_time_us, \
                            ls.capture_time_source, ls.display_time_us, ls.display_time_source, \
                            ls.pixel_w, ls.pixel_h, ls.duration_ms, ls.capture_fps_milli, \
                            ls.display_name, ls.relative_path, ls.mime_type, ls.revision_stamp, \
                            ls.burst_id, ls.represents_burst, ls.has_adjustments, \
                            ls.original_document_id \
                     FROM local_sources ls \
                     JOIN local_library_state st ON st.scope_key = ls.scope_key \
                     WHERE ls.scope_key = ?1 \
                       AND ls.availability = 0 \
                       AND ls.verified_visibility_epoch = st.visibility_epoch \
                       AND (ls.display_time_us, ls.source_id) < (?2, ?3) \
                     ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                     LIMIT ?4",
                )?;
                let rows = stmt.query_map(
                    params![scope, cur.display_time_us, cur.source_id, fetch_limit],
                    map_visible_asset,
                )?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            }
            (Some(scope), None) => {
                let mut stmt = conn.prepare(
                    "SELECT ls.source_id, ls.scope_key, ls.library_epoch, st.visibility_epoch, \
                            ls.platform_kind, ls.ios_local_id, ls.volume_name, ls.media_store_id, \
                            ls.generation_added, ls.media_type, ls.subtypes_mask, \
                            ls.playback_style, ls.is_favorite, ls.is_drm, ls.capture_time_us, \
                            ls.capture_time_source, ls.display_time_us, ls.display_time_source, \
                            ls.pixel_w, ls.pixel_h, ls.duration_ms, ls.capture_fps_milli, \
                            ls.display_name, ls.relative_path, ls.mime_type, ls.revision_stamp, \
                            ls.burst_id, ls.represents_burst, ls.has_adjustments, \
                            ls.original_document_id \
                     FROM local_sources ls \
                     JOIN local_library_state st ON st.scope_key = ls.scope_key \
                     WHERE ls.scope_key = ?1 \
                       AND ls.availability = 0 \
                       AND ls.verified_visibility_epoch = st.visibility_epoch \
                     ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                     LIMIT ?2",
                )?;
                let rows = stmt.query_map(params![scope, fetch_limit], map_visible_asset)?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            }
            (None, Some(cur)) => {
                let mut stmt = conn.prepare(
                    "SELECT ls.source_id, ls.scope_key, ls.library_epoch, st.visibility_epoch, \
                            ls.platform_kind, ls.ios_local_id, ls.volume_name, ls.media_store_id, \
                            ls.generation_added, ls.media_type, ls.subtypes_mask, \
                            ls.playback_style, ls.is_favorite, ls.is_drm, ls.capture_time_us, \
                            ls.capture_time_source, ls.display_time_us, ls.display_time_source, \
                            ls.pixel_w, ls.pixel_h, ls.duration_ms, ls.capture_fps_milli, \
                            ls.display_name, ls.relative_path, ls.mime_type, ls.revision_stamp, \
                            ls.burst_id, ls.represents_burst, ls.has_adjustments, \
                            ls.original_document_id \
                     FROM local_sources ls \
                     JOIN local_library_state st ON st.scope_key = ls.scope_key \
                     WHERE ls.availability = 0 \
                       AND ls.verified_visibility_epoch = st.visibility_epoch \
                       AND (ls.display_time_us, ls.source_id) < (?1, ?2) \
                     ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                     LIMIT ?3",
                )?;
                let rows = stmt.query_map(
                    params![cur.display_time_us, cur.source_id, fetch_limit],
                    map_visible_asset,
                )?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            }
            (None, None) => {
                let mut stmt = conn.prepare(
                    "SELECT ls.source_id, ls.scope_key, ls.library_epoch, st.visibility_epoch, \
                            ls.platform_kind, ls.ios_local_id, ls.volume_name, ls.media_store_id, \
                            ls.generation_added, ls.media_type, ls.subtypes_mask, \
                            ls.playback_style, ls.is_favorite, ls.is_drm, ls.capture_time_us, \
                            ls.capture_time_source, ls.display_time_us, ls.display_time_source, \
                            ls.pixel_w, ls.pixel_h, ls.duration_ms, ls.capture_fps_milli, \
                            ls.display_name, ls.relative_path, ls.mime_type, ls.revision_stamp, \
                            ls.burst_id, ls.represents_burst, ls.has_adjustments, \
                            ls.original_document_id \
                     FROM local_sources ls \
                     JOIN local_library_state st ON st.scope_key = ls.scope_key \
                     WHERE ls.availability = 0 \
                       AND ls.verified_visibility_epoch = st.visibility_epoch \
                     ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                     LIMIT ?1",
                )?;
                let rows = stmt.query_map(params![fetch_limit], map_visible_asset)?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            }
        };

        let page_len = limit.max(1) as usize;
        let has_more = items.len() > page_len;
        let mut page_items = items;
        if has_more {
            page_items.truncate(page_len);
        }
        let next_cursor = if has_more {
            page_items.last().map(|item| TimelineCursor {
                display_time_us: item.display_time_us,
                source_id: item.source_id,
            })
        } else {
            None
        };
        Ok(VisiblePage {
            items: page_items,
            next_cursor,
        })
    }

    /// Revalidates that `source_id` is still available and verified under both the
    /// scope's current `visibility_epoch` and the preview request's `expected_visibility_epoch`.
    pub fn check_asset_visible(
        &self,
        source_id: i64,
        expected_visibility_epoch: i64,
    ) -> Result<bool> {
        let conn = self.lock()?;
        let visible: bool = conn.query_row(
            "SELECT EXISTS( \
                SELECT 1 FROM local_sources ls \
                JOIN local_library_state st ON st.scope_key = ls.scope_key \
                WHERE ls.source_id = ?1 \
                  AND ls.availability = 0 \
                  AND st.visibility_epoch = ?2 \
                  AND ls.verified_visibility_epoch = st.visibility_epoch \
            )",
            params![source_id, expected_visibility_epoch],
            |row| row.get(0),
        )?;
        Ok(visible)
    }

    pub fn list_albums(&self, scope_key: Option<&str>) -> Result<Vec<DeviceAlbumSummary>> {
        let conn = self.lock()?;
        let map_row = |row: &rusqlite::Row<'_>| {
            let kind_str: String = row.get(2)?;
            let count: i64 = row.get(6)?;
            Ok(DeviceAlbumSummary {
                album_key: row.get(0)?,
                scope_key: row.get(1)?,
                platform_kind: PlatformKind::parse(&kind_str),
                title: row.get(3)?,
                album_kind: row.get(4)?,
                relative_path: row.get(5)?,
                visible_count: count.max(0) as u64,
                cover_source_id: row.get(7)?,
            })
        };

        let cte_all = "WITH ranked AS ( \
                           SELECT dam.album_key, ls.source_id, \
                                  ROW_NUMBER() OVER ( \
                                      PARTITION BY dam.album_key \
                                      ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                                  ) AS rn \
                           FROM device_album_memberships dam \
                           JOIN local_sources ls ON ls.source_id = dam.source_id \
                           JOIN local_library_state st ON st.scope_key = ls.scope_key \
                           WHERE ls.availability = 0 \
                             AND ls.verified_visibility_epoch = st.visibility_epoch \
                       ), agg AS ( \
                           SELECT album_key, COUNT(*) AS visible_count, \
                                  MAX(CASE WHEN rn = 1 THEN source_id END) AS cover_id \
                           FROM ranked GROUP BY album_key \
                       ) \
                       SELECT da.album_key, da.scope_key, da.platform_kind, da.title, \
                              da.album_kind, da.relative_path, \
                              COALESCE(agg.visible_count, 0) AS visible_count, agg.cover_id \
                       FROM device_albums da \
                       LEFT JOIN agg ON agg.album_key = da.album_key \
                       WHERE da.is_deleted = 0 \
                       ORDER BY da.title ASC, da.album_key ASC";

        let cte_scoped = "WITH ranked AS ( \
                              SELECT dam.album_key, ls.source_id, \
                                     ROW_NUMBER() OVER ( \
                                         PARTITION BY dam.album_key \
                                         ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                                     ) AS rn \
                              FROM device_album_memberships dam \
                              JOIN local_sources ls ON ls.source_id = dam.source_id \
                              JOIN local_library_state st ON st.scope_key = ls.scope_key \
                              WHERE ls.scope_key = ?1 \
                                AND ls.availability = 0 \
                                AND ls.verified_visibility_epoch = st.visibility_epoch \
                          ), agg AS ( \
                              SELECT album_key, COUNT(*) AS visible_count, \
                                     MAX(CASE WHEN rn = 1 THEN source_id END) AS cover_id \
                              FROM ranked GROUP BY album_key \
                          ) \
                          SELECT da.album_key, da.scope_key, da.platform_kind, da.title, \
                                 da.album_kind, da.relative_path, \
                                 COALESCE(agg.visible_count, 0) AS visible_count, agg.cover_id \
                          FROM device_albums da \
                          LEFT JOIN agg ON agg.album_key = da.album_key \
                          WHERE da.is_deleted = 0 AND da.scope_key = ?1 \
                          ORDER BY da.title ASC, da.album_key ASC";

        match scope_key {
            Some(scope) => {
                let mut stmt = conn.prepare(cte_scoped)?;
                let rows = stmt.query_map(params![scope], map_row)?;
                rows.collect::<std::result::Result<Vec<_>, _>>()
                    .map_err(Into::into)
            }
            None => {
                let mut stmt = conn.prepare(cte_all)?;
                let rows = stmt.query_map([], map_row)?;
                rows.collect::<std::result::Result<Vec<_>, _>>()
                    .map_err(Into::into)
            }
        }
    }

    /// Streams changes with `change_seq > after_change_seq`, validating both
    /// `expected_store_id` and rollback safety (`after_change_seq <= store_max`).
    pub fn changes_since(
        &self,
        expected_store_id: &str,
        after_change_seq: i64,
        limit: u32,
    ) -> Result<ChangesBatch> {
        if expected_store_id != self.identity.store_id {
            return Err(Error::StoreIdMismatch {
                expected: expected_store_id.to_owned(),
                actual: self.identity.store_id.clone(),
            });
        }
        let conn = self.lock()?;
        let next_seq: i64 = conn.query_row(
            "SELECT next_change_seq FROM local_library_meta WHERE singleton = 1",
            [],
            |row| row.get(0),
        )?;
        let store_max = (next_seq - 1).max(0);
        if after_change_seq > store_max {
            return Err(Error::CursorAheadOfStore {
                cursor: after_change_seq,
                store_max,
            });
        }

        let fetch_limit = i64::from(limit.max(1));
        let sources = {
            let mut stmt = conn.prepare(
                "SELECT source_id, change_seq, scope_key, library_epoch, verified_visibility_epoch, \
                        platform_kind, ios_local_id, volume_name, media_store_id, generation_added, \
                        media_type, subtypes_mask, playback_style, is_favorite, is_drm, \
                        capture_time_us, capture_time_source, display_time_us, \
                        display_time_source, availability, observation_gen, has_adjustments, \
                        burst_id, represents_burst, mime_type, capture_fps_milli, document_id, \
                        original_document_id, instance_id, revision_stamp, cloud_id, \
                        adjustment_hash, content_hash \
                 FROM local_sources \
                 WHERE change_seq > ?1 \
                 ORDER BY change_seq ASC \
                 LIMIT ?2",
            )?;
            let rows = stmt.query_map(params![after_change_seq, fetch_limit], |row| {
                let kind_str: String = row.get(5)?;
                let vol: Option<String> = row.get(7)?;
                let ms_id: Option<i64> = row.get(8)?;
                let gen_add: Option<i64> = row.get(9)?;
                let android_identity = match (vol, ms_id, gen_add) {
                    (Some(volume_name), Some(media_store_id), Some(generation_added)) => {
                        Some(AndroidIdentity {
                            volume_name,
                            media_store_id,
                            generation_added,
                        })
                    }
                    _ => None,
                };
                let cap_src: String = row.get(16)?;
                let disp_src: String = row.get(18)?;
                Ok(ChangedSource {
                    source_id: row.get(0)?,
                    change_seq: row.get(1)?,
                    scope_key: row.get(2)?,
                    library_epoch: row.get(3)?,
                    verified_visibility_epoch: row.get(4)?,
                    platform_kind: PlatformKind::parse(&kind_str),
                    ios_local_id: row.get(6)?,
                    android_identity,
                    media_type: MediaType::from_i64(row.get(10)?),
                    subtypes_mask: row.get(11)?,
                    playback_style: PlaybackStyle::from_i64(row.get(12)?),
                    is_favorite: row.get::<_, i64>(13)? != 0,
                    is_drm: row.get::<_, i64>(14)? != 0,
                    capture_time_us: row.get(15)?,
                    capture_time_source: CaptureTimeSource::parse(&cap_src),
                    display_time_us: row.get(17)?,
                    display_time_source: DisplayTimeSource::parse(&disp_src),
                    availability: AssetAvailability::from_i64(row.get(19)?),
                    observation_gen: row.get(20)?,
                    has_adjustments: row.get::<_, i64>(21)? != 0,
                    burst_id: row.get(22)?,
                    represents_burst: row.get::<_, i64>(23)? != 0,
                    mime_type: row.get(24)?,
                    capture_fps_milli: row.get(25)?,
                    document_id: row.get(26)?,
                    original_document_id: row.get(27)?,
                    instance_id: row.get(28)?,
                    revision_stamp: row.get(29)?,
                    cloud_id: row.get(30)?,
                    adjustment_hash: row.get(31)?,
                    content_hash: row.get(32)?,
                })
            })?;
            rows.collect::<std::result::Result<Vec<_>, _>>()?
        };

        let albums = {
            let mut stmt = conn.prepare(
                "SELECT album_key, change_seq, scope_key, title, relative_path, is_deleted \
                 FROM device_albums \
                 WHERE change_seq > ?1 \
                 ORDER BY change_seq ASC \
                 LIMIT ?2",
            )?;
            let rows = stmt.query_map(params![after_change_seq, fetch_limit], |row| {
                let deleted: i64 = row.get(5)?;
                Ok(ChangedAlbum {
                    album_key: row.get(0)?,
                    change_seq: row.get(1)?,
                    scope_key: row.get(2)?,
                    title: row.get(3)?,
                    relative_path: row.get(4)?,
                    is_deleted: deleted != 0,
                })
            })?;
            rows.collect::<std::result::Result<Vec<_>, _>>()?
        };

        Ok(ChangesBatch {
            store_id: self.identity.store_id.clone(),
            max_change_seq: store_max,
            sources,
            albums,
        })
    }

    pub fn update_lazy_metadata(
        &self,
        source_id: i64,
        update: &LazyMetadataUpdate,
    ) -> Result<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        let seq = next_change_seq(&tx)?;
        let rows = tx.execute(
            "UPDATE local_sources \
             SET display_name    = COALESCE(?2, display_name), \
                 size_bytes      = COALESCE(?3, size_bytes), \
                 cloud_id        = COALESCE(?4, cloud_id), \
                 adjustment_hash = COALESCE(?5, adjustment_hash), \
                 content_hash    = COALESCE(?6, content_hash), \
                 image_hash      = COALESCE(?7, image_hash), \
                 video_hash      = COALESCE(?8, video_hash), \
                 hash_obs_gen    = COALESCE(?9, hash_obs_gen), \
                 change_seq      = ?10 \
             WHERE source_id = ?1",
            params![
                source_id,
                update.display_name,
                update.size_bytes,
                update.cloud_id,
                update.adjustment_hash,
                update.content_hash,
                update.image_hash,
                update.video_hash,
                update.hash_obs_gen,
                seq,
            ],
        )?;
        tx.commit()?;
        Ok(rows > 0)
    }

    /// Backfills Tier 2 Android EXIF `DateTimeOriginal` for rows whose OS
    /// `DATE_TAKEN` was null, without overwriting an authoritative OS capture date.
    pub fn update_exif_capture_time(&self, source_id: i64, capture_time_us: i64) -> Result<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        let seq = next_change_seq(&tx)?;
        let rows = tx.execute(
            "UPDATE local_sources \
             SET capture_time_us = ?2, \
                 capture_time_source = ?3, \
                 display_time_us = CASE WHEN display_time_source != 'capture' THEN ?2 ELSE display_time_us END, \
                 display_time_source = CASE WHEN display_time_source != 'capture' THEN 'capture' ELSE display_time_source END, \
                 change_seq = ?4 \
             WHERE source_id = ?1 AND capture_time_us IS NULL",
            params![
                source_id,
                capture_time_us,
                CaptureTimeSource::ExifDto.as_str(),
                seq,
            ],
        )?;
        tx.commit()?;
        Ok(rows > 0)
    }

    fn lock(&self) -> Result<std::sync::MutexGuard<'_, Connection>> {
        self.conn.lock().map_err(|_| Error::LockPoisoned)
    }
}

struct UpsertOutcome {
    revived: bool,
    rematched: bool,
}

fn ensure_scope_row(tx: &Transaction<'_>, scope_key: &str, now_us: i64) -> Result<()> {
    tx.execute(
        "INSERT OR IGNORE INTO local_library_state \
         (scope_key, library_epoch, visibility_epoch, updated_at) \
         VALUES (?1, 1, 1, ?2)",
        params![scope_key, now_us],
    )?;
    Ok(())
}

fn verify_active_ticket(tx: &Transaction<'_>, ticket: &ScanTicket) -> Result<()> {
    let row: Option<(i64, i64, Option<String>)> = tx
        .query_row(
            "SELECT library_epoch, visibility_epoch, active_scan_id \
             FROM local_library_state WHERE scope_key = ?1",
            params![ticket.scope_key],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;
    let Some((lib_epoch, vis_epoch, active_scan_id)) = row else {
        return Err(Error::StaleScan {
            scope_key: ticket.scope_key.clone(),
        });
    };
    if lib_epoch != ticket.library_epoch
        || vis_epoch != ticket.visibility_epoch
        || active_scan_id.as_deref() != Some(ticket.scan_id.as_str())
    {
        return Err(Error::StaleScan {
            scope_key: ticket.scope_key.clone(),
        });
    }
    Ok(())
}

fn next_change_seq(tx: &Transaction<'_>) -> Result<i64> {
    let seq: i64 = tx.query_row(
        "SELECT next_change_seq FROM local_library_meta WHERE singleton = 1",
        [],
        |row| row.get(0),
    )?;
    tx.execute(
        "UPDATE local_library_meta SET next_change_seq = ?1 WHERE singleton = 1",
        params![seq + 1],
    )?;
    Ok(seq)
}

fn upsert_asset(
    tx: &Transaction<'_>,
    ticket: &ScanTicket,
    asset: &ScannedAsset,
) -> Result<UpsertOutcome> {
    let existing = match asset.platform_kind {
        PlatformKind::Ios => {
            let ios_id = asset
                .ios_local_id
                .as_deref()
                .ok_or(Error::InvalidLocator("missing ios_local_id for iOS asset"))?;
            find_existing_ios(tx, ticket.library_epoch, ios_id)?
        }
        PlatformKind::Android => {
            let id = asset
                .android_identity
                .as_ref()
                .ok_or(Error::InvalidLocator(
                    "missing android_identity for Android asset",
                ))?;
            find_existing_android(tx, ticket, id, asset)?
        }
    };

    let (vol, ms_id, gen_add) = match &asset.android_identity {
        Some(id) => (
            Some(id.volume_name.as_str()),
            Some(id.media_store_id),
            Some(id.generation_added),
        ),
        None => (None, None, None),
    };

    if let Some(found) = existing {
        let changed = found.row_changed(ticket, asset);
        let epoch_changed = found.verified_visibility_epoch != ticket.visibility_epoch;

        if !changed {
            // Suppress no-op writes and change_seq/observation_gen bumps (e.g. iCloud
            // download cache noise and unchanged full-scan re-observations).
            if ticket.kind == ScanKind::Incremental && !epoch_changed {
                return Ok(UpsertOutcome {
                    revived: false,
                    rematched: false,
                });
            }
            if epoch_changed {
                let seq = next_change_seq(tx)?;
                tx.execute(
                    "UPDATE local_sources \
                     SET change_seq = ?2, \
                         last_seen_scan_id = ?3, \
                         verified_visibility_epoch = ?4 \
                     WHERE source_id = ?1",
                    params![
                        found.source_id,
                        seq,
                        ticket.scan_id,
                        ticket.visibility_epoch
                    ],
                )?;
            } else {
                tx.execute(
                    "UPDATE local_sources SET last_seen_scan_id = ?2 WHERE source_id = ?1",
                    params![found.source_id, ticket.scan_id],
                )?;
            }
            return Ok(UpsertOutcome {
                revived: false,
                rematched: false,
            });
        }

        let seq = next_change_seq(tx)?;
        let content_touched = found.revision_stamp != asset.revision_stamp
            || found.generation_modified != asset.generation_modified
            || found.modified_at_us != asset.modified_at_us
            || found.has_adjustments != asset.has_adjustments
            || (asset.instance_id.is_some() && found.instance_id != asset.instance_id)
            || (asset.pixel_w.is_some() && found.pixel_w != asset.pixel_w)
            || (asset.pixel_h.is_some() && found.pixel_h != asset.pixel_h);
        let obs_gen = if content_touched {
            found.observation_gen + 1
        } else {
            found.observation_gen
        };
        let revived = found.availability != AssetAvailability::Available
            && asset.availability == AssetAvailability::Available;

        // Preserve filled lazy columns (display_name, size_bytes, cloud_id,
        // adjustment_hash while edited) and preserve Tier 2 EXIF capture_time_us
        // when the OS still reports NULL. Clear adjustment_hash on revert (has_adjustments = 0).
        tx.execute(
            "UPDATE local_sources \
             SET change_seq = ?2, \
                 scope_key = ?3, \
                 volume_name = COALESCE(?4, volume_name), \
                 media_store_id = COALESCE(?5, media_store_id), \
                 generation_added = COALESCE(?6, generation_added), \
                 last_seen_scan_id = ?7, \
                 verified_visibility_epoch = ?8, \
                 media_type = ?9, \
                 subtypes_mask = ?10, \
                 playback_style = ?11, \
                 source_type = ?12, \
                 is_icloud_shared = ?13, \
                 is_hidden = ?14, \
                 is_favorite = ?15, \
                 is_drm = ?16, \
                 capture_time_us = COALESCE(?17, capture_time_us), \
                 capture_time_source = CASE WHEN ?17 IS NOT NULL THEN ?18 ELSE capture_time_source END, \
                 display_time_us = CASE WHEN ?17 IS NULL AND capture_time_us IS NOT NULL THEN display_time_us ELSE ?19 END, \
                 display_time_source = CASE WHEN ?17 IS NULL AND capture_time_us IS NOT NULL THEN display_time_source ELSE ?20 END, \
                 modified_at_us = ?21, \
                 added_at_us = COALESCE(?22, added_at_us), \
                 pixel_w = COALESCE(?23, pixel_w), \
                 pixel_h = COALESCE(?24, pixel_h), \
                 orientation = COALESCE(?25, orientation), \
                 duration_ms = COALESCE(?26, duration_ms), \
                 capture_fps_milli = COALESCE(?27, capture_fps_milli), \
                 relative_path = COALESCE(?28, relative_path), \
                 mime_type = COALESCE(?29, mime_type), \
                 document_id = COALESCE(?30, document_id), \
                 original_document_id = COALESCE(?31, original_document_id), \
                 instance_id = COALESCE(?32, instance_id), \
                 revision_stamp = ?33, \
                 generation_modified = ?34, \
                 burst_id = ?35, \
                 represents_burst = ?36, \
                 has_adjustments = ?37, \
                 adjustment_hash = CASE WHEN ?37 = 0 THEN NULL ELSE adjustment_hash END, \
                 display_name = COALESCE(?38, display_name), \
                 size_bytes = COALESCE(?39, size_bytes), \
                 cloud_id = COALESCE(?40, cloud_id), \
                 observation_gen = ?41, \
                 availability = ?42 \
             WHERE source_id = ?1",
            params![
                found.source_id,
                seq,
                ticket.scope_key,
                vol,
                ms_id,
                gen_add,
                ticket.scan_id,
                ticket.visibility_epoch,
                asset.media_type.to_i64(),
                asset.subtypes_mask,
                asset.playback_style.to_i64(),
                asset.source_type,
                i64::from(asset.is_icloud_shared),
                i64::from(asset.is_hidden),
                i64::from(asset.is_favorite),
                i64::from(asset.is_drm),
                asset.capture_time_us,
                asset.capture_time_source.as_str(),
                asset.display_time_us,
                asset.display_time_source.as_str(),
                asset.modified_at_us,
                asset.added_at_us,
                asset.pixel_w,
                asset.pixel_h,
                asset.orientation,
                asset.duration_ms,
                asset.capture_fps_milli,
                asset.relative_path,
                asset.mime_type,
                asset.document_id,
                asset.original_document_id,
                asset.instance_id,
                asset.revision_stamp,
                asset.generation_modified,
                asset.burst_id,
                i64::from(asset.represents_burst),
                i64::from(asset.has_adjustments),
                asset.display_name,
                asset.size_bytes,
                asset.cloud_id,
                obs_gen,
                asset.availability.to_i64(),
            ],
        )?;
        return Ok(UpsertOutcome {
            revived,
            rematched: found.rematched,
        });
    }

    let seq = next_change_seq(tx)?;

    tx.execute(
        "INSERT INTO local_sources ( \
            change_seq, scope_key, library_epoch, platform_kind, ios_local_id, \
            volume_name, media_store_id, generation_added, last_seen_scan_id, \
            verified_visibility_epoch, media_type, subtypes_mask, playback_style, source_type, \
            is_icloud_shared, is_hidden, is_favorite, is_drm, capture_time_us, \
            capture_time_source, display_time_us, display_time_source, modified_at_us, \
            added_at_us, pixel_w, pixel_h, orientation, duration_ms, capture_fps_milli, \
            relative_path, mime_type, document_id, original_document_id, instance_id, \
            revision_stamp, generation_modified, burst_id, represents_burst, \
            has_adjustments, display_name, size_bytes, cloud_id, observation_gen, availability \
         ) VALUES ( \
            ?1, ?2, ?3, ?4, ?5, \
            ?6, ?7, ?8, ?9, \
            ?10, ?11, ?12, ?13, ?14, \
            ?15, ?16, ?17, ?18, ?19, \
            ?20, ?21, ?22, ?23, \
            ?24, ?25, ?26, ?27, ?28, ?29, \
            ?30, ?31, ?32, ?33, ?34, \
            ?35, ?36, ?37, ?38, \
            ?39, ?40, ?41, ?42, 1, ?43 \
         )",
        params![
            seq,
            ticket.scope_key,
            ticket.library_epoch,
            asset.platform_kind.as_str(),
            asset.ios_local_id,
            vol,
            ms_id,
            gen_add,
            ticket.scan_id,
            ticket.visibility_epoch,
            asset.media_type.to_i64(),
            asset.subtypes_mask,
            asset.playback_style.to_i64(),
            asset.source_type,
            i64::from(asset.is_icloud_shared),
            i64::from(asset.is_hidden),
            i64::from(asset.is_favorite),
            i64::from(asset.is_drm),
            asset.capture_time_us,
            asset.capture_time_source.as_str(),
            asset.display_time_us,
            asset.display_time_source.as_str(),
            asset.modified_at_us,
            asset.added_at_us,
            asset.pixel_w,
            asset.pixel_h,
            asset.orientation,
            asset.duration_ms,
            asset.capture_fps_milli,
            asset.relative_path,
            asset.mime_type,
            asset.document_id,
            asset.original_document_id,
            asset.instance_id,
            asset.revision_stamp,
            asset.generation_modified,
            asset.burst_id,
            i64::from(asset.represents_burst),
            i64::from(asset.has_adjustments),
            asset.display_name,
            asset.size_bytes,
            asset.cloud_id,
            asset.availability.to_i64(),
        ],
    )?;

    Ok(UpsertOutcome {
        revived: false,
        rematched: false,
    })
}

const EXISTING_ROW_COLUMNS: &str = "source_id, scope_key, verified_visibility_epoch, availability, \
    observation_gen, media_type, subtypes_mask, playback_style, source_type, is_icloud_shared, \
    is_hidden, is_favorite, is_drm, capture_time_us, display_time_us, modified_at_us, \
    added_at_us, pixel_w, pixel_h, orientation, duration_ms, capture_fps_milli, relative_path, \
    mime_type, document_id, original_document_id, instance_id, revision_stamp, \
    generation_modified, burst_id, represents_burst, has_adjustments, display_name, size_bytes, \
    cloud_id";

struct ExistingRow {
    source_id: i64,
    scope_key: String,
    verified_visibility_epoch: i64,
    availability: AssetAvailability,
    observation_gen: i64,
    media_type: MediaType,
    subtypes_mask: i64,
    playback_style: PlaybackStyle,
    source_type: i64,
    is_icloud_shared: bool,
    is_hidden: bool,
    is_favorite: bool,
    is_drm: bool,
    capture_time_us: Option<i64>,
    display_time_us: i64,
    modified_at_us: Option<i64>,
    added_at_us: Option<i64>,
    pixel_w: Option<i32>,
    pixel_h: Option<i32>,
    orientation: Option<i32>,
    duration_ms: Option<i64>,
    capture_fps_milli: Option<i32>,
    relative_path: Option<String>,
    mime_type: Option<String>,
    document_id: Option<String>,
    original_document_id: Option<String>,
    instance_id: Option<String>,
    revision_stamp: Option<String>,
    generation_modified: Option<i64>,
    burst_id: Option<String>,
    represents_burst: bool,
    has_adjustments: bool,
    display_name: Option<String>,
    size_bytes: Option<i64>,
    cloud_id: Option<String>,
    rematched: bool,
}

impl ExistingRow {
    fn from_row(row: &rusqlite::Row<'_>, rematched: bool) -> rusqlite::Result<Self> {
        Ok(Self {
            source_id: row.get(0)?,
            scope_key: row.get(1)?,
            verified_visibility_epoch: row.get(2)?,
            availability: AssetAvailability::from_i64(row.get(3)?),
            observation_gen: row.get(4)?,
            media_type: MediaType::from_i64(row.get(5)?),
            subtypes_mask: row.get(6)?,
            playback_style: PlaybackStyle::from_i64(row.get(7)?),
            source_type: row.get(8)?,
            is_icloud_shared: row.get::<_, i64>(9)? != 0,
            is_hidden: row.get::<_, i64>(10)? != 0,
            is_favorite: row.get::<_, i64>(11)? != 0,
            is_drm: row.get::<_, i64>(12)? != 0,
            capture_time_us: row.get(13)?,
            display_time_us: row.get(14)?,
            modified_at_us: row.get(15)?,
            added_at_us: row.get(16)?,
            pixel_w: row.get(17)?,
            pixel_h: row.get(18)?,
            orientation: row.get(19)?,
            duration_ms: row.get(20)?,
            capture_fps_milli: row.get(21)?,
            relative_path: row.get(22)?,
            mime_type: row.get(23)?,
            document_id: row.get(24)?,
            original_document_id: row.get(25)?,
            instance_id: row.get(26)?,
            revision_stamp: row.get(27)?,
            generation_modified: row.get(28)?,
            burst_id: row.get(29)?,
            represents_burst: row.get::<_, i64>(30)? != 0,
            has_adjustments: row.get::<_, i64>(31)? != 0,
            display_name: row.get(32)?,
            size_bytes: row.get(33)?,
            cloud_id: row.get(34)?,
            rematched,
        })
    }

    fn row_changed(&self, ticket: &ScanTicket, asset: &ScannedAsset) -> bool {
        let preserves_exif_display =
            asset.capture_time_us.is_none() && self.capture_time_us.is_some();
        self.rematched
            || self.scope_key != ticket.scope_key
            || self.availability != asset.availability
            || self.media_type != asset.media_type
            || self.subtypes_mask != asset.subtypes_mask
            || self.playback_style != asset.playback_style
            || self.source_type != asset.source_type
            || self.is_icloud_shared != asset.is_icloud_shared
            || self.is_hidden != asset.is_hidden
            || self.is_favorite != asset.is_favorite
            || self.is_drm != asset.is_drm
            || (asset.capture_time_us.is_some() && self.capture_time_us != asset.capture_time_us)
            || (!preserves_exif_display && self.display_time_us != asset.display_time_us)
            || self.modified_at_us != asset.modified_at_us
            || (asset.added_at_us.is_some() && self.added_at_us != asset.added_at_us)
            || (asset.pixel_w.is_some() && self.pixel_w != asset.pixel_w)
            || (asset.pixel_h.is_some() && self.pixel_h != asset.pixel_h)
            || (asset.orientation.is_some() && self.orientation != asset.orientation)
            || (asset.duration_ms.is_some() && self.duration_ms != asset.duration_ms)
            || (asset.capture_fps_milli.is_some()
                && self.capture_fps_milli != asset.capture_fps_milli)
            || (asset.relative_path.is_some() && self.relative_path != asset.relative_path)
            || (asset.mime_type.is_some() && self.mime_type != asset.mime_type)
            || (asset.document_id.is_some() && self.document_id != asset.document_id)
            || (asset.original_document_id.is_some()
                && self.original_document_id != asset.original_document_id)
            || (asset.instance_id.is_some() && self.instance_id != asset.instance_id)
            || self.revision_stamp != asset.revision_stamp
            || self.generation_modified != asset.generation_modified
            || self.burst_id != asset.burst_id
            || self.represents_burst != asset.represents_burst
            || self.has_adjustments != asset.has_adjustments
            || (asset.display_name.is_some() && self.display_name != asset.display_name)
            || (asset.size_bytes.is_some() && self.size_bytes != asset.size_bytes)
            || (asset.cloud_id.is_some() && self.cloud_id != asset.cloud_id)
    }
}

fn find_existing_ios(
    tx: &Transaction<'_>,
    library_epoch: i64,
    ios_local_id: &str,
) -> Result<Option<ExistingRow>> {
    let sql = format!(
        "SELECT {EXISTING_ROW_COLUMNS} FROM local_sources \
         WHERE library_epoch = ?1 AND ios_local_id = ?2"
    );
    tx.query_row(&sql, params![library_epoch, ios_local_id], |row| {
        ExistingRow::from_row(row, false)
    })
    .optional()
    .map_err(Into::into)
}

fn find_existing_android(
    tx: &Transaction<'_>,
    ticket: &ScanTicket,
    id: &AndroidIdentity,
    asset: &ScannedAsset,
) -> Result<Option<ExistingRow>> {
    let direct_sql = format!(
        "SELECT {EXISTING_ROW_COLUMNS} FROM local_sources \
         WHERE library_epoch = ?1 AND volume_name = ?2 \
           AND media_store_id = ?3 AND generation_added = ?4"
    );
    let direct: Option<ExistingRow> = tx
        .query_row(
            &direct_sql,
            params![
                ticket.library_epoch,
                id.volume_name,
                id.media_store_id,
                id.generation_added,
            ],
            |row| ExistingRow::from_row(row, false),
        )
        .optional()?;
    if direct.is_some() {
        return Ok(direct);
    }

    // On a MediaProvider version bump, attempt a unique cheap invariant rematch
    // on (size_bytes, capture_time_us, display_name) to preserve `source_id`.
    if !ticket.media_store_version_changed {
        return Ok(None);
    }
    let (Some(size_bytes), Some(capture_time_us), Some(display_name)) = (
        asset.size_bytes,
        asset.capture_time_us,
        asset.display_name.as_deref(),
    ) else {
        return Ok(None);
    };

    let rematch_sql = format!(
        "SELECT {EXISTING_ROW_COLUMNS} FROM local_sources \
         WHERE scope_key = ?1 AND library_epoch = ?2 \
           AND volume_name = ?3 AND size_bytes = ?4 \
           AND capture_time_us = ?5 AND display_name = ?6 \
           AND (last_seen_scan_id IS NULL OR last_seen_scan_id != ?7) \
         LIMIT 2"
    );
    let mut stmt = tx.prepare(&rematch_sql)?;
    let mut matches: Vec<ExistingRow> = stmt
        .query_map(
            params![
                ticket.scope_key,
                ticket.library_epoch,
                id.volume_name,
                size_bytes,
                capture_time_us,
                display_name,
                ticket.scan_id,
            ],
            |row| ExistingRow::from_row(row, true),
        )?
        .collect::<std::result::Result<Vec<_>, _>>()?;

    if matches.len() == 1 {
        Ok(matches.pop())
    } else {
        Ok(None)
    }
}

fn apply_ios_album_event_tx(
    tx: &Transaction<'_>,
    ticket: &ScanTicket,
    event: &IosAlbumEvent,
    prune_on_end: bool,
) -> Result<()> {
    match event {
        IosAlbumEvent::AlbumBegin { album } => {
            let seq = next_change_seq(tx)?;
            tx.execute(
                "INSERT INTO device_albums ( \
                    album_key, scope_key, platform_kind, title, album_kind, \
                    relative_path, bucket_id, is_cloud_shared, last_seen_scan_id, \
                    change_seq, is_deleted \
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, 0) \
                 ON CONFLICT(album_key) DO UPDATE SET \
                    scope_key = excluded.scope_key, \
                    title = excluded.title, \
                    album_kind = excluded.album_kind, \
                    relative_path = excluded.relative_path, \
                    bucket_id = excluded.bucket_id, \
                    is_cloud_shared = excluded.is_cloud_shared, \
                    last_seen_scan_id = excluded.last_seen_scan_id, \
                    change_seq = excluded.change_seq, \
                    is_deleted = 0",
                params![
                    album.album_key,
                    ticket.scope_key,
                    album.platform_kind.as_str(),
                    album.title,
                    album.album_kind,
                    album.relative_path,
                    album.bucket_id,
                    i64::from(album.is_cloud_shared),
                    ticket.scan_id,
                    seq,
                ],
            )?;
        }
        IosAlbumEvent::AlbumMembersChunk {
            album_key,
            ios_local_ids,
        } => {
            let mut find_src = tx.prepare(
                "SELECT source_id FROM local_sources \
                 WHERE library_epoch = ?1 AND ios_local_id = ?2",
            )?;
            let mut upsert_mem = tx.prepare(
                "INSERT INTO device_album_memberships (album_key, source_id, last_seen_scan_id) \
                 VALUES (?1, ?2, ?3) \
                 ON CONFLICT(album_key, source_id) DO UPDATE SET \
                    last_seen_scan_id = excluded.last_seen_scan_id",
            )?;
            for local_id in ios_local_ids {
                let source_id: Option<i64> = find_src
                    .query_row(params![ticket.library_epoch, local_id], |row| row.get(0))
                    .optional()?;
                if let Some(source_id) = source_id {
                    upsert_mem.execute(params![album_key, source_id, ticket.scan_id])?;
                }
            }
        }
        IosAlbumEvent::AlbumEnd { album_key } => {
            if prune_on_end {
                tx.execute(
                    "DELETE FROM device_album_memberships \
                     WHERE album_key = ?1 \
                       AND (last_seen_scan_id IS NULL OR last_seen_scan_id != ?2)",
                    params![album_key, ticket.scan_id],
                )?;
            }
        }
    }
    Ok(())
}

fn finalize_ios_albums_full_tx(tx: &Transaction<'_>, ticket: &ScanTicket) -> Result<()> {
    let stale_albums: Vec<String> = {
        let mut stmt = tx.prepare(
            "SELECT album_key FROM device_albums \
             WHERE scope_key = ?1 AND is_deleted = 0 \
               AND (last_seen_scan_id IS NULL OR last_seen_scan_id != ?2)",
        )?;
        let rows = stmt.query_map(params![ticket.scope_key, ticket.scan_id], |row| row.get(0))?;
        rows.collect::<std::result::Result<Vec<_>, _>>()?
    };
    for album_key in stale_albums {
        let seq = next_change_seq(tx)?;
        tx.execute(
            "UPDATE device_albums SET is_deleted = 1, change_seq = ?2 WHERE album_key = ?1",
            params![album_key, seq],
        )?;
        tx.execute(
            "DELETE FROM device_album_memberships WHERE album_key = ?1",
            params![album_key],
        )?;
    }
    tx.execute(
        "DELETE FROM device_album_memberships \
         WHERE album_key IN (SELECT album_key FROM device_albums WHERE scope_key = ?1) \
           AND (last_seen_scan_id IS NULL OR last_seen_scan_id != ?2)",
        params![ticket.scope_key, ticket.scan_id],
    )?;
    Ok(())
}

/// Derives Android device albums and memberships from `local_sources.relative_path`
/// (`album_key = "$volumeName:$relativePath"`), preserving explicit titles when supplied.
fn rebuild_android_albums_tx(
    tx: &Transaction<'_>,
    ticket: &ScanTicket,
    provided_albums: &[ScannedAlbum],
) -> Result<()> {
    let provided_by_key: HashMap<&str, &ScannedAlbum> = provided_albums
        .iter()
        .map(|a| (a.album_key.as_str(), a))
        .collect();

    let rows: Vec<(i64, String, String)> = {
        let mut stmt = tx.prepare(
            "SELECT source_id, volume_name, relative_path \
             FROM local_sources \
             WHERE scope_key = ?1 AND library_epoch = ?2 \
               AND platform_kind = 'android' \
               AND availability = 0 \
               AND volume_name IS NOT NULL AND relative_path IS NOT NULL",
        )?;
        let iter = stmt.query_map(params![ticket.scope_key, ticket.library_epoch], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?;
        iter.collect::<std::result::Result<Vec<_>, _>>()?
    };

    let mut grouped: HashMap<String, (String, Vec<i64>)> = HashMap::new();
    for (source_id, volume_name, relative_path) in rows {
        let key = format!("{volume_name}:{relative_path}");
        grouped
            .entry(key)
            .or_insert_with(|| (relative_path, Vec::new()))
            .1
            .push(source_id);
    }

    for (album_key, (rel_path, members)) in &grouped {
        let provided = provided_by_key.get(album_key.as_str());
        let title = provided
            .map(|a| a.title.clone())
            .unwrap_or_else(|| derive_folder_title(rel_path));
        let bucket_id = provided.and_then(|a| a.bucket_id.as_deref());
        let seq = next_change_seq(tx)?;
        tx.execute(
            "INSERT INTO device_albums ( \
                album_key, scope_key, platform_kind, title, album_kind, \
                relative_path, bucket_id, is_cloud_shared, last_seen_scan_id, \
                change_seq, is_deleted \
             ) VALUES (?1, ?2, 'android', ?3, 'folder', ?4, ?5, 0, ?6, ?7, 0) \
             ON CONFLICT(album_key) DO UPDATE SET \
                title = excluded.title, \
                relative_path = excluded.relative_path, \
                bucket_id = COALESCE(excluded.bucket_id, device_albums.bucket_id), \
                last_seen_scan_id = excluded.last_seen_scan_id, \
                change_seq = excluded.change_seq, \
                is_deleted = 0",
            params![
                album_key,
                ticket.scope_key,
                title,
                rel_path,
                bucket_id,
                ticket.scan_id,
                seq,
            ],
        )?;
        for source_id in members {
            tx.execute(
                "INSERT INTO device_album_memberships (album_key, source_id, last_seen_scan_id) \
                 VALUES (?1, ?2, ?3) \
                 ON CONFLICT(album_key, source_id) DO UPDATE SET \
                    last_seen_scan_id = excluded.last_seen_scan_id",
                params![album_key, source_id, ticket.scan_id],
            )?;
        }
    }

    // Prune memberships and mark albums empty/deleted when no longer present.
    let stale_albums: Vec<String> = {
        let mut stmt = tx.prepare(
            "SELECT album_key FROM device_albums \
             WHERE scope_key = ?1 AND is_deleted = 0 \
               AND (last_seen_scan_id IS NULL OR last_seen_scan_id != ?2)",
        )?;
        let iter = stmt.query_map(params![ticket.scope_key, ticket.scan_id], |row| row.get(0))?;
        iter.collect::<std::result::Result<Vec<_>, _>>()?
    };
    for album_key in stale_albums {
        let seq = next_change_seq(tx)?;
        tx.execute(
            "UPDATE device_albums SET is_deleted = 1, change_seq = ?2 WHERE album_key = ?1",
            params![album_key, seq],
        )?;
        tx.execute(
            "DELETE FROM device_album_memberships WHERE album_key = ?1",
            params![album_key],
        )?;
    }
    tx.execute(
        "DELETE FROM device_album_memberships \
         WHERE album_key IN (SELECT album_key FROM device_albums WHERE scope_key = ?1) \
           AND (last_seen_scan_id IS NULL OR last_seen_scan_id != ?2)",
        params![ticket.scope_key, ticket.scan_id],
    )?;

    Ok(())
}

fn derive_folder_title(relative_path: &str) -> String {
    relative_path
        .trim_end_matches('/')
        .rsplit('/')
        .next()
        .filter(|segment| !segment.is_empty())
        .unwrap_or("Root")
        .to_owned()
}

fn map_visible_asset(row: &rusqlite::Row<'_>) -> rusqlite::Result<VisibleAsset> {
    let kind_str: String = row.get(4)?;
    let vol: Option<String> = row.get(6)?;
    let ms_id: Option<i64> = row.get(7)?;
    let gen_add: Option<i64> = row.get(8)?;
    let android_identity = match (vol, ms_id, gen_add) {
        (Some(volume_name), Some(media_store_id), Some(generation_added)) => {
            Some(AndroidIdentity {
                volume_name,
                media_store_id,
                generation_added,
            })
        }
        _ => None,
    };
    let cap_src: String = row.get(15)?;
    let disp_src: String = row.get(17)?;
    Ok(VisibleAsset {
        source_id: row.get(0)?,
        scope_key: row.get(1)?,
        library_epoch: row.get(2)?,
        visibility_epoch: row.get(3)?,
        platform_kind: PlatformKind::parse(&kind_str),
        ios_local_id: row.get(5)?,
        android_identity,
        media_type: MediaType::from_i64(row.get(9)?),
        subtypes_mask: row.get(10)?,
        playback_style: PlaybackStyle::from_i64(row.get(11)?),
        is_favorite: row.get::<_, i64>(12)? != 0,
        is_drm: row.get::<_, i64>(13)? != 0,
        capture_time_us: row.get(14)?,
        capture_time_source: CaptureTimeSource::parse(&cap_src),
        display_time_us: row.get(16)?,
        display_time_source: DisplayTimeSource::parse(&disp_src),
        pixel_w: row.get(18)?,
        pixel_h: row.get(19)?,
        duration_ms: row.get(20)?,
        capture_fps_milli: row.get(21)?,
        display_name: row.get(22)?,
        relative_path: row.get(23)?,
        mime_type: row.get(24)?,
        revision_stamp: row.get(25)?,
        burst_id: row.get(26)?,
        represents_burst: row.get::<_, i64>(27)? != 0,
        has_adjustments: row.get::<_, i64>(28)? != 0,
        original_document_id: row.get(29)?,
    })
}

fn remove_sqlite_files(path: &Path) -> Result<()> {
    for suffix in ["", "-wal", "-shm"] {
        let candidate = if suffix.is_empty() {
            path.to_path_buf()
        } else {
            let mut os = path.as_os_str().to_os_string();
            os.push(suffix);
            os.into()
        };
        match fs::remove_file(&candidate) {
            Ok(()) => {}
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {}
            Err(err) => return Err(err.into()),
        }
    }
    Ok(())
}
