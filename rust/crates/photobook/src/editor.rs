use crate::{
    format::{MAX_PAGES, MIN_PAGES, SAFE_MARGIN},
    layout::{self, Photo},
    motion::Crop,
    variants::{Frame, VARIANTS, Variant, variant},
};
use serde::{Deserialize, Serialize};
use std::collections::VecDeque;
use unicode_properties::UnicodeEmoji;

const BACK_COVER_LOGO: Frame = {
    let height = 3.1;
    let width = height * 844.0 / 264.0;
    Frame {
        x: (100.0 - width) / 2.0,
        y: 100.0 - SAFE_MARGIN - height,
        width,
        height,
    }
};

pub(crate) fn spine_title(input: &str) -> Option<&str> {
    let text = input
        .char_indices()
        .nth(150)
        .map_or(input, |(i, _)| &input[..i]);
    let valid = !text.char_indices().any(|(i, ch)| match ch {
        '0'..='9' | '#' | '*' => {
            let rest = &text[i + 1..];
            rest.starts_with('\u{20e3}') || rest.starts_with("\u{fe0f}\u{20e3}")
        }
        _ => ch.is_emoji_char(),
    });
    valid.then_some(text)
}

fn normalized_title(title: &str) -> &str {
    match title.trim() {
        "Untitled photobook (for spine)" => "",
        title => title,
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Image {
    pub id: String,
    pub width: u32,
    pub height: u32,
    pub taken: i64,
}

impl Image {
    fn photo(&self) -> Photo {
        Photo {
            date_taken_ms: self.taken,
            file_id: None,
            width: self.width,
            height: self.height,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Slot {
    pub photo: usize,
    pub rotation: u16,
    pub crop: Crop,
}

impl Slot {
    fn new(photo: usize) -> Self {
        Self {
            photo,
            rotation: 0,
            crop: Crop {
                zoom: 1.,
                x: 0.,
                y: 0.,
            },
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Page {
    pub layout: String,
    pub slots: Vec<Slot>,
    pub top: String,
    pub bottom: String,
    pub center: String,
    pub spread: bool,
    pub source: bool,
}

impl Page {
    fn blank(&self) -> bool {
        self.slots.is_empty()
            && self.center.is_empty()
            && self.top.is_empty()
            && self.bottom.is_empty()
    }

    fn arrange(&mut self, images: &[Image]) {
        self.layout = if self.slots.is_empty() {
            String::new()
        } else {
            layout::best_variant(
                &self
                    .slots
                    .iter()
                    .map(|s| images[s.photo].photo())
                    .collect::<Vec<_>>(),
            )
            .to_owned()
        };
    }

    fn normalize(&mut self, images: &[Image], cover: bool) -> Result<()> {
        let layout = variant(&self.layout);
        if self.slots.len() != layout.map_or(0, |v| v.frames.len())
            || (cover && self.slots.len() > 1)
            || self.slots.len() > 4
            || (!cover && layout.is_some_and(|v| v.cover_only))
        {
            return Err(Error::Layout);
        }
        if self.slots.is_empty() {
            self.top.clear();
            self.bottom.clear();
        } else {
            self.center.clear();
        }
        if let Some(v) = layout {
            for (slot, frame) in self.slots.iter_mut().zip(&v.frames) {
                let photo = images.get(slot.photo).ok_or(Error::Photo)?;
                if !slot.rotation.is_multiple_of(90) || slot.rotation >= 360 {
                    return Err(Error::Photo);
                }
                if photo.width == 0 || photo.height == 0 {
                    slot.crop.zoom = slot.crop.zoom.clamp(1., 4.);
                    continue;
                }
                let ratio = photo.width as f32 / photo.height as f32;
                let ratio = if slot.rotation.is_multiple_of(180) {
                    ratio
                } else {
                    1. / ratio
                };
                slot.crop = slot.crop.constrained(
                    ratio,
                    if self.spread {
                        2.
                    } else {
                        (frame.width / frame.height) as f32
                    },
                );
            }
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Book {
    pub title: String,
    pub photos: Vec<Image>,
    pub pages: Vec<Page>,
}

#[derive(Debug, Serialize, PartialEq, Eq)]
pub enum Error {
    Page,
    Photo,
    Layout,
    Cover,
    Spread,
    Required,
    Limit,
    Title,
    History,
}

type Result<T> = std::result::Result<T, Error>;

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "camelCase")]
pub enum Edit {
    Title {
        title: String,
    },
    Captions {
        top: String,
        bottom: String,
        center: String,
    },
    Layout {
        key: String,
    },
    Crop {
        slot: usize,
        crop: Crop,
    },
    Rotate {
        slot: usize,
    },
    Remove {
        slot: usize,
    },
    Spread,
    Insert {
        after: bool,
        count: usize,
    },
    Delete,
    PhotoCaptions {
        captions: std::collections::HashMap<String, String>,
    },
    Regroup,
}

impl Book {
    pub fn from_album<'a>(
        files: impl IntoIterator<Item = crate::album::AlbumFile<'a>>,
        cover_id: Option<i64>,
        title: &str,
    ) -> Result<Self> {
        let photos: Vec<_> = files.into_iter().filter_map(|file| file.photo()).collect();
        let mut indices = layout::selected_indices(&photos);
        if indices.is_empty() {
            return Err(Error::Photo);
        }
        if let Some(id) = cover_id
            && let Some(cover) = photos.iter().position(|p| p.file_id == Some(id))
        {
            if let Some(index) = indices.iter().position(|&i| i == cover) {
                indices.remove(index);
            } else {
                indices.pop();
            }
            indices.insert(0, cover);
        }
        let selected: Vec<_> = indices.iter().map(|&i| photos[i]).collect();
        let title = normalized_title(title);
        let mut book = Self {
            title: spine_title(title).unwrap_or_default().to_owned(),
            photos: selected
                .iter()
                .map(|photo| {
                    Ok(Image {
                        id: photo.file_id.ok_or(Error::Photo)?.to_string(),
                        width: photo.width,
                        height: photo.height,
                        taken: photo.date_taken_ms,
                    })
                })
                .collect::<Result<_>>()?,
            pages: Vec::new(),
        };
        let order: Vec<_> = (0..selected.len()).collect();
        book.set_pages(layout::assemble(&selected, &order, MIN_PAGES));
        if !title.is_empty() {
            book.pages[0].top = title.to_owned();
            book.pages[0].layout = "1-padded".into();
        }
        book.validate()?;
        Ok(book)
    }

    fn regroup(&mut self) {
        let photos: Vec<_> = self.photos.iter().map(Image::photo).collect();
        self.set_pages(layout::imported_book(&photos));
    }

    fn set_pages(&mut self, pages: Vec<layout::Page>) {
        self.pages = pages
            .into_iter()
            .map(|p| Page {
                layout: p.variant.unwrap_or_default().to_owned(),
                slots: p.photo_indices.into_iter().map(Slot::new).collect(),
                ..Page::default()
            })
            .collect();
        self.pages
            .resize_with(self.pages.len().max(MIN_PAGES), Page::default);
    }

    fn validate(&mut self) -> Result<()> {
        let n = self.pages.len();
        if !(MIN_PAGES..=MAX_PAGES).contains(&n) || !n.is_multiple_of(2) {
            return Err(Error::Limit);
        }
        if !self.pages[n - 1].slots.is_empty() {
            return Err(Error::Cover);
        }
        for (i, p) in self.pages.iter_mut().enumerate() {
            p.normalize(&self.photos, i == 0)?;
        }
        for (i, p) in self.pages.iter().enumerate().filter(|(_, p)| p.spread) {
            let other = &self.pages[i ^ 1];
            if i < 2
                || i >= n - 2
                || !other.spread
                || p.source == other.source
                || p.slots.len() != 1
                || p.slots != other.slots
                || p.layout != "1-full"
            {
                return Err(Error::Spread);
            }
        }
        Ok(())
    }

    fn align(&mut self, focus: &mut usize, deleting: bool) {
        let mut i = 0;
        while i < self.pages.len() {
            if self.pages[i].spread {
                if i % 2 == 1 {
                    self.pages.insert(i, Page::default());
                    if *focus >= i {
                        *focus += 1
                    }
                    i += 1;
                }
                i += 2;
            } else {
                i += 1;
            }
        }
        if self.pages.len() % 2 == 1 {
            let end = self.pages.len() - 1;
            let start = self.pages.iter().rposition(|p| p.spread).unwrap_or(0) + 1;
            if let Some(index) = (start..end).find(|&i| deleting && self.pages[i].blank()) {
                self.pages.remove(index);
                if *focus > index {
                    *focus -= 1;
                }
            } else {
                self.pages.insert(end, Page::default());
            }
        }
        *focus = (*focus).min(self.pages.len() - 1);
    }

    fn sync_spread(&mut self, i: usize) {
        if self.pages[i].spread {
            self.pages[i ^ 1].slots = self.pages[i].slots.clone();
        }
    }

    fn apply(&mut self, i: usize, cmd: Edit) -> Result<usize> {
        let last = self.pages.len() - 1;
        let mut focus = i;
        let page = self.pages.get_mut(i).ok_or(Error::Page)?;
        let (start, end) = if page.spread { (i & !1, i | 1) } else { (i, i) };
        match cmd {
            Edit::Title { title } => {
                if spine_title(&title) != Some(title.as_str()) {
                    return Err(Error::Title);
                }
                self.title = normalized_title(&title).to_owned();
            }
            Edit::Captions {
                top,
                bottom,
                center,
            } => {
                if page.slots.is_empty() {
                    page.center = center;
                } else {
                    if (!top.is_empty() || !bottom.is_empty()) && page.layout == "1-full" {
                        if page.spread {
                            return Err(Error::Spread);
                        }
                        page.layout = if i == 0 { "1-padded" } else { "1-moderate" }.to_owned();
                    }
                    page.top = top;
                    page.bottom = bottom;
                }
            }
            Edit::Layout { key } => {
                if page.spread {
                    return Err(Error::Spread);
                }
                let layout = variant(&key).ok_or(Error::Layout)?;
                if layout.frames.len() != page.slots.len() {
                    return Err(Error::Layout);
                }
                page.layout = key;
            }
            Edit::Crop { slot, crop } => {
                page.slots.get_mut(slot).ok_or(Error::Photo)?.crop = crop;
                self.sync_spread(i);
            }
            Edit::Rotate { slot } => {
                let s = page.slots.get_mut(slot).ok_or(Error::Photo)?;
                let rotation = (s.rotation + 90) % 360;
                *s = Slot::new(s.photo);
                s.rotation = rotation;
                self.sync_spread(i);
            }
            Edit::Remove { slot } => {
                if slot >= page.slots.len() {
                    return Err(Error::Photo);
                }
                if page.spread {
                    self.pages[start..=end].fill(Page::default());
                } else {
                    page.slots.remove(slot);
                    page.arrange(&self.photos);
                }
            }
            Edit::Spread => {
                if page.spread {
                    for p in &mut self.pages[start..=end] {
                        if !p.source {
                            p.slots.clear();
                            p.layout.clear();
                        }
                        p.spread = false;
                        p.source = false;
                    }
                } else {
                    if i < 2 || i >= last - 1 || page.slots.len() != 1 || !self.pages[i ^ 1].blank()
                    {
                        return Err(Error::Spread);
                    }
                    let source = &self.pages[i].slots[0];
                    let slot = Slot {
                        rotation: source.rotation,
                        ..Slot::new(source.photo)
                    };
                    for j in [i, i ^ 1] {
                        let p = &mut self.pages[j];
                        p.layout = "1-full".into();
                        p.spread = true;
                        p.source = i == j;
                        p.slots = vec![slot.clone()];
                    }
                }
            }
            Edit::Insert { after, count } => {
                if count == 0 || count > MAX_PAGES - self.pages.len() {
                    return Err(Error::Limit);
                }
                focus = if after { end + 1 } else { start }.clamp(1, last);
                self.pages
                    .splice(focus..focus, (0..count).map(|_| Page::default()));
                self.align(&mut focus, false);
            }
            Edit::Delete => {
                if start == 0 || end == last {
                    return Err(Error::Cover);
                }
                if last < MIN_PAGES
                    || (page.blank()
                        && self.pages[1..last].iter().filter(|p| p.blank()).count() == 1)
                {
                    return Err(Error::Required);
                }
                self.pages.drain(start..=end);
                self.align(&mut focus, true);
            }
            Edit::PhotoCaptions { captions } => {
                for page in &mut self.pages[1..last] {
                    if let [slot] = page.slots.as_slice()
                        && !page.spread
                        && page.bottom.is_empty()
                        && let Some(value) = captions.get(&self.photos[slot.photo].id)
                        && !value.trim().is_empty()
                    {
                        if page.layout == "1-full" {
                            page.layout = "1-moderate".into();
                        }
                        page.bottom = value.split_whitespace().collect::<Vec<_>>().join(" ");
                    }
                }
            }
            Edit::Regroup => {
                self.regroup();
                focus = 0;
            }
        }
        self.validate()?;
        Ok(focus)
    }
}

#[derive(Deserialize)]
pub struct Draft {
    book: Book,
    focus: usize,
}

#[derive(Default)]
pub struct Editor {
    book: Option<Book>,
    undo: VecDeque<(Book, usize)>,
    redo: Vec<(Book, usize)>,
}
#[derive(Serialize)]
pub struct Snapshot<'a> {
    pub book: &'a Book,
    pub focus: usize,
    pub faces: Vec<Option<usize>>,
    pub variants: &'static [Variant],
    pub safe: f64,
    pub price: u32,
    pub branding: Frame,
    pub undo: bool,
    pub redo: bool,
}

impl Editor {
    pub fn book(&self) -> Option<&Book> {
        self.book.as_ref()
    }

    pub fn open(&mut self, book: Book) -> Result<Snapshot<'_>> {
        self.resume(Draft { book, focus: 0 })
    }

    pub fn resume(&mut self, draft: Draft) -> Result<Snapshot<'_>> {
        let Draft { mut book, focus } = draft;
        if book.photos.iter().any(|p| p.id.parse::<i64>().is_err()) {
            return Err(Error::Photo);
        }
        book.validate()?;
        if focus >= book.pages.len() {
            return Err(Error::Page);
        }
        book.title = normalized_title(&book.title).to_owned();
        self.undo.clear();
        self.redo.clear();
        self.book = Some(book);
        self.snapshot(focus)
    }

    fn snapshot(&self, focus: usize) -> Result<Snapshot<'_>> {
        let book = self.book.as_ref().ok_or(Error::Page)?;
        Ok(Snapshot {
            book,
            focus,
            faces: layout::flip_pages(book.pages.len())
                .map(|p| p.page_index)
                .collect(),
            variants: &VARIANTS,
            safe: SAFE_MARGIN,
            price: crate::format::LAYFLAT_PRICE,
            branding: BACK_COVER_LOGO,
            undo: !self.undo.is_empty(),
            redo: !self.redo.is_empty(),
        })
    }

    pub fn edit(&mut self, i: usize, cmd: Edit) -> Result<Snapshot<'_>> {
        let current = self.book.as_mut().ok_or(Error::Page)?;
        let mut next = current.clone();
        let focus = next.apply(i, cmd)?;
        if *current != next {
            self.undo.push_back((std::mem::replace(current, next), i));
            if self.undo.len() > 50 {
                self.undo.pop_front();
            }
            self.redo.clear();
        }
        self.snapshot(focus)
    }

    pub fn history(&mut self, redo: bool, current: usize) -> Result<Snapshot<'_>> {
        let (book, focus) = if redo {
            self.redo.pop()
        } else {
            self.undo.pop_back()
        }
        .ok_or(Error::History)?;
        let old = self.book.replace(book).ok_or(Error::Page)?;
        if redo {
            self.undo.push_back((old, current));
        } else {
            self.redo.push((old, current));
        }
        self.snapshot(focus)
    }
}

#[cfg(test)]
pub(crate) fn test_book() -> Book {
    Book::from_album(
        [(3, 2000), (2, 1000), (4, 3000), (1, 1000), (5, 4000)]
            .into_iter()
            .map(|(id, time)| crate::album::AlbumFile {
                id,
                name: "lake.jpg",
                created_at_micros: time,
                ..Default::default()
            }),
        Some(3),
        "Alps 🏔",
    )
    .unwrap()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn album_cover_is_not_repeated_and_emoji_stay_off_the_spine() {
        let book = test_book();
        let ids = book
            .pages
            .iter()
            .flat_map(|p| &p.slots)
            .map(|s| book.photos[s.photo].id.as_str());
        assert!(ids.eq(["3", "1", "2", "4", "5"]));
        assert_eq!(book.pages[0].top, "Alps 🏔");
        assert!(book.title.is_empty());
    }

    #[test]
    fn spine_title_uses_web_character_rules() {
        for title in ["Été #1", "結婚式 * ★"] {
            assert!(spine_title(title).is_some(), "{title}");
        }
        for title in ["Paris 🇫🇷", "1️⃣", "#\u{20e3}", "©"] {
            assert!(spine_title(title).is_none(), "{title}");
        }
        let limit = "𐐀".repeat(150);
        let pasted = format!("{limit}more");
        assert_eq!(spine_title(&pasted), Some(limit.as_str()));
    }

    #[test]
    fn photo_captions_skip_covers_manual_text_and_spreads() {
        let mut book = test_book();
        book.pages[1].bottom = "Mine".into();
        book.apply(3, Edit::Remove { slot: 0 }).unwrap();
        book.apply(2, Edit::Spread).unwrap();
        let captions = book
            .photos
            .iter()
            .map(|p| (p.id.clone(), "A\n day".into()))
            .collect();
        book.apply(0, Edit::PhotoCaptions { captions }).unwrap();
        let text = book.pages[..5].iter().map(|p| p.bottom.as_str());
        assert!(text.eq(["", "Mine", "", "", "A day"]));
    }

    #[test]
    fn editing_the_right_half_survives_realignment_and_undo() {
        let mut book = test_book();
        book.pages[3].top = "Caption".into();
        let mut editor = Editor::default();
        editor.open(book).unwrap();
        editor.edit(3, Edit::Remove { slot: 0 }).unwrap();
        editor.edit(2, Edit::Rotate { slot: 0 }).unwrap();
        editor.edit(2, Edit::Spread).unwrap();
        let crop = Crop {
            zoom: 1.,
            x: 0.16,
            y: 0.,
        };
        editor.edit(3, Edit::Crop { slot: 0, crop }).unwrap();
        editor
            .edit(
                1,
                Edit::Insert {
                    after: true,
                    count: 1,
                },
            )
            .unwrap();
        let split = editor.edit(5, Edit::Spread).unwrap();
        let slot = &split.book.pages[4].slots[0];
        assert_eq!((slot.rotation, slot.crop), (90, crop));
        assert!(split.book.pages[5].blank());
        let restored = editor.history(false, 4).unwrap();
        assert_eq!(restored.focus, 5);
        assert_eq!(restored.book.pages[5].slots[0].crop, crop);
        let removed = editor.edit(5, Edit::Remove { slot: 0 }).unwrap();
        assert!(removed.book.pages[4..=5].iter().all(Page::blank));
        assert!(!removed.redo);
    }
}
