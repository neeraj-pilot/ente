CREATE INDEX CONCURRENTLY IF NOT EXISTS collections_owner_id_app_updation_time_collection_id_idx
    ON collections (owner_id, app, updation_time, collection_id);
