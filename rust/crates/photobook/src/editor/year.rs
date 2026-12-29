use super::{Book, Draft, Editor, Error, Image, Page, Result, Slot, Snapshot, Source};
use crate::{
    album::AlbumFile,
    format::{MAX_PAGES, MIN_PAGES},
    layout::{self, Photo},
};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, HashMap},
    ops::Range,
};

mod resize;
pub use resize::{MonthChange, MonthSummary};

pub struct YearPhoto<'a> {
    pub file: AlbumFile<'a>,
    pub month: u8,
    pub day: u8,
    pub favorite: bool,
}

pub struct YearSource<'a> {
    pub year: i32,
    pub cover_id: Option<i64>,
    pub month_names: &'a [String],
    pub photos: &'a [YearPhoto<'a>],
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub(super) struct Year {
    number: i32,
    padding: usize,
}

pub(super) struct Library {
    names: Vec<String>,
    files: HashMap<String, CalendarPhoto>,
    totals: [usize; 12],
}

struct CalendarPhoto {
    month: u8,
    day: u8,
    favorite: bool,
}

#[derive(Clone, Copy)]
struct Candidate {
    index: usize,
    day: u8,
    favorite: bool,
}

#[derive(Default)]
struct Month {
    candidates: Vec<Candidate>,
    pages: usize,
}

fn page_count(n: usize, days: usize) -> usize {
    if n <= 5 {
        2
    } else if n >= 240 || days >= 20 {
        8
    } else if n >= 100 || days >= 12 {
        6
    } else {
        4
    }
}

fn target(pages: usize) -> usize {
    [5, 10, 15, 18][pages / 2 - 1]
}

fn square_fit(photo: &Photo) -> (std::cmp::Reverse<u64>, u32) {
    let short = photo.width.min(photo.height);
    let long = photo.width.max(photo.height);
    let loss = if short == 0 {
        u64::MAX
    } else {
        u64::from(long - short) * 1_000_000 / u64::from(long)
    };
    (std::cmp::Reverse(loss), short)
}

impl Month {
    fn prepare(&mut self, photos: &[Photo], cover: usize) {
        self.candidates.sort_by_key(|c| {
            (
                c.day,
                photos[c.index].date_taken_ms,
                photos[c.index].file_id,
            )
        });
        let bursts = self.candidates.chunk_by(|a, b| {
            a.day == b.day
                && photos[a.index]
                    .date_taken_ms
                    .abs_diff(photos[b.index].date_taken_ms)
                    < layout::BURST_GAP_MS
        });
        self.candidates = bursts
            .map(|burst| *burst.iter().find(|c| c.favorite).unwrap_or(&burst[0]))
            .collect();
        let days = self.candidates.chunk_by(|a, b| a.day == b.day).count();
        self.pages = page_count(self.candidates.len(), days);
        self.candidates.retain(|c| c.index != cover);
        self.candidates
            .sort_by_key(|c| (photos[c.index].date_taken_ms, photos[c.index].file_id));
    }

    fn pick(&self, photos: &[Photo]) -> Vec<usize> {
        let Some(opener) = self
            .candidates
            .iter()
            .rev()
            .max_by_key(|c| (c.favorite, square_fit(&photos[c.index])))
        else {
            return vec![];
        };
        let mut chosen = vec![opener.index];
        let mut counts = [0; 32];
        counts[opener.day as usize] = 1;
        let mut groups: [Vec<usize>; 4] = Default::default();
        for favorite in [true, false] {
            for c in &self.candidates {
                if c.favorite != favorite || c.index == opener.index {
                    continue;
                }
                let count = &mut counts[c.day as usize];
                let priority = match (favorite, *count) {
                    (true, 0..=2) => 0,
                    (false, 0) => 1,
                    (true, _) => 2,
                    (false, _) => 3,
                };
                groups[priority].push(c.index);
                *count += 1;
            }
        }
        for mut group in groups {
            let room = target(self.pages) - chosen.len();
            if room == 0 {
                break;
            }
            if group.len() > room {
                if photos[group[0]].date_taken_ms == photos[group[group.len() - 1]].date_taken_ms {
                    group.truncate(room);
                } else {
                    group =
                        layout::sample_over_time(photos, &group, (0..group.len()).collect(), room);
                }
            }
            chosen.extend(group);
        }
        chosen[1..].sort_by_key(|&i| (photos[i].date_taken_ms, photos[i].file_id));
        chosen
    }
}

fn allocate(months: &mut BTreeMap<u8, Month>) -> usize {
    let mut total = 4 + months.values().map(|m| m.pages).sum::<usize>();
    while total < MIN_PAGES {
        let Some(month) = months
            .values_mut()
            .rev()
            .filter(|m| m.pages < 8)
            .max_by_key(|m| m.candidates.len().saturating_sub(target(m.pages)))
        else {
            break;
        };
        if month.candidates.len() <= target(month.pages) {
            break;
        }
        month.pages += 2;
        total += 2;
    }
    MIN_PAGES.saturating_sub(total)
}

