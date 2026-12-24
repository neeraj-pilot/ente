use std::{
    fs::File,
    io::Write,
    path::{Path, PathBuf},
    sync::Arc,
};

use crate::{
    PageSize, PdfX4Writer,
    editor::Book,
    format::{MAX_PAGES, MIN_PAGES, PRINT_EDGE, SIZE_MM},
    order::Checkout,
};

#[derive(Debug, PartialEq, Eq)]
pub enum PrintError {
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

#[derive(Clone, Default)]
pub struct PrintInterrupt(Arc<tokio::sync::Notify>);

impl PrintInterrupt {
    pub fn stop(&self) {
        self.0.notify_one();
    }

    async fn run<T>(
        &self,
        operation: impl Future<Output = Result<T, PrintError>>,
    ) -> Result<T, PrintError> {
        tokio::select! {
            biased;
            _ = self.0.notified() => Err(PrintError::Cancelled),
            result = operation => result,
        }
    }
}

struct Pages {
    writer: PdfX4Writer,
    file: File,
    written: usize,
}

pub struct PrintJob {
    path: PathBuf,
    pages: usize,
    pending: Option<Pages>,
    ready: bool,
    checkout: Checkout,
    interrupt: PrintInterrupt,
}

impl PrintJob {
    pub fn new(book: &Book, path: &Path) -> Result<Self, PrintError> {
        let pages = book.pages.len();
        if !(MIN_PAGES..=MAX_PAGES).contains(&pages)
            || !pages.is_multiple_of(2)
            || !book.pages.iter().any(|p| !p.slots.is_empty())
        {
            return Err(PrintError::InvalidBook);
        }
        Ok(Self {
            path: path.to_owned(),
            pages,
            pending: None,
            ready: false,
            checkout: Checkout::new(pages, book.title.trim()),
            interrupt: PrintInterrupt::default(),
        })
    }

    pub fn interrupt(&self) -> PrintInterrupt {
        self.interrupt.clone()
    }

    pub fn start_pdf(&mut self) -> Result<u16, PrintError> {
        if self.ready {
            return Err(PrintError::InvalidBook);
        }
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default();
        let writer = PdfX4Writer::new(
            include_bytes!("../../../../web/apps/photobook/public/pdfx/FOGRA39L_coated.icc"),
            "FOGRA39",
            PageSize {
                width_mm: SIZE_MM,
                height_mm: SIZE_MM,
            },
            now.as_secs() as i64,
        )
        .map_err(|_| PrintError::Encoding)?;
        let file = File::create_new(&self.path).map_err(|_| PrintError::Storage)?;
        self.pending = Some(Pages {
            writer,
            file,
            written: 0,
        });
        Ok(PRINT_EDGE)
    }

    pub fn add_page(&mut self, index: usize, rgba: Vec<u8>) -> Result<(), PrintError> {
        let mut pages = self.pending.take().ok_or(PrintError::InvalidBook)?;
        if index != pages.written {
            return Err(PrintError::InvalidBook);
        }
        let bytes = pages
            .writer
            .add_page(rgba, PRINT_EDGE, PRINT_EDGE)
            .map_err(|_| PrintError::Encoding)?;
        pages
            .file
            .write_all(&bytes)
            .map_err(|_| PrintError::Storage)?;
        pages.written += 1;
        if pages.written == self.pages {
            let tail = pages.writer.finish().map_err(|_| PrintError::Encoding)?;
            pages
                .file
                .write_all(&tail)
                .map_err(|_| PrintError::Storage)?;
            self.ready = true;
        } else {
            self.pending = Some(pages);
        }
        Ok(())
    }

    pub async fn check_delivery(&mut self, country: &str) -> Result<bool, PrintError> {
        self.interrupt
            .run(self.checkout.check_delivery(country))
            .await
    }

    pub async fn upload_next(&mut self) -> Result<u8, PrintError> {
        if !self.ready {
            return Err(PrintError::InvalidBook);
        }
        self.interrupt
            .run(self.checkout.upload_next(&self.path))
            .await
    }

    pub async fn checkout(&mut self) -> Result<String, PrintError> {
        self.interrupt.run(self.checkout.open()).await
    }

    pub async fn cancel(&mut self) {
        self.pending = None;
        self.checkout.abort().await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::editor::test_book;

    #[tokio::test]
    async fn press_pdf_uses_the_print_profile_and_cannot_upload_half_written() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("press.pdf");
        let mut job = PrintJob::new(&test_book(), &path).unwrap();
        let size = job.start_pdf().unwrap() as usize;
        job.add_page(0, vec![255; size * size * 4]).unwrap();
        assert_eq!(job.upload_next().await, Err(PrintError::InvalidBook));
        let page = std::fs::read(&path).unwrap();
        let page = String::from_utf8_lossy(&page);
        assert!(page.contains("/OutputConditionIdentifier (FOGRA39)"));
        assert!(page.contains("/Width 2480 /Height 2480 /ColorSpace /DeviceCMYK"));
    }
}
