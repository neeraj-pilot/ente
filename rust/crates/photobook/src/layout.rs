use crate::format::{MAX_PAGES, MIN_PAGES};
use crate::variants::{Frame, variant};

#[derive(Clone, Copy, Debug)]
pub struct Photo {
    pub date_taken_ms: i64,
    pub file_id: Option<i64>,
    pub width: u32,
    pub height: u32,
}

impl Photo {
    fn aspect_ratio(&self) -> f64 {
        if self.width == 0 || self.height == 0 {
            return 1.0;
        }
        f64::from(self.width) / f64::from(self.height)
    }

    fn landscape(&self) -> bool {
        self.aspect_ratio() > 1.15
    }
}

#[derive(Clone, Debug, Default)]
pub struct Page {
    pub variant: Option<&'static str>,
    pub photo_indices: Vec<usize>,
}

impl Page {
    pub fn frames(&self) -> &'static [Frame] {
        self.variant
            .and_then(variant)
            .map_or(&[], |v| v.frames.as_slice())
    }
}

pub fn default_variant(count: usize) -> &'static str {
    match count {
        0 | 1 => "1-moderate",
        2 => "2-side",
        3 => "3-left1-right2",
        _ => "4-grid",
    }
}

pub fn best_variant(photos: &[Photo]) -> &'static str {
    match photos {
        [a, b] if a.landscape() && b.landscape() => "2-stacked",
        [a, _, _] if a.landscape() => "3-top1-bot2",
        [_, _, _, _, ..] if photos.iter().any(Photo::landscape) => "4-top1-bot3",
        _ => default_variant(photos.len()),
    }
}

const CYCLE: [usize; 8] = [2, 3, 1, 4, 2, 3, 1, 2];

pub(crate) fn group_size(page: usize) -> usize {
    CYCLE[page % CYCLE.len()]
}

fn last_capacity(size: usize) -> usize {
    (size + 1).min(4)
}

pub fn capacity(pages: usize) -> usize {
    let interior = (pages - pages % 2).saturating_sub(2);
    let mut count = 1;
    for page in 0..interior {
        let size = group_size(page);
        count += if page + 1 == interior {
            last_capacity(size)
        } else {
            size
        };
    }
    count
}

pub fn ordered_indices(photos: &[Photo]) -> Vec<usize> {
    let mut indices: Vec<_> = (0..photos.len()).collect();
    indices.sort_by_key(|&i| (photos[i].date_taken_ms, photos[i].file_id));
    indices
}

pub(crate) const BURST_GAP_MS: u64 = 2_000;

fn collapse_bursts(photos: &[Photo], indices: &[usize]) -> (Vec<usize>, Vec<usize>) {
    let mut kept = Vec::new();
    let mut collapsed = Vec::new();
    let mut prev_time: Option<i64> = None;
    for (pos, &index) in indices.iter().enumerate() {
        let time = photos[index].date_taken_ms;
        if prev_time.is_none_or(|prev| time.abs_diff(prev) >= BURST_GAP_MS) {
            kept.push(pos);
        } else {
            collapsed.push(pos);
        }
        prev_time = Some(time);
    }
    (kept, collapsed)
}

fn pick_from_slice(slice: &[usize], count: usize) -> impl Iterator<Item = usize> {
    (0..count).map(move |i| slice[(i as u64 * slice.len() as u64 / count as u64) as usize])
}

fn allocate_picks(slices: &[Vec<usize>], limit: usize) -> Vec<usize> {
    let mut picks: Vec<usize> = slices
        .iter()
        .map(|slice| usize::from(!slice.is_empty()))
        .collect();
    let left = limit - picks.iter().sum::<usize>();
    for _ in 0..left {
        let best = slices
            .iter()
            .enumerate()
            .filter(|&(i, slice)| picks[i] < slice.len())
            .max_by(|&(a, slice_a), &(b, slice_b)| {
                let lhs = slice_a.len() as u128 * (picks[b] + 1) as u128;
                let rhs = slice_b.len() as u128 * (picks[a] + 1) as u128;
                lhs.cmp(&rhs).then(b.cmp(&a))
            });
        if let Some((index, _)) = best {
            picks[index] += 1;
        }
    }
    picks
}

pub fn selected_indices(photos: &[Photo]) -> Vec<usize> {
    let indices = ordered_indices(photos);
    let limit = capacity(MAX_PAGES);
    if indices.len() <= limit {
        return indices;
    }
    let (mut kept, collapsed) = collapse_bursts(photos, &indices);
    if kept.len() <= limit {
        kept.extend(pick_from_slice(&collapsed, limit - kept.len()));
        kept.sort_unstable();
        return kept.into_iter().map(|pos| indices[pos]).collect();
    }
    sample_over_time(photos, &indices, kept, limit)
}

