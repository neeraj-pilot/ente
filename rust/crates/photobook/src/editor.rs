use crate::{
    format::{MAX_PAGES, MIN_PAGES, SAFE_MARGIN},
    layout::{self, Photo},
    motion::Crop,
    variants::{Frame, VARIANTS, Variant, variant},
};
use serde::{Deserialize, Serialize};
use std::collections::{HashSet, VecDeque};

use unicode_properties::UnicodeEmoji;

mod placement;
mod print_check;
mod year;
pub use print_check::PrintCheck;
pub use year::{MonthChange, MonthSummary, YearPhoto, YearSource};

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

impl TryFrom<&Photo> for Image {
    type Error = Error;

    fn try_from(photo: &Photo) -> Result<Self> {
        Ok(Self {
            id: photo.file_id.ok_or(Error::Photo)?.to_string(),
            width: photo.width,
            height: photo.height,
            taken: photo.date_taken_ms,
        })
    }
}

impl Image {
    fn aspect(&self) -> Option<f32> {
        (self.width > 0 && self.height > 0).then(|| self.width as f32 / self.height as f32)
    }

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
    fn oriented(&self, aspect: f32) -> f32 {
        if self.rotation.is_multiple_of(180) {
            aspect
        } else {
            1. / aspect
        }
    }

    fn rotate(&mut self, aspect: Option<f32>, frame: f32) {
        let crop = self.crop;
        let ratio = self.oriented(aspect.unwrap_or(1.));
        // Translate frame offsets to fractions of the covered photo before turning.
        let size = |r: f32| ((r / frame).max(1.), (frame / r).max(1.));
        let (w, h) = size(ratio);
        let (turned_w, turned_h) = size(1. / ratio);
        self.crop.x = -crop.y / h * turned_w;
        self.crop.y = crop.x / w * turned_h;
        if aspect.is_some() {
            self.crop = self.crop.constrained(1. / ratio, frame);
        }
        self.rotation = (self.rotation + 90) % 360;
    }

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
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub month: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    automatic: Option<bool>,
    pub layout: String,
    pub slots: Vec<Slot>,
    pub top: String,
    pub bottom: String,
    pub center: String,
    pub spread: bool,
    pub source: bool,
}

