use ente_core::crypto::Key;
use ente_frb_lib::session::{Session, SessionError};
use ente_photobook::{
    album,
    editor::{Book, Editor, Error, Snapshot},
    import, motion,
};

pub async fn create_photobook_import_link(
    session: &Session,
    collection_id: i64,
    collection_key: Vec<u8>,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
    editor_origin: String,
) -> Result<String, SessionError> {
    Ok(import::create_link(
        session.as_ref(),
        import::ShareableCollection {
            id: collection_id,
            key: &Key::try_from_slice(&collection_key)?,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
        &editor_origin,
    )
    .await?
    .into())
}

pub struct PhotobookFile {
    pub id: i64,
    pub file_type: i32,
    pub name: String,
    pub created_at_micros: i64,
    pub width: u32,
    pub height: u32,
}

pub struct PhotobookSlot {
    pub file_id: i64,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

pub fn photobook_preview(files: Vec<PhotobookFile>) -> Vec<Vec<PhotobookSlot>> {
    album::preview(files.iter().map(PhotobookFile::album_file))
        .map(|slots| {
            slots
                .into_iter()
                .map(|slot| PhotobookSlot {
                    file_id: slot.file_id,
                    x: slot.frame.x,
                    y: slot.frame.y,
                    width: slot.frame.width,
                    height: slot.frame.height,
                })
                .collect()
        })
        .collect()
}

impl PhotobookFile {
    fn album_file(&self) -> album::AlbumFile<'_> {
        album::AlbumFile {
            id: self.id,
            file_type: self.file_type,
            name: &self.name,
            created_at_micros: self.created_at_micros,
            width: Some(self.width),
            height: Some(self.height),
        }
    }
}

#[flutter_rust_bridge::frb(opaque)]
pub struct PhotobookEditor {
    editor: Editor,
}

fn snapshot(result: Result<Snapshot<'_>, Error>) -> String {
    result
        .and_then(|view| serde_json::to_string(&view).map_err(|_| Error::Page))
        .unwrap_or_else(|error| serde_json::json!({ "error": error }).to_string())
}

impl PhotobookEditor {
    #[flutter_rust_bridge::frb(sync)]
    pub fn create() -> Self {
        Self {
            editor: Editor::default(),
        }
    }

    pub fn start(
        &mut self,
        files: Vec<PhotobookFile>,
        cover_id: Option<i64>,
        title: String,
    ) -> String {
        snapshot(
            Book::from_album(
                files.iter().map(PhotobookFile::album_file),
                cover_id,
                &title,
            )
            .and_then(|book| self.editor.open(book)),
        )
    }

    pub fn restore(&mut self, draft: String) -> String {
        snapshot(
            serde_json::from_str(&draft)
                .map_err(|_| Error::Page)
                .and_then(|draft| self.editor.resume(draft)),
        )
    }

    pub fn edit(&mut self, page: usize, change: String) -> String {
        snapshot(
            serde_json::from_str(&change)
                .map_err(|_| Error::Page)
                .and_then(|edit| self.editor.edit(page, edit)),
        )
    }

    pub fn history(&mut self, page: usize, redo: bool) -> String {
        snapshot(self.editor.history(redo, page))
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn photobook_turn(progress: f32, grip: f32) -> (Vec<f32>, usize) {
    let mut ribs = [motion::Rib::default(); 65];
    let split = motion::turn(progress, grip, &mut ribs);
    (
        ribs.into_iter()
            .flat_map(|r| [r.x, r.top, r.bottom, r.light])
            .collect(),
        split,
    )
}

#[flutter_rust_bridge::frb(sync)]
pub fn photobook_settle(from: f32, target: f32, velocity: f32, seconds: f32) -> f32 {
    motion::settle(from, target, velocity, seconds)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preview_keeps_the_blank_inside_cover_before_the_first_interior_photo() {
        let files = [2, 1].map(|id| PhotobookFile {
            id,
            file_type: 0,
            name: format!("{id}.jpg"),
            created_at_micros: id * 1000,
            width: 800,
            height: 600,
        });
        let faces = photobook_preview(files.into());
        assert_eq!(faces.len(), ente_photobook::format::MIN_PAGES + 2);
        assert_eq!(faces[0][0].file_id, 1);
        assert!(faces[1].is_empty());
        assert_eq!(faces[2][0].file_id, 2);
        assert!(faces[3..].iter().all(Vec::is_empty));
    }
}
