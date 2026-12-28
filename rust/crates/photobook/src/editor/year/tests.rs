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

fn open(files: &[YearPhoto<'_>], cover: i64) -> Editor {
    resume(files, cover, None)
}

fn resume(files: &[YearPhoto<'_>], cover: i64, draft: Option<Draft>) -> Editor {
    let names: Vec<_> = (1..=12).map(|n| format!("Month {n}")).collect();
    let mut editor = Editor::default();
    editor
        .open_year(
            YearSource {
                year: 2024,
                cover_id: Some(cover),
                month_names: &names,
                photos: files,
            },
            draft,
        )
        .unwrap();
    editor
}

fn year(counts: &[usize], days: &[usize]) -> Editor {
    let mut files = Vec::new();
    for (m, &count) in counts.iter().enumerate() {
        for i in 0..count {
            files.push(file(
                files.len() as i64 + 1,
                m as u8 + 1,
                (i % days[m]) as u8 + 1,
            ));
        }
    }
    open(&files, 1)
}

fn runs(book: &Book) -> Vec<(u8, usize)> {
    book.validate_months().unwrap();
    let mut starts = book
        .pages
        .iter()
        .enumerate()
        .filter_map(|(i, p)| p.month.map(|m| (m, i)))
        .peekable();
    let mut runs = Vec::new();
    while let Some((month, start)) = starts.next() {
        runs.push((
            month,
            starts.peek().map_or(book.end_months(), |&(_, i)| i) - start,
        ));
    }
    runs
}

fn ids(book: &Book, i: usize) -> Vec<i64> {
    book.pages[i]
        .slots
        .iter()
        .map(|s| book.photos[s.photo].id.parse().unwrap())
        .collect()
}

#[test]
fn sample_and_rig_allocate_whole_spreads() {
    let sample = year(
        &[84, 2, 66, 78, 104, 92, 400, 128, 62, 71, 36, 125],
        &[1; 12],
    );
    for (editor, total, lengths) in [
        (sample, 60, [4, 2, 4, 4, 6, 4, 8, 6, 4, 4, 4, 6]),
        (rig(), 42, [2, 2, 2, 2, 4, 4, 4, 4, 4, 4, 2, 4]),
    ] {
        let book = editor.book().unwrap();
        assert_eq!(book.pages.len(), total);
        assert_eq!(runs(book), (1..=12).zip(lengths).collect::<Vec<_>>());
        assert_eq!(ids(book, 0), [1]);
        assert_eq!(book.pages[0].top, "2024");
        assert!(book.pages[1].blank());
        assert!(book.pages[total - 1].blank());
        assert_eq!(book.placed().len(), book.photos.len());
        assert_eq!(
            book.photos.len(),
            book.pages.iter().map(|p| p.slots.len()).sum::<usize>()
        );
        for page in &book.pages {
            if let Some(month) = page.month {
                assert_eq!(page.layout, "1-padded");
                assert_eq!(page.top, format!("Month {month}"));
                assert_eq!(page.slots.len(), 1);
            }
        }
    }
}

fn rig() -> Editor {
    year(
        &[4, 4, 4, 4, 62, 6, 23, 23, 24, 6, 2, 6],
        &[2, 1, 2, 1, 8, 2, 4, 4, 3, 2, 1, 2],
    )
}

#[test]
fn only_classic_skips_the_blank_first_page_in_print_checks() {
    let mut book = rig().book().unwrap().clone();
    let missing = Default::default();
    assert!(book.print_check(&missing).empty.is_empty());
    book.pages[3] = Page::default();
    assert_eq!(book.print_check(&missing).empty, [3]);
    let mut album = crate::editor::test_book();
    album.pages[1] = Page::default();
    assert!(album.print_check(&missing).empty.contains(&1));
}

#[test]
fn thresholds_and_one_unused_per_quarter_reach_the_print_limit() {
    assert_eq!(page_count(5, 5), 2);
    assert_eq!(page_count(6, 6), 4);
    assert_eq!(page_count(12, 12), 6);
    assert_eq!(page_count(100, 1), 6);
    assert_eq!(page_count(240, 1), 8);
    let mut editor = year(&[20; 12], &[20; 12]);
    let book = editor.book().unwrap();
    assert_eq!(book.pages.len(), 100);
    assert_eq!(
        ids(book, 98)
            .iter()
            .map(|id| (id - 1) / 60)
            .collect::<Vec<_>>(),
        [0, 1, 2, 3]
    );
    assert_eq!(book.photos.len(), 1 + 12 * 18 + 4);
    assert!(editor.edit(3, Edit::InsertSpread).is_err());
    assert_eq!(
        editor.edit(4, Edit::RemoveSpread).unwrap().book.pages.len(),
        98
    );
    assert_eq!(
        editor.edit(2, Edit::InsertSpread).unwrap().book.pages.len(),
        100
    );
}

#[test]
fn short_year_grows_the_busiest_months_only_to_twenty_four_total() {
    let editor = year(&[16, 32, 13, 6], &[1; 4]);
    let book = editor.book().unwrap();
    assert_eq!(runs(book), [(1, 4), (2, 8), (3, 4), (4, 4)]);
    assert_eq!(book.pages.len(), 24);
    assert_eq!(book.end_months(), 22);
    let editor = year(&[70], &[1]);
    let book = editor.book().unwrap();
    assert_eq!(runs(book), [(1, 8)]);
    assert!(book.pages[10..22].iter().all(Page::blank));
    assert_eq!(ids(book, 22).len(), 1);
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
    let e = open(&files, 1);
    let book = e.book().unwrap();
    assert_eq!(book.pages[2].center, "Month 2");
    assert!(book.pages[3].blank());
    assert_eq!(ids(book, 4), [3]);
    assert_eq!(ids(book, 5), [5]);
    assert_eq!(e.snapshot(0).unwrap().unused, ["4", "2"]);
    files[2].favorite = false;
    let e = open(&files, 1);
    assert_eq!(ids(e.book().unwrap(), 4), [2]);
}

#[test]
fn ranking_uses_square_favorites_day_coverage_and_time_buckets() {
    let mut files = (1..=31).map(|id| file(id, 1, 1)).collect::<Vec<_>>();
    for f in &mut files[1..=10] {
        f.favorite = true;
    }
    files[8].file.width = Some(2000);
    files[7].file.width = Some(4000);
    files[7].file.height = Some(4000);
    for (i, f) in files[11..=18].iter_mut().enumerate() {
        f.day = i as u8 + 2;
    }
    let e = open(&files, 1);
    let book = e.book().unwrap();
    assert_eq!(ids(book, 2), [8]);
    let picks = (3..10).flat_map(|i| ids(book, i)).collect::<Vec<_>>();
    assert_eq!(picks, (2..=19).filter(|id| *id != 8).collect::<Vec<_>>());
    let e = year(&[100], &[1]);
    let book = e.book().unwrap();
    assert_eq!(ids(book, 2), [2]);
    assert!(ids(book, 9).last().unwrap() > &90);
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
    let e = open(&files, 1);
    let book = e.book().unwrap();
    assert_eq!(runs(book)[0], (1, 6));
    let ids = (2..8).flat_map(|i| ids(book, i)).collect::<Vec<_>>();
    assert_eq!(&ids[..3], &[2, 3, 4]);
    assert!(ids[3..].iter().all(|id| *id > 6));
    assert_eq!(ids.len(), 15);
}

#[test]
fn spread_edits_keep_months_pinned_and_recreate_a_missing_month_in_order() {
    let mut e = year(&[4, 2, 3], &[1; 3]);
    let original = e.book().unwrap().clone();
    for cmd in [
        Edit::Insert {
            after: true,
            count: 1,
        },
        Edit::Delete,
        Edit::MoveSpread { to: 6 },
    ] {
        assert!(e.edit(3, cmd).is_err());
    }
    for page in [0, 1, 8, 22, 23] {
        assert!(e.edit(page, Edit::InsertSpread).is_err());
        assert!(e.edit(page, Edit::RemoveSpread).is_err());
    }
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
    let mut e = year(&[40, 2], &[1; 2]);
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
    assert!(e.edit(2, Edit::InsertSpread).is_err());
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
    e.edit(10, caption("")).unwrap();
    let before = e.book().unwrap().clone();
    let book = e.edit(2, Edit::Regroup).unwrap().book;
    assert_eq!(runs(book), runs(&before));
    assert_eq!(book.placed(), before.placed());
    assert_eq!(book.pages[..3], before.pages[..3]);
    assert_eq!(book.pages[10].top, "");
    assert_eq!(book.pages[10].month, Some(2));
    assert_eq!(book.pages[22..], before.pages[22..]);
}

#[test]
fn invalid_months_and_panorama_over_an_opener_are_rejected_atomically() {
    let mut e = year(&[2, 1], &[1; 2]);
    let original = e.book().unwrap().clone();
    assert!(e.edit(2, Edit::Spread).is_err());
    assert_eq!(e.book().unwrap(), &original);
    for (at, month) in [
        (0, Some(1)),
        (2, None),
        (2, Some(0)),
        (3, Some(2)),
        (4, Some(1)),
        (4, Some(13)),
        (6, Some(4)),
        (22, Some(5)),
    ] {
        let mut book = original.clone();
        book.pages[at].month = month;
        assert!(book.validate().is_err());
    }
    e.edit(2, Edit::RemoveSpread).unwrap();
    let book = e.edit(2, Edit::RemoveSpread).unwrap().book;
    assert!(runs(book).is_empty());
    let book = e
        .edit(
            1,
            Edit::AddPages {
                photos: vec!["3".into()],
            },
        )
        .unwrap()
        .book;
    assert_eq!(runs(book), [(2, 2)]);
}

fn resize(change: MonthChange) -> Edit {
    Edit::ResizeMonth { change }
}

#[test]
fn grow_takes_one_unseen_day_in_order_and_history_restores_both_versions() {
    let mut files = vec![file(1, 3, 1), file(2, 3, 2), file(3, 4, 1)];
    let book = open(&files, 1).book().unwrap().clone();
    files.extend([
        file(4, 3, 2),
        file(6, 3, 23),
        file(5, 3, 23),
        file(7, 4, 23),
    ]);
    files[3].favorite = true;
    let mut e = resume(
        &files,
        1,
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
    let mut e = open(&files, 1);
    let favorite = ids(e.book().unwrap(), 8)[0];
    files[favorite as usize - 1].favorite = true;
    let rotate = || Edit::Rotate {
        slot: 0,
        aspect: None,
    };
    let before = e.edit(5, rotate()).unwrap().book.clone();
    let mut e = resume(
        &files,
        1,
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
    let after = reduced.book.clone();
    assert_eq!(e.history(false, 6).unwrap().book, &before);
    assert_eq!(e.history(true, 2).unwrap().book, &after);
    assert!(!e.edit(6, rotate()).unwrap().months[0].can_shrink);
    assert!(e.edit(2, resize(MonthChange::Shrink)).is_err());
    assert!(e.history(false, 6).unwrap().months[0].can_shrink);
    assert_eq!(
        runs(e.edit(2, resize(MonthChange::Shrink)).unwrap().book),
        [(1, 4)]
    );
}

#[test]
fn resize_limits_and_manual_inserts_cannot_change_the_book() {
    let mut e = year(&[1], &[1]);
    for op in [MonthChange::Shrink, MonthChange::Grow] {
        assert!(e.edit(2, resize(op)).is_err());
    }
    let added = e.edit(2, Edit::InsertSpread).unwrap();
    assert!(!added.months[0].can_shrink);
    assert!(e.edit(2, resize(MonthChange::Shrink)).is_err());
    let mut e = year(&[40], &[1]);
    assert!(e.edit(2, resize(MonthChange::Grow)).is_err());
    assert!(e.edit(10, resize(MonthChange::Shrink)).is_err());
    let mut e = year(&[25; 12], &[25; 12]);
    let book = e.book.as_mut().unwrap();
    book.year.as_mut().unwrap().padding = 2;
    assert_eq!(runs(book)[11], (12, 6));
    assert!(e.edit(90, resize(MonthChange::Grow)).is_err());
    assert_eq!(e.book().unwrap().pages.len(), 100);
}

#[test]
fn unmarked_classic_drafts_only_recover_unchanged_generated_spreads() {
    let files: Vec<_> = (1..=40).map(|id| file(id, 1, 1)).collect();
    let mut book = open(&files, 1).book().unwrap().clone();
    for page in &mut book.pages {
        page.automatic = None;
    }
    book.pages[5].bottom = "Keep this".into();
    let e = resume(&files, 1, Some(Draft { book, focus: 4 }));
    let pages = &e.book().unwrap().pages;
    assert_eq!(pages[4].automatic, Some(false));
    assert_eq!(pages[6].automatic, Some(true));
}
