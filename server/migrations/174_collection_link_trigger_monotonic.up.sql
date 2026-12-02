CREATE OR REPLACE FUNCTION fn_update_collections_updation_time_using_update_at() RETURNS TRIGGER AS $$
BEGIN
    IF  (TG_OP = 'UPDATE' OR TG_OP = 'INSERT') THEN
        UPDATE collections SET updation_time = GREATEST(updation_time + 1, NEW.updated_at) WHERE collection_id = NEW.collection_id;
        RETURN NEW;
    END IF;
END;
$$ LANGUAGE plpgsql;
