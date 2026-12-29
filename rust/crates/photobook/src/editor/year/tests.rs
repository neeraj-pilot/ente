use super::*;
use crate::editor::Edit;

fn file(id: i64, month: u8, day: u8) -> YearPhoto<'static> {
    YearPhoto {
        file: AlbumFile {
            id,
            name: "photo.jpg",
            created_at_micros: id * 3_000_000,
            width: Some(3000),
            height: Some(2000),
            ..Default::default()
        },
        month,
        day,
        favorite: false,
    }
}

fn open(files: &[YearPhoto<'_>]) -> Editor {
    resume(files, None)
}

fn resume(files: &[YearPhoto<'_>], draft: Option<Draft>) -> Editor {
    let names: Vec<_> = (1..=12).map(|n| format!("Month {n}")).collect();
    let mut editor = Editor::default();
    editor
        .open_year(
            YearSource {
                year: 2024,
                cover_id: Some(1),
                month_names: &names,
                photos: files,
            },
            draft,
        )
        .unwrap();
    editor
}

fn year(counts: &[usize], days: usize) -> Editor {
    let mut files = Vec::new();
    for (m, &count) in counts.iter().enumerate() {
        for i in 0..count {
            files.push(file(
                files.len() as i64 + 1,
                m as u8 + 1,
                (i % days) as u8 + 1,
            ));
        }
    }
    open(&files)
}

fn runs(book: &Book) -> Vec<(u8, usize)> {
    book.validate_months().unwrap();
    book.chapters()
        .map(|(month, pages)| (month, pages.len()))
        .collect()
}

fn ids(book: &Book, i: usize) -> Vec<i64> {
    book.pages[i]
        .slots
        .iter()
        .map(|s| book.photos[s.photo].id.parse().unwrap())
        .collect()
}

#[test]
fn only_classic_skips_the_blank_first_page_in_print_checks() {
    let mut book = year(&[20; 12], 20).book().unwrap().clone();
    let missing = Default::default();
    assert!(book.print_check(&missing).empty.is_empty());
    book.pages[3] = Page::default();
    assert_eq!(book.print_check(&missing).empty, [3]);
    let mut album = crate::editor::test_book();
    album.pages[1] = Page::default();
    assert!(album.print_check(&missing).empty.contains(&1));
}

#[test]
fn full_year_reserves_one_unused_photo_per_quarter() {
    let editor = year(&[20; 12], 20);
    let book = editor.book().unwrap();
    assert_eq!(book.pages.len(), 100);
    assert_eq!(
        ids(book, 98)
            .iter()
            .map(|id| (id - 1) / 60)
            .collect::<Vec<_>>(),
        [0, 1, 2, 3]
    );
}

#[test]
fn cover_only_month_is_text_and_bursts_choose_favorites_then_lowest_id() {
    let mut files = vec![
        file(1, 2, 1),
        file(4, 7, 1),
        file(3, 7, 1),
        file(2, 7, 1),
        file(5, 7, 2),
    ];
    files[1].file.created_at_micros = 6_000_000;
    files[2].file.created_at_micros = 6_001_000;
    files[2].favorite = true;
    files[4].file.created_at_micros = 6_000_000;
    let e = open(&files);
    let book = e.book().unwrap();
    assert_eq!(book.pages[2].center, "Month 2");
    assert!(book.pages[3].blank());
    assert_eq!(ids(book, 4), [3]);
    assert_eq!(ids(book, 5), [5]);
    assert_eq!(e.snapshot(0).unwrap().unused, ["4", "2"]);
    files[2].favorite = false;
    let e = open(&files);
    assert_eq!(ids(e.book().unwrap(), 4), [2]);
}

#[test]
fn no_fourth_from_one_day_while_another_day_needs_its_first() {
    let mut files: Vec<_> = (1..=20).map(|id| file(id, 1, 1)).collect();
    for f in &mut files[1..=5] {
        f.favorite = true;
    }
    for (i, f) in files[6..].iter_mut().enumerate() {
        f.day = i as u8 + 2;
    }
    files.extend((21..=31).map(|id| file(id, (id - 19) as u8, 1)));
    let e = open(&files);
    let book = e.book().unwrap();
    assert_eq!(runs(book)[0], (1, 6));
    let ids = (2..8).flat_map(|i| ids(book, i)).collect::<Vec<_>>();
    assert_eq!(&ids[..3], &[2, 3, 4]);
    assert!(ids[3..].iter().all(|id| *id > 6));
    assert_eq!(ids.len(), 15);
}

#[test]
fn spread_edits_keep_months_pinned_and_recreate_a_missing_month_in_order() {
    let mut e = year(&[4, 2, 3], 1);
    let original = e.book().unwrap().clone();
    let book = e.edit(5, Edit::InsertSpread).unwrap().book;
    assert_eq!(runs(book), [(1, 2), (2, 4), (3, 2)]);
    assert!(e.edit(4, Edit::RemoveSpread).is_err());
    assert_eq!(e.edit(7, Edit::RemoveSpread).unwrap().book, &original);
    let removed = e.edit(5, Edit::RemoveSpread).unwrap();
    assert_eq!(runs(removed.book), [(1, 2), (3, 2)]);
    assert_eq!(removed.unused, ["5", "6"]);
    assert_eq!(removed.book.pages.len(), 24);
    assert_eq!(e.history(false, 4).unwrap().book, &original);
    assert_eq!(runs(e.history(true, 4).unwrap().book), [(1, 2), (3, 2)]);
    e.edit(2, Edit::Remove { slot: 0 }).unwrap();
    let added = e
        .edit(
            0,
            Edit::AddPages {
                photos: vec!["6".into(), "2".into(), "5".into()],
            },
        )
        .unwrap();
    assert_eq!(runs(added.book), [(1, 4), (2, 2), (3, 2)]);
    assert_eq!(added.book.pages[6].top, "Month 2");
    assert_eq!(ids(added.book, 6), [5]);
    assert_eq!(ids(added.book, 7), [6]);
    assert_eq!(e.edit(6, Edit::StartOver).unwrap().book, &original);
}

#[test]
fn opener_edits_and_rebuild_preserve_identity_dedication_and_placed_photos() {
    let mut e = year(&[40, 2], 1);
    let caption = |text: &str| Edit::Captions {
        top: text.into(),
        bottom: String::new(),
        center: text.into(),
    };
    e.edit(1, caption("For you")).unwrap();
    e.edit(
        2,
        Edit::Captions {
            top: "Skiing".into(),
            bottom: "January 1".into(),
            center: String::new(),
        },
    )
    .unwrap();
    e.edit(2, Edit::InsertSpread).unwrap();
    let book = e.edit(2, Edit::Remove { slot: 0 }).unwrap().book;
    assert_eq!(book.pages[2].center, "Skiing");
    let book = e
        .edit(
            2,
            Edit::Add {
                photos: vec!["2".into()],
            },
        )
        .unwrap()
        .book;
    assert_eq!(book.pages[2].top, "Skiing");
    assert_eq!(book.pages[2].layout, "1-padded");
    e.edit(
        2,
        Edit::Replace {
            slot: 0,
            photo: "41".into(),
        },
    )
    .unwrap();
    e.edit(3, Edit::Remove { slot: 0 }).unwrap();
    e.edit(12, caption("")).unwrap();
    let before = e.book().unwrap().clone();
    let book = e.edit(2, Edit::Regroup).unwrap().book;
    assert_eq!(runs(book), runs(&before));
    assert_eq!(book.placed(), before.placed());
    assert_eq!(book.pages[..3], before.pages[..3]);
    assert_eq!(book.pages[12].top, "");
    assert_eq!(book.pages[12].month, Some(2));
    assert_eq!(book.pages[24..], before.pages[24..]);
}

fn resize(change: MonthChange) -> Edit {
    Edit::ResizeMonth { change }
}

#[test]
fn a_month_can_grow_past_eight_pages_until_the_book_is_full() {
    let mut e = year(&[30; 12], 20);
    e.edit(10, resize(MonthChange::Shrink)).unwrap();
    let grown = e.edit(2, resize(MonthChange::Grow)).unwrap();
    assert_eq!(runs(grown.book)[0], (1, 10));
    assert_eq!(grown.book.pages.len(), 100);
    let result = e.edit(2, resize(MonthChange::Grow));
    assert_eq!(result.err(), Some(Error::Limit));
}

#[test]
fn grow_takes_one_unseen_day_in_order_and_history_restores_both_versions() {
    let mut files = vec![file(1, 3, 1), file(2, 3, 2), file(3, 4, 1)];
    let book = open(&files).book().unwrap().clone();
    files.extend([
        file(4, 3, 2),
        file(6, 3, 23),
        file(5, 3, 23),
        file(7, 4, 23),
    ]);
    files[3].favorite = true;
    let mut e = resume(
        &files,
        Some(Draft {
            book: book.clone(),
            focus: 2,
        }),
    );
    let grown = e.edit(3, resize(MonthChange::Grow)).unwrap();
    assert_eq!(grown.focus, 4);
    assert_eq!(runs(grown.book), [(3, 4), (4, 2)]);
    assert_eq!(&grown.book.pages[6..], &book.pages[4..]);
    assert_eq!(ids(grown.book, 4), [5]);
    assert_eq!(ids(grown.book, 5), [6]);
    assert_eq!(grown.months[0].days, [Some((2, 2)), Some((23, 23))]);
    assert_eq!(grown.months[0].unused, 1);
    assert_eq!(grown.months[0].total, 5);
    assert!(grown.months[0].can_shrink);
    let after = grown.book.clone();
    assert_eq!(e.history(false, 4).unwrap().book, &book);
    assert_eq!(e.history(true, 2).unwrap().book, &after);
    let again = e.edit(2, resize(MonthChange::Grow)).unwrap();
    assert_eq!(again.focus, 4);
    assert_eq!(ids(again.book, 4), [4]);
    assert_eq!(runs(again.book), [(3, 6), (4, 2)]);
    assert!(e.edit(2, resize(MonthChange::Grow)).is_err());
}

#[test]
fn shrink_protects_both_sides_of_edits_and_prefers_to_keep_favorites_after_reopen() {
    let mut files: Vec<_> = (1..=40).map(|id| file(id, 1, 1)).collect();
    let mut e = open(&files);
    let favorite = ids(e.book().unwrap(), 8)[0];
    files[favorite as usize - 1].favorite = true;
    let rotate = || Edit::Rotate {
        slot: 0,
        aspect: None,
    };
    let before = e.edit(5, rotate()).unwrap().book.clone();
    let mut e = resume(
        &files,
        Some(Draft {
            book: before.clone(),
            focus: 4,
        }),
    );
    let reduced = e.edit(2, resize(MonthChange::Shrink)).unwrap();
    assert_eq!(runs(reduced.book), [(1, 6)]);
    assert_eq!(&reduced.book.pages[..6], &before.pages[..6]);
    assert_eq!(&reduced.book.pages[6..8], &before.pages[8..10]);
    assert_eq!(reduced.book.pages.len(), 24);
    assert!(!e.edit(6, rotate()).unwrap().months[0].can_shrink);
    assert!(e.edit(2, resize(MonthChange::Shrink)).is_err());
    assert!(e.history(false, 6).unwrap().months[0].can_shrink);
    assert_eq!(
        runs(e.edit(2, resize(MonthChange::Shrink)).unwrap().book),
        [(1, 4)]
    );
}

#[test]
fn unmarked_classic_drafts_only_recover_unchanged_generated_spreads() {
    let files: Vec<_> = (1..=40).map(|id| file(id, 1, 1)).collect();
    let mut book = open(&files).book().unwrap().clone();
    for page in &mut book.pages {
        page.automatic = None;
    }
    book.pages[5].bottom = "Keep this".into();
    let e = resume(&files, Some(Draft { book, focus: 4 }));
    let pages = &e.book().unwrap().pages;
    assert_eq!(pages[4].automatic, Some(false));
    assert_eq!(pages[6].automatic, Some(true));
}