fn page(images: &[Image], slots: Vec<Slot>) -> Page {
    let mut page = Page {
        slots,
        ..Page::default()
    };
    page.arrange(images);
    page
}

fn group(images: &[Image], slots: Vec<Slot>, count: usize) -> Vec<Page> {
    let mut slots = slots.into_iter();
    (0..count)
        .map(|i| {
            let left = count - i - 1;
            let desired = layout::group_size(i + 1);
            let n = desired
                .max(slots.len().saturating_sub(4 * left))
                .min(slots.len().saturating_sub(left).max(1));
            page(images, slots.by_ref().take(n).collect())
        })
        .collect()
}

fn chapter(
    images: &[Image],
    month: u8,
    name: &str,
    mut slots: Vec<Slot>,
    count: usize,
) -> Vec<Page> {
    let mut opener = Page {
        month: Some(month),
        ..Page::default()
    };
    if slots.is_empty() {
        opener.center = name.to_owned();
    } else {
        opener.layout = "1-padded".into();
        opener.top = name.to_owned();
        opener.slots.push(slots.remove(0));
    }
    let mut pages = vec![opener];
    pages.extend(group(images, slots, count - 1));
    pages
}

impl Editor {
    pub fn open_year(
        &mut self,
        year: YearSource<'_>,
        draft: Option<Draft>,
    ) -> Result<Snapshot<'_>> {
        if year.month_names.len() != 12
            || draft
                .as_ref()
                .and_then(|d| d.book.year.as_ref())
                .is_some_and(|y| y.number != year.year)
        {
            return Err(Error::Page);
        }
        let mut photos = Vec::new();
        let mut months = BTreeMap::<u8, Month>::new();
        let mut library = Library {
            names: year.month_names.to_vec(),
            files: HashMap::new(),
            totals: [0; 12],
        };
        for file in year.photos {
            let Some(photo) = file.file.photo() else {
                continue;
            };
            if !(1..=12).contains(&file.month) || !(1..=31).contains(&file.day) {
                return Err(Error::Photo);
            }
            let id = file.file.id.to_string();
            let std::collections::hash_map::Entry::Vacant(entry) = library.files.entry(id) else {
                continue;
            };
            entry.insert(CalendarPhoto {
                month: file.month,
                day: file.day,
                favorite: file.favorite,
            });
            library.totals[usize::from(file.month - 1)] += 1;
            months
                .entry(file.month)
                .or_default()
                .candidates
                .push(Candidate {
                    index: photos.len(),
                    day: file.day,
                    favorite: file.favorite,
                });
            photos.push(photo);
        }
        let all = photos
            .iter()
            .map(Image::try_from)
            .collect::<Result<Vec<_>>>()?;
        let initial = if photos.is_empty() {
            None
        } else {
            let cover = photos
                .iter()
                .position(|p| p.file_id == year.cover_id)
                .unwrap_or(photos.len() / 2);
            for month in months.values_mut() {
                month.prepare(&photos, cover);
            }
            let padding = allocate(&mut months);
            let title = year.year.to_string();
            let mut book = Book {
                year: Some(Year {
                    number: year.year,
                    padding,
                }),
                title: title.clone(),
                custom_cover_title: false,
                photos: vec![all[cover].clone()],
                pages: vec![
                    Page {
                        layout: "1-padded".into(),
                        slots: vec![Slot::new(0)],
                        top: title,
                        ..Page::default()
                    },
                    Page::default(),
                ],
            };
            let mut quarters = [None; 4];
            for (&number, month) in &months {
                let picks = month.pick(&photos);
                let quarter = &mut quarters[usize::from((number - 1) / 3)];
                if quarter.is_none() {
                    *quarter = month
                        .candidates
                        .iter()
                        .map(|c| c.index)
                        .find(|i| !picks.contains(i));
                }
                let slots = book.include(&all, picks);
                let start = book.pages.len();
                book.pages.extend(chapter(
                    &book.photos,
                    number,
                    &year.month_names[number as usize - 1],
                    slots,
                    month.pages,
                ));
                for i in (start + 2..book.pages.len()).step_by(2) {
                    book.pages[i].automatic = Some(true);
                }
            }
            book.pages
                .resize_with(book.pages.len() + padding, Page::default);
            let slots = book.include(&all, quarters.into_iter().flatten());
            book.pages.push(page(&book.photos, slots));
            book.pages.push(Page::default());
            Some(book)
        };
        self.load(
            Source {
                photos: all,
                initial,
                year: Some(library),
            },
            draft,
        )
    }
}

