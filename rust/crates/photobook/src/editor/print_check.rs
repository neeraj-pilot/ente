use super::{Book, HashSet, Image, Slot, variant};
use crate::format::SIZE_MM;
use serde::Serialize;

#[derive(Default, Serialize)]
pub struct PrintCheck {
    pub empty: Vec<usize>,
    pub soft: Vec<(usize, usize)>,
    pub missing: Vec<(usize, usize)>,
}

impl Book {
    pub(super) fn print_check(&self, missing: &HashSet<&str>) -> PrintCheck {
        let mut check = PrintCheck::default();
        for (i, page) in self.pages.iter().enumerate() {
            if page.spread && !page.source {
                continue;
            }
            if i > 0
                && (i != 1 || self.year.is_none())
                && i < self.pages.len() - 1
                && page.slots.is_empty()
                && page.center.trim().is_empty()
            {
                check.empty.push(i);
            }
            let Some(layout) = variant(&page.layout) else {
                continue;
            };
            for (j, (slot, frame)) in page.slots.iter().zip(&layout.frames).enumerate() {
                let photo = &self.photos[slot.photo];
                let width = if page.spread { 200.0 } else { frame.width };
                if missing.contains(photo.id.as_str()) {
                    check.missing.push((i, j));
                } else if below_print_resolution(photo, slot, width, frame.height) {
                    check.soft.push((i, j));
                }
            }
        }
        check
    }
}

fn below_print_resolution(photo: &Image, slot: &Slot, width: f64, height: f64) -> bool {
    if photo.width == 0 || photo.height == 0 {
        return false;
    }
    let (w, h) = if slot.rotation.is_multiple_of(180) {
        (photo.width, photo.height)
    } else {
        (photo.height, photo.width)
    };
    let pixels = 150.0 * SIZE_MM / 25.4 * f64::from(slot.crop.zoom) / 100.0;
    f64::from(w) < width * pixels || f64::from(h) < height * pixels
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::editor::{Page, test_book};

    #[test]
    fn check_includes_crop_and_rotation_at_print_size() {
        let mut book = test_book();
        let photo = &mut book.photos[0];
        let slot = &mut book.pages[0].slots[0];
        photo.width = 1241;
        photo.height = 621;
        assert!(!below_print_resolution(photo, slot, 100., 50.));
        photo.width = 1240;
        assert!(below_print_resolution(photo, slot, 100., 50.));
        slot.rotation = 90;
        assert!(!below_print_resolution(photo, slot, 50., 90.));
        slot.crop.zoom = 2.;
        assert!(below_print_resolution(photo, slot, 50., 90.));
        photo.height = 0;
        assert!(!below_print_resolution(photo, slot, 50., 90.));
    }

    #[test]
    fn checks_panorama_once_at_double_width_and_excludes_covers_and_text_pages() {
        let mut book = test_book();
        book.pages[1] = Page {
            center: "Introduction".into(),
            ..Page::default()
        };
        book.photos[1].width = 2000;
        book.photos[1].height = 1500;
        book.pages[2] = Page {
            layout: "1-full".into(),
            slots: vec![Slot::new(1)],
            spread: true,
            ..Page::default()
        };
        book.pages[3] = book.pages[2].clone();
        book.pages[3].source = true;
        let check = book.print_check(&HashSet::new());
        assert!(check.soft.contains(&(3, 0)));
        assert!(!check.soft.contains(&(2, 0)));
        assert!(!check.empty.contains(&1));
        assert!(check.empty.contains(&10));
        assert!(!check.empty.contains(&23));
        let check = book.print_check(&HashSet::from([book.photos[1].id.as_str()]));
        assert_eq!(check.missing, [(3, 0)]);
        assert!(!check.soft.contains(&(3, 0)));
    }
}
