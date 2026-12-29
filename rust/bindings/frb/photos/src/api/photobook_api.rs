use ente_core::crypto::Key;
use ente_frb_lib::session::{Session, SessionError};
pub use ente_photobook::print::PrintError;
use ente_photobook::{
    album,
    editor::{Draft, Editor, Error, Snapshot, YearPhoto, YearSource},
    format::PRINT_EDGE,
    import, motion,
    print::{PrintInterrupt, PrintJob},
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

pub struct PhotobookYearFile {
    pub file: PhotobookFile,
    pub month: u8,
    pub day: u8,
    pub favorite: bool,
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

fn parse_draft(draft: Option<String>) -> Result<Option<Draft>, Error> {
    draft
        .as_deref()
        .map(serde_json::from_str)
        .transpose()
        .map_err(|_| Error::Page)
}

impl PhotobookEditor {
    #[flutter_rust_bridge::frb(sync)]
    pub fn create() -> Self {
        Self {
            editor: Editor::default(),
        }
    }

    pub fn open(
        &mut self,
        files: Vec<PhotobookFile>,
        cover_id: Option<i64>,
        title: String,
        might_belong: Vec<i64>,
        draft: Option<String>,
    ) -> String {
        snapshot(parse_draft(draft).and_then(|saved| {
            self.editor.open_album(
                files.iter().map(PhotobookFile::album_file),
                cover_id,
                &title,
                &might_belong,
                saved,
            )
        }))
    }

    pub fn open_year(
        &mut self,
        files: Vec<PhotobookYearFile>,
        year: i32,
        cover_id: Option<i64>,
        month_names: Vec<String>,
        draft: Option<String>,
    ) -> String {
        let photos: Vec<_> = files
            .iter()
            .map(|f| YearPhoto {
                file: f.file.album_file(),
                month: f.month,
                day: f.day,
                favorite: f.favorite,
            })
            .collect();
        snapshot(parse_draft(draft).and_then(|saved| {
            self.editor.open_year(
                YearSource {
                    year,
                    cover_id,
                    month_names: &month_names,
                    photos: &photos,
                },
                saved,
            )
        }))
    }

    pub fn print_job(&self, path: String) -> Result<PhotobookPrint, PrintError> {
        let book = self.editor.book().ok_or(PrintError::InvalidBook)?;
        let job = PrintJob::new(book, path.as_ref())?;
        Ok(PhotobookPrint { job })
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

pub async fn photobook_buyer_country() -> Option<String> {
    ente_photobook::order::buyer_country().await
}

#[flutter_rust_bridge::frb(sync)]
pub fn photobook_currency(country: String) -> String {
    ente_photobook::format::currency(&country).to_owned()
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

#[flutter_rust_bridge::frb(mirror(PrintError))]
pub enum _PrintError {
    Cancelled,
    InvalidBook,
    InvalidTitle,
    Storage,
    Encoding,
    TooLarge,
    Network,
    Expired,
    Busy,
    Rejected,
}

#[flutter_rust_bridge::frb(opaque)]
pub struct PhotobookPrint {
    job: PrintJob,
}

#[flutter_rust_bridge::frb(opaque)]
pub struct PhotobookPage {
    rgba: Vec<u8>,
}

#[flutter_rust_bridge::frb(sync)]
pub fn allocate_photobook_page(length: u32) -> Result<(PhotobookPage, i64), PrintError> {
    if length != u32::from(PRINT_EDGE).pow(2) * 4 {
        return Err(PrintError::Encoding);
    }
    let mut rgba = vec![0; length as usize];
    let address = rgba.as_mut_ptr() as i64;
    Ok((PhotobookPage { rgba }, address))
}

#[flutter_rust_bridge::frb(opaque)]
pub struct PhotobookInterrupt {
    interrupt: PrintInterrupt,
}

impl PhotobookInterrupt {
    #[flutter_rust_bridge::frb(sync)]
    pub fn stop(&self) {
        self.interrupt.stop();
    }
}

impl PhotobookPrint {
    #[flutter_rust_bridge::frb(sync)]
    pub fn interrupt(&self) -> PhotobookInterrupt {
        PhotobookInterrupt {
            interrupt: self.job.interrupt(),
        }
    }

    pub fn start_pdf(&mut self) -> Result<u16, PrintError> {
        self.job.start_pdf()
    }

    pub fn add_page(&mut self, index: u32, page: PhotobookPage) -> Result<(), PrintError> {
        self.job.add_page(index as usize, page.rgba)
    }

    pub async fn check_delivery(&mut self, country: String) -> Result<bool, PrintError> {
        self.job.check_delivery(&country).await
    }

    pub async fn upload_next(&mut self) -> Result<u8, PrintError> {
        self.job.upload_next().await
    }

    pub async fn checkout(&mut self) -> Result<String, PrintError> {
        self.job.checkout().await
    }

    pub async fn cancel(&mut self) {
        self.job.cancel().await;
    }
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
