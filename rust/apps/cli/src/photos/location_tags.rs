use std::cmp::Reverse;

use anyhow::{Context, Result, ensure};
use ente_core::Session;
use ente_location::Coordinate;
use ente_photos::location_tags::{self, LocationTag, WrappedKey};
use serde_json::{Map, Value};

use crate::{
    args::{ListArgs, Options},
    core_db::{self, Db, OptionalExtension, SqliteResult, params},
    output::{self, LocationTagView, escape_controls, select},
};

pub const SCHEMA: &str = "
    CREATE TABLE photos_location_tags_sync (
        id INTEGER PRIMARY KEY CHECK(id=1), cursor INTEGER NOT NULL, encrypted_key TEXT, key_header TEXT
    );
    CREATE TABLE photos_location_tags (id TEXT PRIMARY KEY, updated_at INTEGER NOT NULL, record TEXT NOT NULL);
";

struct Synced {
    key: Option<WrappedKey>,
    cursor: i64,
}

struct Entry {
    id: String,
    name: Option<String>,
    tag: Result<LocationTag>,
}

pub async fn sync(db: &mut Db, session: &Session, options: &Options) -> Result<()> {
    if options.offline {
        ensure!(
            synced(db)?.is_some(),
            "no local location tags; run the command online first"
        );
        return Ok(());
    }
    let key = location_tags::fetch_key(session).await?;
    let synced_before = synced(db)?
        .filter(|synced| synced.key == key)
        .map(|synced| synced.cursor);
    if synced_before.is_none() {
        clear(db)?;
    }
    let mut since = synced_before.unwrap_or(0);
    loop {
        let page = location_tags::diff(session, key.as_ref(), since).await?;
        db.write(|tx| {
            let mut delete = tx.prepare_cached("DELETE FROM photos_location_tags WHERE id=?1")?;
            for id in &page.deleted {
                delete.execute([id])?;
            }
            let mut upsert = tx.prepare_cached(
                "INSERT INTO photos_location_tags(id,updated_at,record) VALUES(?1,?2,?3)
                 ON CONFLICT(id) DO UPDATE SET updated_at=excluded.updated_at,record=excluded.record",
            )?;
            for tag in &page.updated {
                upsert.execute(params![tag.id, tag.updated_at, tag.data])?;
            }
            if synced_before.is_some() || !page.has_more {
                tx.execute(
                    "INSERT INTO photos_location_tags_sync(id,cursor,encrypted_key,key_header) VALUES(1,?1,?2,?3)
                     ON CONFLICT(id) DO UPDATE SET cursor=excluded.cursor,
                         encrypted_key=excluded.encrypted_key,key_header=excluded.key_header",
                    params![
                        page.cursor,
                        key.as_ref().map(|key| &key.encrypted_key),
                        key.as_ref().map(|key| &key.header)
                    ],
                )?;
            }
            Ok(())
        })?;
        if !page.has_more {
            return Ok(());
        }
        since = page.cursor;
    }
}

pub fn list(
    db: &Db,
    located: &[(i64, Coordinate)],
    mut incomplete: bool,
    args: &ListArgs,
    as_json: bool,
) -> Result<()> {
    let mut tags = Vec::new();
    for entry in read(db)? {
        match entry.tag {
            Ok(tag) => {
                let (center, radius_km) = area(&tag);
                let file_count = located
                    .iter()
                    .filter(|(_, point)| point.is_within_radius_km(center, radius_km))
                    .count();
                tags.push(LocationTagView::new(entry.id, tag, file_count));
            }
            Err(error) => {
                eprintln!("location tag {}: {error:#}", escape_controls(&entry.id));
                incomplete = true;
            }
        }
    }
    tags.sort_by(|a, b| {
        (Reverse(a.file_count), &a.name, &a.id).cmp(&(Reverse(b.file_count), &b.name, &b.id))
    });
    output::location_tags(tags.into_iter(), args, as_json)?;
    ensure!(!incomplete, "location tag list is incomplete");
    Ok(())
}

pub fn find(db: &Db, selector: &str) -> Result<(Coordinate, f64)> {
    let entries = read(db)?;
    let by_id = entries.iter().any(|entry| entry.id == selector);
    let matches = entries
        .into_iter()
        .filter(|entry| {
            if by_id {
                entry.id == selector
            } else {
                entry.name.as_deref() == Some(selector)
            }
        })
        .collect();
    let entry = select(matches, selector, "location tag", "Use an ID.", |entry| {
        (
            escape_controls(&entry.id),
            entry
                .name
                .clone()
                .unwrap_or_else(|| "unavailable".to_owned()),
        )
    })?;
    let tag = entry
        .tag
        .with_context(|| format!("location tag {}", escape_controls(&entry.id)))?;
    Ok(area(&tag))
}

fn area(tag: &LocationTag) -> (Coordinate, f64) {
    (
        Coordinate::new(tag.center.latitude, tag.center.longitude),
        tag.radius_km,
    )
}

fn read(db: &Db) -> Result<Vec<Entry>> {
    let rows: Vec<(String, String)> = db.read(|db| {
        let mut statement = db.prepare("SELECT id,record FROM photos_location_tags ORDER BY id")?;
        Ok(statement
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?
            .collect::<SqliteResult<_>>()?)
    })?;
    Ok(rows
        .into_iter()
        .map(|(id, record)| {
            let tag = LocationTag::from_json(&record).map_err(anyhow::Error::from);
            let name = match &tag {
                Ok(tag) => Some(tag.name.clone()),
                Err(_) => recorded_name(&record),
            };
            Entry { id, name, tag }
        })
        .collect())
}

fn recorded_name(record: &str) -> Option<String> {
    match serde_json::from_str::<Map<String, Value>>(record)
        .ok()?
        .remove("name")?
    {
        Value::String(name) => Some(name),
        _ => None,
    }
}

fn synced(db: &Db) -> core_db::Result<Option<Synced>> {
    db.read(|db| {
        Ok(db
            .query_row(
                "SELECT cursor,encrypted_key,key_header FROM photos_location_tags_sync WHERE id=1",
                [],
                |row| {
                    let encrypted_key: Option<String> = row.get(1)?;
                    Ok(Synced {
                        cursor: row.get(0)?,
                        key: encrypted_key
                            .zip(row.get(2)?)
                            .map(|(encrypted_key, header)| WrappedKey {
                                encrypted_key,
                                header,
                            }),
                    })
                },
            )
            .optional()?)
    })
}

fn clear(db: &mut Db) -> core_db::Result<()> {
    db.write(|tx| {
        tx.execute("DELETE FROM photos_location_tags", [])?;
        tx.execute("DELETE FROM photos_location_tags_sync", [])?;
        Ok(())
    })
}
