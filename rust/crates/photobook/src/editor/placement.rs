use super::{Book, Error, HashSet, MAX_PAGES, Page, Result, Slot, Source, layout};

impl From<layout::Page> for Page {
    fn from(page: layout::Page) -> Self {
        Self {
            layout: page.variant.unwrap_or_default().to_owned(),
            slots: page.photo_indices.into_iter().map(Slot::new).collect(),
            ..Self::default()
        }
    }
}

impl Book {
    pub(super) fn placed(&self) -> HashSet<&str> {
        self.pages
            .iter()
            .flat_map(|p| &p.slots)
            .map(|slot| self.photos[slot.photo].id.as_str())
            .collect()
    }

    pub(super) fn placement(&self, id: &str) -> Option<(usize, usize)> {
        self.pages.iter().enumerate().find_map(|(page, p)| {
            p.slots
                .iter()
                .position(|slot| self.photos[slot.photo].id == id)
                .map(|slot| (page, slot))
        })
    }

    pub(super) fn source_photo(&mut self, source: &Source, id: &str) -> Result<usize> {
        let photo = source
            .photos
            .iter()
            .find(|p| p.id == id)
            .ok_or(Error::Photo)?;
        if let Some(index) = self.photos.iter().position(|p| p.id == id) {
            return Ok(index);
        }
        self.photos.push(photo.clone());
        Ok(self.photos.len() - 1)
    }

    pub(super) fn unused_slots(&mut self, source: &Source, ids: Vec<String>) -> Result<Vec<Slot>> {
        if ids.is_empty() {
            return Err(Error::Photo);
        }
        if ids.len() > 4 * MAX_PAGES {
            return Err(Error::Limit);
        }
        let mut seen = HashSet::new();
        ids.iter()
            .map(|id| {
                if !seen.insert(id) || self.placement(id).is_some() {
                    return Err(Error::Photo);
                }
                self.source_photo(source, id).map(Slot::new)
            })
            .collect()
    }

    pub(super) fn slot_mut(&mut self, page: usize, slot: usize) -> Result<&mut Slot> {
        self.pages
            .get_mut(page)
            .ok_or(Error::Page)?
            .slots
            .get_mut(slot)
            .ok_or(Error::Photo)
    }

    pub(super) fn swap(&mut self, i: usize, slot: usize, to: usize, other: usize) -> Result<()> {
        let a = self.slot_mut(i, slot)?.clone();
        let b = self.slot_mut(to, other)?.clone();
        if a.photo == b.photo {
            return Err(Error::Photo);
        }
        *self.slot_mut(i, slot)? = Slot {
            rotation: b.rotation,
            ..Slot::new(b.photo)
        };
        *self.slot_mut(to, other)? = Slot {
            rotation: a.rotation,
            ..Slot::new(a.photo)
        };
        self.sync_spread(i);
        self.sync_spread(to);
        Ok(())
    }

    pub(super) fn take(&mut self, i: usize, slot: usize) -> Result<Slot> {
        let page = &mut self.pages[i];
        if slot >= page.slots.len() {
            return Err(Error::Photo);
        }
        let taken = page.slots.remove(slot);
        if page.spread {
            self.pages[i & !1..=i | 1].fill(Page::default());
        } else {
            if i == 0 || page.month.is_some() {
                page.center = std::mem::take(&mut page.top);
            }
            page.arrange(&self.photos);
        }
        Ok(taken)
    }

    pub(super) fn place(&mut self, i: usize, slots: Vec<Slot>) -> Result<()> {
        if i == self.pages.len() - 1 {
            return Err(Error::Cover);
        }
        let page = self.pages.get_mut(i).ok_or(Error::Page)?;
        if page.spread {
            return Err(Error::Spread);
        }
        let single = i == 0 || page.month.is_some();
        if page.slots.len() + slots.len() > if single { 1 } else { 4 } {
            return Err(Error::Layout);
        }
        if page.slots.is_empty() {
            page.top = std::mem::take(&mut page.center);
        }
        page.slots.extend(slots);
        page.arrange(&self.photos);
        if single && !page.top.is_empty() {
            page.layout = "1-padded".into();
        }
        Ok(())
    }

    pub(super) fn pair_start(&self, i: usize) -> Result<usize> {
        if !(2..self.pages.len() - 2).contains(&i) {
            return Err(Error::Page);
        }
        Ok(i & !1)
    }

    pub(super) fn insert_spreads(&mut self, i: usize, pages: Vec<Page>) -> Result<usize> {
        if self.pages.len() + pages.len() > MAX_PAGES {
            return Err(Error::Limit);
        }
        let after = ((i | 1) + 1).min(self.pages.len() - 2);
        self.pages.splice(after..after, pages);
        Ok(after)
    }

    pub(super) fn move_spread(&mut self, i: usize, to: usize) -> Result<usize> {
        let start = self.pair_start(i)?;
        let end = self.pair_start(to)?;
        let pair: Vec<_> = self.pages.drain(start..start + 2).collect();
        self.pages.splice(end..end, pair);
        Ok(end + (i % 2))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        album::AlbumFile,
        editor::{Draft, Edit, Editor},
        motion::Crop,
    };

