use super::{Book, Error, Library, MAX_PAGES, Result, Source, group, target};
use serde::{Deserialize, Serialize};
use std::{cmp::Reverse, ops::Range};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MonthChange {
    Grow,
    Shrink,
}

#[derive(Serialize)]
pub struct MonthSummary<'a> {
    pub number: u8,
    pub name: &'a str,
    pub start: usize,
    pub days: Vec<Option<(u8, u8)>>,
    pub total: usize,
    pub unused: usize,
    pub can_shrink: bool,
}

impl Book {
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

    pub(in crate::editor) fn restore_automatic(&mut self, initial: Option<&Book>) {
        let Some(original) = initial else {
            return;
        };
        for i in (2..self.end_months()).step_by(2) {
            if self.pages[i].month.is_some() || self.pages[i].automatic.is_some() {
                continue;
            }
            let mut pair = self.pages[i..i + 2].to_vec();
            pair[0].automatic = Some(true);
            let automatic = original.pages.as_chunks::<2>().0.iter().any(|pages| {
                pages.as_slice() == pair
                    && pages
                        .iter()
                        .flat_map(|p| &p.slots)
                        .all(|s| original.photos[s.photo].id == self.photos[s.photo].id)
            });
            self.pages[i].automatic = Some(automatic);
        }
    }

    fn spread_photos<'a>(
        &'a self,
        i: usize,
        library: &'a Library,
        number: u8,
    ) -> impl Iterator<Item = &'a super::CalendarPhoto> {
        self.pages[i..i + 2]
            .iter()
            .filter(|p| !p.spread || p.source)
            .flat_map(|p| &p.slots)
            .filter_map(|s| library.files.get(&self.photos[s.photo].id))
            .filter(move |f| f.month == number)
    }

    pub(in crate::editor) fn month_summaries<'a>(
        &self,
        library: Option<&'a Library>,
        unused: &[&str],
    ) -> Vec<MonthSummary<'a>> {
        let Some(library) = library.filter(|_| self.year.is_some()) else {
            return vec![];
        };
        let mut counts = [0; 12];
        for id in unused {
            counts[usize::from(library.files[*id].month - 1)] += 1;
        }
        self.chapters()
            .map(|(number, pages)| {
                let index = usize::from(number - 1);
                MonthSummary {
                    number,
                    name: &library.names[index],
                    start: pages.start,
                    total: library.totals[index],
                    unused: counts[index],
                    can_shrink: self.shrink_target(library, number, pages.clone()).is_some(),
                    days: pages
                        .step_by(2)
                        .map(|i| {
                            self.spread_photos(i, library, number)
                                .map(|f| (f.day, f.day))
                                .reduce(|(lo, hi), (d, _)| (lo.min(d), hi.max(d)))
                        })
                        .collect(),
                }
            })
            .collect()
    }

    fn shrink_target(&self, library: &Library, number: u8, pages: Range<usize>) -> Option<usize> {
        let mut counts = [0; 32];
        for i in pages.clone().step_by(2) {
            for f in self.spread_photos(i, library, number) {
                counts[usize::from(f.day)] += 1;
            }
        }
        (pages.start + 2..pages.end)
            .step_by(2)
            .filter(|&i| self.pages[i].automatic == Some(true))
            .min_by_key(|&i| {
                let mut remaining = counts;
                let mut favorites = 0;
                let mut lost_days = 0;
                let mut photos = 0;
                for f in self.spread_photos(i, library, number) {
                    favorites += usize::from(f.favorite);
                    photos += 1;
                    let count = &mut remaining[usize::from(f.day)];
                    *count -= 1;
                    lost_days += usize::from(*count == 0);
                }
                (favorites, lost_days, photos, Reverse(i))
            })
    }

    pub(in crate::editor) fn resize_month(
        &mut self,
        source: &Source,
        page: usize,
        change: MonthChange,
    ) -> Result<usize> {
        let library = source
            .year
            .as_ref()
            .filter(|_| self.year.is_some())
            .ok_or(Error::Page)?;
        let (number, pages) = self
            .chapters()
            .find(|(_, range)| range.contains(&page))
            .ok_or(Error::Page)?;
        if matches!(change, MonthChange::Shrink) {
            let at = self
                .shrink_target(library, number, pages.clone())
                .ok_or(Error::Required)?;
            self.remove_month_spread(at)?;
            return Ok(at.min(pages.end - 4));
        }
        if pages.len() >= 8 || self.pages.len() >= MAX_PAGES {
            return Err(Error::Limit);
        }
        let mut seen = [false; 32];
        for i in pages.clone().step_by(2) {
            for photo in self.spread_photos(i, library, number) {
                seen[usize::from(photo.day)] = true;
            }
        }
        let placed = self.placed();
        let mut choices = source
            .photos
            .iter()
            .filter(|photo| !placed.contains(photo.id.as_str()))
            .map(|p| (p, &library.files[&p.id]))
            .filter(|(_, f)| f.month == number)
            .collect::<Vec<_>>();
        choices.sort_by_key(|(p, f)| {
            (
                seen[usize::from(f.day)],
                !f.favorite,
                f.day,
                p.taken,
                p.id.parse::<i64>().ok(),
            )
        });
        let day = choices.first().ok_or(Error::Photo)?.1.day;
        let mut selected = choices
            .into_iter()
            .filter(|(_, f)| f.day == day)
            .take(target(2))
            .map(|(p, _)| p)
            .collect::<Vec<_>>();
        selected.sort_by_key(|p| (p.taken, p.id.parse::<i64>().ok()));
        let at = (pages.start + 2..pages.end)
            .step_by(2)
            .find(|&i| self.spread_photos(i, library, number).all(|f| f.day > day))
            .unwrap_or(pages.end);
        let slots = self.unused_slots(source, selected.iter().map(|p| p.id.clone()).collect())?;
        let mut pair = group(&self.photos, slots, 2);
        pair[0].automatic = Some(true);
        self.pages.splice(at..at, pair);
        Ok(at)
    }
}