impl Book {
    fn include(&mut self, all: &[Image], picks: impl IntoIterator<Item = usize>) -> Vec<Slot> {
        picks
            .into_iter()
            .map(|i| {
                self.photos.push(all[i].clone());
                Slot::new(self.photos.len() - 1)
            })
            .collect()
    }

    fn chapters(&self) -> impl Iterator<Item = (u8, Range<usize>)> {
        let end = self.end_months();
        let mut start = 2;
        std::iter::from_fn(move || {
            if start == end {
                return None;
            }
            let first = start;
            start = (first + 2..end)
                .step_by(2)
                .find(|&i| self.pages[i].month.is_some())
                .unwrap_or(end);
            Some((self.pages[first].month?, first..start))
        })
    }

    fn end_months(&self) -> usize {
        self.pages.len() - 2 - self.year.as_ref().map_or(0, |y| y.padding)
    }

    pub(super) fn in_month(&self, i: usize) -> bool {
        (2..self.end_months()).contains(&i)
    }

    pub(super) fn validate_months(&self) -> Result<()> {
        let Some(year) = &self.year else {
            return if self.pages.iter().any(|p| p.month.is_some()) {
                Err(Error::Page)
            } else {
                Ok(())
            };
        };
        if year.padding > self.pages.len() - 4 || !year.padding.is_multiple_of(2) {
            return Err(Error::Page);
        }
        let mut number = 0;
        let mut start = 0;
        for (i, page) in self.pages.iter().enumerate() {
            if let Some(month) = page.month {
                if !self.in_month(i)
                    || !i.is_multiple_of(2)
                    || month <= number
                    || month > 12
                    || page.spread
                {
                    return Err(Error::Page);
                }
                number = month;
                start = i;
            }
            if self.in_month(i) && (number == 0 || i >= start + 8) {
                return Err(Error::Limit);
            }
        }
        Ok(())
    }

    pub(super) fn remove_month_spread(&mut self, start: usize) -> Result<()> {
        if !self.in_month(start)
            || (self.pages[start].month.is_some()
                && self.in_month(start + 2)
                && self.pages[start + 2].month.is_none())
        {
            return Err(Error::Page);
        }
        self.pages.drain(start..start + 2);
        if self.pages.len() < MIN_PAGES {
            let at = self.end_months();
            self.pages
                .splice(at..at, [Page::default(), Page::default()]);
            self.year.as_mut().ok_or(Error::Page)?.padding += 2;
        }
        Ok(())
    }

    pub(super) fn add_month_pages(&mut self, source: &Source, slots: Vec<Slot>) -> Result<usize> {
        let library = source.year.as_ref().ok_or(Error::Page)?;
        let mut months = BTreeMap::<u8, Vec<Slot>>::new();
        for slot in slots {
            let month = library.files[&self.photos[slot.photo].id].month;
            months.entry(month).or_default().push(slot);
        }
        let mut focus = self.pages.len();
        for (number, mut slots) in months {
            let end = self
                .pages
                .iter()
                .position(|p| p.month > Some(number))
                .unwrap_or_else(|| self.end_months());
            let new = !self.pages[..end].iter().any(|p| p.month == Some(number));
            let count = 2 * (slots.len() + if new { 3 } else { 0 }).div_ceil(8);
            if self.pages.len() + count > MAX_PAGES {
                return Err(Error::Limit);
            }
            slots.sort_by_key(|slot| {
                let image = &self.photos[slot.photo];
                (image.taken, image.id.parse::<i64>().ok())
            });
            let mut pages = if new {
                if let Some((index, _)) = slots.iter().enumerate().rev().max_by_key(|(_, slot)| {
                    let image = &self.photos[slot.photo];
                    (
                        library.files[&image.id].favorite,
                        square_fit(&image.photo()),
                    )
                }) {
                    slots[..=index].rotate_right(1);
                }
                chapter(
                    &self.photos,
                    number,
                    &library.names[number as usize - 1],
                    slots,
                    count,
                )
            } else {
                group(&self.photos, slots, count)
            };
            for page in pages.iter_mut().step_by(2).filter(|p| p.month.is_none()) {
                page.automatic = Some(false);
            }
            self.pages.splice(end..end, pages);
            focus = focus.min(end);
        }
        Ok(focus)
    }

    pub(super) fn regroup_months(&mut self) {
        let chapters: Vec<_> = self.chapters().collect();
        for (_, pages) in chapters {
            let body = pages.start + 1..pages.end;
            let mut slots: Vec<_> = self.pages[body.clone()]
                .iter()
                .filter(|p| !p.spread || p.source)
                .flat_map(|page| &page.slots)
                .map(|slot| Slot::new(slot.photo))
                .collect();
            slots.sort_by_key(|s| self.photos[s.photo].taken);
            let grouped = group(&self.photos, slots, body.len());
            self.pages.splice(body, grouped);
        }
    }
}

#[cfg(test)]
mod tests;