    fn files(ids: impl IntoIterator<Item = i64>) -> impl Iterator<Item = AlbumFile<'static>> {
        ids.into_iter().map(|id| AlbumFile {
            id,
            name: "photo.jpg",
            created_at_micros: id * 1_000_000,
            width: Some(100),
            height: Some(100),
            ..Default::default()
        })
    }

    fn editor() -> Editor {
        let mut editor = Editor::default();
        editor
            .open_album(files(1..=9), Some(1), "Lisbon", &[6, 7, 8, 9], None)
            .unwrap();
        editor
    }

    fn id(book: &Book, page: usize, slot: usize) -> &str {
        &book.photos[book.pages[page].slots[slot].photo].id
    }

    #[test]
    fn rotating_a_spread_keeps_the_focal_point_and_clamps_to_the_turned_edges() {
        for (width, aspect) in [(200, None), (0, Some(2.))] {
            let mut e = editor();
            let book = e.book.as_mut().unwrap();
            book.photos[book.pages[2].slots[0].photo].width = width;
            e.edit(3, Edit::Remove { slot: 0 }).unwrap();
            e.edit(2, Edit::Spread).unwrap();
            let rotate = || Edit::Rotate { slot: 0, aspect };
            let crop = |x, y| Crop { zoom: 2., x, y };
            let set_crop = |x, y| Edit::Crop {
                slot: 0,
                crop: crop(x, y),
            };
            e.edit(2, set_crop(0.25, -0.125)).unwrap();
            let turned = e.edit(3, rotate()).unwrap();
            let pair = &turned.book.pages[2..=3];
            assert_eq!(pair[0].slots, pair[1].slots);
            let slot = &pair[0].slots[0];
            assert_eq!((slot.rotation, slot.crop), (90, crop(0.125, 1.)));
            for _ in 0..3 {
                e.edit(2, rotate()).unwrap();
            }
            let original = &e.book.as_ref().unwrap().pages[2].slots[0];
            assert_eq!((original.rotation, original.crop), (0, crop(0.25, -0.125)));

            e.edit(2, rotate()).unwrap();
            e.edit(2, set_crop(0.25, 3.)).unwrap();
            let next = e.edit(2, rotate()).unwrap();
            assert_eq!(next.book.pages[2].slots[0].crop, crop(-0.5, 0.25));
            let undo = e.history(false, 2).unwrap();
            assert_eq!(undo.book.pages[2].slots[0].crop, crop(0.25, 3.));
        }
    }

    #[test]
    fn invalid_placements_never_take_a_photo_out_of_its_original_slot() {
        let mut e = editor();
        e.edit(
            2,
            Edit::Add {
                photos: vec!["6".into(), "7".into(), "8".into()],
            },
        )
        .unwrap();
        let before = e.book().unwrap().clone();
        assert!(e.edit(1, Edit::Move { slot: 0, page: 2 }).is_err());
        assert_eq!(e.book(), Some(&before));
        let duplicate = Edit::AddPages {
            photos: vec!["9".into(), "9".into()],
        };
        assert!(e.edit(1, duplicate).is_err());
        assert_eq!(e.book(), Some(&before));
    }

    #[test]
    fn moving_a_joined_photo_updates_both_halves() {
        let mut e = editor();
        e.edit(3, Edit::Remove { slot: 0 }).unwrap();
        e.edit(2, Edit::Spread).unwrap();
        e.edit(
            3,
            Edit::Replace {
                slot: 0,
                photo: "7".into(),
            },
        )
        .unwrap();
        let swapped = e
            .edit(
                1,
                Edit::Swap {
                    slot: 0,
                    page: 3,
                    other: 0,
                },
            )
            .unwrap();
        assert_eq!(id(swapped.book, 2, 0), "2");
        assert_eq!(id(swapped.book, 3, 0), "2");
        assert!(e.edit(1, Edit::Move { slot: 0, page: 2 }).is_err());
        let moved = e.edit(3, Edit::Move { slot: 0, page: 4 }).unwrap();
        assert!(moved.book.pages[2..=3].iter().all(Page::blank));
        assert_eq!(id(moved.book, 4, 1), "2");
    }

    #[test]
    fn reopening_reconciles_only_the_source_and_start_over_uses_it() {
        let mut e = editor();
        e.edit(3, Edit::Remove { slot: 0 }).unwrap();
        let book = e.book().unwrap().clone();
        let saved = Draft {
            book: book.clone(),
            focus: 3,
        };
        let view = e
            .open_album(files([1, 2, 5, 6, 10]), Some(2), "New", &[6], Some(saved))
            .unwrap();
        assert_eq!(view.book, &book);
        assert_eq!(view.unused, ["6", "10"]);
        assert!(
            e.edit(
                2,
                Edit::Add {
                    photos: vec!["4".into()]
                }
            )
            .is_err()
        );
        let fresh = e.edit(3, Edit::StartOver).unwrap();
        assert_eq!(fresh.focus, 0);
        assert_eq!(fresh.book.title, "New");
        assert_eq!(id(fresh.book, 0, 0), "2");
        assert_eq!(fresh.unused, ["6"]);
        assert_eq!(e.history(false, 0).unwrap().book, &book);
    }
}