fn frame_aspect(frame: &Frame, spread: bool) -> f32 {
    if spread {
        2.
    } else {
        (frame.width / frame.height) as f32
    }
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
            || ((cover || self.month.is_some()) && self.slots.len() > 1)
            || self.slots.len() > 4
            || (!cover && self.month.is_none() && layout.is_some_and(|v| v.cover_only))
        {
            return Err(Error::Layout);
        }
        if self.slots.is_empty() {
            self.top.clear();
            self.bottom.clear();
        } else {
            if self.month.is_some()
                && self.layout != "1-padded"
                && (!self.top.is_empty() || !self.bottom.is_empty())
            {
                return Err(Error::Layout);
            }
            self.center.clear();
        }
        if let Some(v) = layout {
            for (slot, frame) in self.slots.iter_mut().zip(&v.frames) {
                let photo = images.get(slot.photo).ok_or(Error::Photo)?;
                if !slot.rotation.is_multiple_of(90) || slot.rotation >= 360 {
                    return Err(Error::Photo);
                }
                if let Some(aspect) = photo.aspect() {
                    slot.crop = slot
                        .crop
                        .constrained(slot.oriented(aspect), frame_aspect(frame, self.spread));
                } else {
                    slot.crop.zoom = slot.crop.zoom.clamp(1., 4.);
                }
            }
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Book {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    year: Option<year::Year>,
    pub title: String,
    #[serde(default)]
    custom_cover_title: bool,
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
        aspect: Option<f32>,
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
    Replace {
        slot: usize,
        photo: String,
    },
    Swap {
        slot: usize,
        page: usize,
        other: usize,
    },
    Move {
        slot: usize,
        page: usize,
    },
    Add {
        photos: Vec<String>,
    },
    AddPages {
        photos: Vec<String>,
    },
    ResizeMonth {
        change: MonthChange,
    },
    MoveSpread {
        to: usize,
    },
    InsertSpread,
    RemoveSpread,
    StartOver,
}

impl Book {
    pub fn from_album<'a>(
        files: impl IntoIterator<Item = crate::album::AlbumFile<'a>>,
        cover_id: Option<i64>,
        title: &str,
    ) -> Result<Self> {
        let photos: Vec<_> = files.into_iter().filter_map(|file| file.photo()).collect();
        Self::from_photos(&photos, cover_id, title)
    }

    fn from_photos(photos: &[Photo], cover_id: Option<i64>, title: &str) -> Result<Self> {
        let mut indices = layout::selected_indices(photos);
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
            year: None,
            title: spine_title(title).unwrap_or_default().to_owned(),
            custom_cover_title: false,
            photos: selected
                .iter()
                .map(Image::try_from)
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

    fn regroup(&mut self, source: &Source) {
        if self.year.is_some() {
            return self.regroup_months();
        }
        let photos: Vec<_> = self.photos.iter().map(Image::photo).collect();
        let cover = self.pages[0].clone();
        let photo = cover.slots.first().map(|s| s.photo);
        let available: HashSet<_> = source.photos.iter().map(|p| &p.id).collect();
        let interior: Vec<_> = (0..photos.len())
            .filter(|&i| Some(i) != photo && available.contains(&self.photos[i].id))
            .take(layout::capacity(MAX_PAGES) - 1)
            .collect();
        self.set_pages(layout::assemble_book(&photos, photo, &interior, MIN_PAGES));
        self.pages[0] = cover;
    }

    fn set_pages(&mut self, pages: Vec<layout::Page>) {
        self.pages = pages.into_iter().map(Page::from).collect();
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
        self.validate_months()?;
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

    fn apply(&mut self, source: &Source, i: usize, cmd: Edit) -> Result<usize> {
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
                if !self.custom_cover_title {
                    let cover = &mut self.pages[0];
                    if cover.slots.is_empty() {
                        cover.center.clone_from(&self.title);
                    } else {
                        cover.top.clone_from(&self.title);
                        if !cover.top.is_empty() && cover.layout == "1-full" {
                            cover.layout = "1-padded".into();
                        }
                    }
                }
            }
            Edit::Captions {
                top,
                bottom,
                center,
            } => {
                if i == 0 && (page.top != top || page.center != center) {
                    self.custom_cover_title = true;
                }
                if page.slots.is_empty() {
                    page.center = center;
                } else {
                    if (!top.is_empty() || !bottom.is_empty())
                        && (page.layout == "1-full" || page.month.is_some())
                    {
                        if page.spread {
                            return Err(Error::Spread);
                        }
                        page.layout = if i == 0 || page.month.is_some() {
                            "1-padded"
                        } else {
                            "1-moderate"
                        }
                        .to_owned();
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
            Edit::Rotate { slot, aspect } => {
                let s = page.slots.get_mut(slot).ok_or(Error::Photo)?;
                let frame = &variant(&page.layout).ok_or(Error::Layout)?.frames[slot];
                let aspect = self.photos[s.photo].aspect().or(aspect);
                s.rotate(aspect, frame_aspect(frame, page.spread));
                self.sync_spread(i);
            }
            Edit::Remove { slot } => {
                self.take(i, slot)?;
            }
            Edit::Replace { slot, photo } => {
                if let Some((page, other)) = self.placement(&photo) {
                    self.swap(i, slot, page, other)?;
                } else {
                    let replacement = self.source_photo(source, &photo)?;
                    *self.slot_mut(i, slot)? = Slot::new(replacement);
                    self.sync_spread(i);
                }
            }
            Edit::Swap {
                slot,
                page: to,
                other,
            } => {
                self.swap(i, slot, to, other)?;
                focus = to;
            }
            Edit::Move { slot, page: to } => {
                if to == i || (page.spread && to == i ^ 1) {
                    return Err(Error::Page);
                }
                let moved = self.take(i, slot)?;
                self.place(to, vec![moved])?;
                focus = to;
            }
            Edit::Add { photos } => {
                let slots = self.unused_slots(source, photos)?;
                self.place(i, slots)?;
            }
            Edit::AddPages { photos } => {
                let slots = self.unused_slots(source, photos)?;
                focus = if self.year.is_some() {
                    self.add_month_pages(source, slots)?
                } else {
                    let photos: Vec<_> = self.photos.iter().map(Image::photo).collect();
                    let indices: Vec<_> = slots.iter().map(|s| s.photo).collect();
                    let pages = layout::interior_pages(&photos, &indices)
                        .into_iter()
                        .map(Page::from)
                        .collect();
                    self.insert_spreads(i, pages)?
                };
            }
            Edit::ResizeMonth { change } => focus = self.resize_month(source, i, change)?,
            Edit::MoveSpread { .. } | Edit::Insert { .. } | Edit::Delete if self.year.is_some() => {
                return Err(Error::Page);
            }
            Edit::MoveSpread { to } => focus = self.move_spread(i, to)?,
            Edit::InsertSpread => {
                if self.year.is_some() && !self.in_month(i) {
                    return Err(Error::Page);
                }
                focus = self.insert_spreads(i, vec![Page::default(); 2])?;
                if self.year.is_some() {
                    self.pages[focus].automatic = Some(false);
                }
            }
            Edit::RemoveSpread => {
                let start = self.pair_start(i)?;
                if self.year.is_some() {
                    self.remove_month_spread(start)?;
                } else if self.pages.len() == MIN_PAGES {
                    return Err(Error::Required);
                } else {
                    self.pages.drain(start..start + 2);
                }
                focus = start;
            }
            Edit::StartOver => {
                *self = source.initial.clone().ok_or(Error::Photo)?;
                focus = 0;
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
                        if page.month.is_some() {
                            page.layout = "1-padded".into();
                        } else if page.layout == "1-full" {
                            page.layout = "1-moderate".into();
                        }
                        page.bottom = value.split_whitespace().collect::<Vec<_>>().join(" ");
                    }
                }
            }
            Edit::Regroup => {
                self.regroup(source);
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
struct Source {
    year: Option<year::Library>,
    photos: Vec<Image>,
    initial: Option<Book>,
}

impl Source {
    fn from_book(book: &Book) -> Self {
        Self {
            year: None,
            photos: book.photos.clone(),
            initial: Some(book.clone()),
        }
    }
}

#[derive(Default)]
pub struct Editor {
    source: Source,
    book: Option<Book>,
    undo: VecDeque<(Book, usize)>,
    redo: Vec<(Book, usize)>,
}
#[derive(Serialize)]
pub struct Snapshot<'a> {
    pub book: &'a Book,
    pub focus: usize,
    pub unused: Vec<&'a str>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub months: Vec<MonthSummary<'a>>,
    pub print_check: PrintCheck,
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
        self.load(Source::from_book(&draft.book), draft)
    }

    pub fn open_album<'a>(
        &mut self,
        files: impl IntoIterator<Item = crate::album::AlbumFile<'a>>,
        cover_id: Option<i64>,
        title: &str,
        might_belong: &[i64],
        draft: Option<Draft>,
    ) -> Result<Snapshot<'_>> {
        let mut seen = HashSet::new();
        let mut photos: Vec<_> = files
            .into_iter()
            .filter_map(|file| file.photo())
            .filter(|p| seen.insert(p.file_id))
            .collect();
        let all = photos.iter().map(Image::try_from).collect::<Result<_>>()?;
        let deferred: HashSet<_> = might_belong.iter().copied().collect();
        photos.retain(|p| !p.file_id.is_some_and(|id| deferred.contains(&id)));
        let initial = (!photos.is_empty())
            .then(|| Book::from_photos(&photos, cover_id, title))
            .transpose()?;
        let draft = match draft {
            Some(draft) => draft,
            None => Draft {
                book: initial.clone().ok_or(Error::Photo)?,
                focus: 0,
            },
        };
        self.load(
            Source {
                year: None,
                photos: all,
                initial,
            },
            draft,
        )
    }

    fn load(&mut self, source: Source, draft: Draft) -> Result<Snapshot<'_>> {
        let Draft { mut book, focus } = draft;
        if book.photos.iter().any(|p| p.id.parse::<i64>().is_err()) {
            return Err(Error::Photo);
        }
        book.validate()?;
        if focus >= book.pages.len() {
            return Err(Error::Page);
        }
        book.title = normalized_title(&book.title).to_owned();
        let cover = &book.pages[0];
        let caption = if cover.slots.is_empty() {
            &cover.center
        } else {
            &cover.top
        };
        book.custom_cover_title |= spine_title(caption).unwrap_or_default() != book.title
            && !source
                .initial
                .as_ref()
                .is_some_and(|original| original.pages[0].top == *caption);
        if book.year.is_some() {
            book.restore_automatic(source.initial.as_ref());
        }
        self.source = source;
        self.undo.clear();
        self.redo.clear();
        self.book = Some(book);
        self.snapshot(focus)
    }

    fn snapshot(&self, focus: usize) -> Result<Snapshot<'_>> {
        let book = self.book.as_ref().ok_or(Error::Page)?;
        let mut missing = book.placed();
        let unused: Vec<_> = self
            .source
            .photos
            .iter()
            .map(|p| p.id.as_str())
            .filter(|id| !missing.remove(id))
            .collect();
        Ok(Snapshot {
            book,
            months: book.month_summaries(self.source.year.as_ref(), &unused),
            unused,
            print_check: book.print_check(&missing),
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
        let manual = current.year.is_some()
            && !matches!(
                cmd,
                Edit::StartOver
                    | Edit::RemoveSpread
                    | Edit::ResizeMonth { .. }
                    | Edit::InsertSpread
                    | Edit::AddPages { .. }
            );
        let focus = next.apply(&self.source, i, cmd)?;
        if manual {
            for (before, after) in current
                .pages
                .as_chunks::<2>()
                .0
                .iter()
                .zip(next.pages.as_chunks_mut::<2>().0)
            {
                after[0].automatic = before[0].automatic;
                if before != after && before[0].automatic.is_some() {
                    after[0].automatic = Some(false);
                }
            }
        }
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
    fn rebuilding_preserves_the_cover_and_opening_order() {
        let mut book = test_book();
        let original = book.clone();
        book.apply(&Source::from_book(&book), 2, Edit::Remove { slot: 0 })
            .unwrap();
        book.apply(&Source::from_book(&book), 2, Edit::Regroup)
            .unwrap();
        assert_eq!(book, original);
    }

    #[test]
    fn titles_follow_the_spine_until_edited_on_the_cover() {
        let mut book = test_book();
        let rename = |title: &str| Edit::Title {
            title: title.into(),
        };
        book.apply(&Source::from_book(&book), 1, rename("Lisbon"))
            .unwrap();
        assert_eq!(book.pages[0].top, "Lisbon");
        book.apply(
            &Source::from_book(&book),
            0,
            Edit::Captions {
                top: "Portugal".into(),
                bottom: String::new(),
                center: String::new(),
            },
        )
        .unwrap();
        book.apply(&Source::from_book(&book), 2, rename("Lisbon 2024"))
            .unwrap();
        book.apply(&Source::from_book(&book), 0, Edit::Regroup)
            .unwrap();
        assert_eq!(book.title, "Lisbon 2024");
        assert_eq!(book.pages[0].top, "Portugal");
    }

    #[test]
    fn an_old_spine_only_edit_does_not_detach_the_source_title() {
        let mut book = test_book();
        book.title = "Earlier edit".into();
        let mut editor = Editor::default();
        editor
            .open_album(
                [crate::album::AlbumFile {
                    id: 3,
                    name: "lake.jpg",
                    ..Default::default()
                }],
                Some(3),
                "Alps 🏔",
                &[],
                Some(Draft { book, focus: 0 }),
            )
            .unwrap();
        let view = editor
            .edit(
                1,
                Edit::Title {
                    title: "Hike".into(),
                },
            )
            .unwrap();
        assert_eq!(view.book.pages[0].top, "Hike");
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
        book.apply(&Source::from_book(&book), 3, Edit::Remove { slot: 0 })
            .unwrap();
        book.apply(&Source::from_book(&book), 2, Edit::Spread)
            .unwrap();
        let captions = book
            .photos
            .iter()
            .map(|p| (p.id.clone(), "A\n day".into()))
            .collect();
        book.apply(
            &Source::from_book(&book),
            0,
            Edit::PhotoCaptions { captions },
        )
        .unwrap();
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
        editor
            .edit(
                2,
                Edit::Rotate {
                    slot: 0,
                    aspect: None,
                },
            )
            .unwrap();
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