pub(crate) fn sample_over_time(
    photos: &[Photo],
    indices: &[usize],
    kept: Vec<usize>,
    limit: usize,
) -> Vec<usize> {
    let start = photos[indices[kept[0]]].date_taken_ms;
    let end = photos[indices[kept[kept.len() - 1]]].date_taken_ms;
    let span = end.abs_diff(start);
    let mut slices = vec![Vec::new(); limit];
    for pos in kept {
        let index = indices[pos];
        let offset = photos[index].date_taken_ms.abs_diff(start);
        let slice = (u128::from(offset) * limit as u128 / u128::from(span)) as usize;
        slices[slice.min(limit - 1)].push(index);
    }
    let picks = allocate_picks(&slices, limit);
    slices
        .iter()
        .zip(picks)
        .flat_map(|(slice, count)| pick_from_slice(slice, count))
        .collect()
}

fn page(photos: &[Photo], indices: &[usize]) -> Page {
    let group: Vec<_> = indices.iter().map(|&i| photos[i]).collect();
    Page {
        variant: Some(best_variant(&group)),
        photo_indices: indices.to_vec(),
    }
}

fn crop_loss(photos: &[Photo], page: &Page) -> f64 {
    page.photo_indices
        .iter()
        .zip(page.frames())
        .fold(0.0, |loss, (&index, frame)| {
            let photo = photos[index].aspect_ratio();
            let slot = frame.width / frame.height;
            loss + 1.0 - (photo / slot).min(slot / photo)
        })
}

pub(crate) fn interior_pages(photos: &[Photo], mut indices: &[usize]) -> Vec<Page> {
    let mut pages = Vec::new();
    while !indices.is_empty() {
        let size = group_size(pages.len());
        let count = if indices.len() <= last_capacity(size) {
            indices.len()
        } else {
            size
        };
        let (group, rest) = indices.split_at(count);
        pages.push(page(photos, group));
        indices = rest;
    }
    if pages.len() % 2 == 1 {
        let Some(index) = pages.iter().rposition(|p| p.photo_indices.len() > 1) else {
            pages.push(Page::default());
            return pages;
        };
        let group = &pages[index].photo_indices;
        let best = (1..group.len())
            .map(|i| {
                let (left, right) = group.split_at(i);
                let balance = left.len().abs_diff(right.len());
                let pair = [page(photos, left), page(photos, right)];
                let loss = crop_loss(photos, &pair[0]) + crop_loss(photos, &pair[1]);
                (pair, loss, balance)
            })
            .min_by(|a, b| a.1.total_cmp(&b.1).then(a.2.cmp(&b.2)));
        if let Some((pair, _, _)) = best {
            pages.splice(index..=index, pair);
        }
    }
    pages
}

pub(crate) fn assemble(photos: &[Photo], indices: &[usize], min_pages: usize) -> Vec<Page> {
    let Some((&cover, interior)) = indices.split_first() else {
        return Vec::new();
    };
    assemble_book(photos, Some(cover), interior, min_pages)
}

pub(crate) fn assemble_book(
    photos: &[Photo],
    cover: Option<usize>,
    interior: &[usize],
    min_pages: usize,
) -> Vec<Page> {
    let mut pages = vec![Page {
        variant: cover.map(|_| "1-full"),
        photo_indices: cover.into_iter().collect(),
    }];
    let grouped = interior_pages(photos, interior);
    let target = interior.len().min(min_pages.saturating_sub(2));
    if grouped.len() < target {
        for i in 0..target {
            let start = i * interior.len() / target;
            let end = (i + 1) * interior.len() / target;
            pages.push(page(photos, &interior[start..end]));
        }
    } else {
        pages.extend(grouped);
    }
    pages.push(Page::default());
    if pages.len() < min_pages {
        pages.resize_with(min_pages, Page::default);
    }
    pages
}

pub fn auto_layout(photos: &[Photo]) -> Vec<Page> {
    assemble(photos, &ordered_indices(photos), 0)
}

pub fn imported_book(photos: &[Photo]) -> Vec<Page> {
    assemble(photos, &selected_indices(photos), MIN_PAGES)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Side {
    Outside,
    Blank,
    Page(usize),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Spread {
    pub left: Side,
    pub right: Side,
}

pub fn spreads(count: usize) -> Vec<Spread> {
    use Side::{Blank, Outside, Page};
    if count == 0 {
        return Vec::new();
    }
    let mut spreads = vec![Spread {
        left: Outside,
        right: Page(0),
    }];
    if count > 2 {
        spreads.push(Spread {
            left: Blank,
            right: Page(1),
        });
        for i in (2..count - 1).step_by(2) {
            spreads.push(Spread {
                left: Page(i),
                right: if i + 1 < count - 1 {
                    Page(i + 1)
                } else {
                    Blank
                },
            });
        }
    }
    if count > 1 {
        spreads.push(Spread {
            left: Page(count - 1),
            right: Outside,
        });
    }
    spreads
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FlipPage {
    pub page_index: Option<usize>,
    pub spread_index: usize,
}

pub fn flip_pages(count: usize) -> impl Iterator<Item = FlipPage> {
    spreads(count)
        .into_iter()
        .enumerate()
        .flat_map(|(spread_index, spread)| {
            [spread.left, spread.right]
                .into_iter()
                .filter_map(move |side| {
                    let page_index = match side {
                        Side::Outside => return None,
                        Side::Blank => None,
                        Side::Page(index) => Some(index),
                    };
                    Some(FlipPage {
                        page_index,
                        spread_index,
                    })
                })
        })
}
