use ente_photobook::{
    format::{MAX_PAGES, MIN_PAGES},
    layout::{Photo, capacity, imported_book, ordered_indices, selected_indices, spreads},
    variants::{VARIANTS, variant},
};

const HOUR_MS: i64 = 3_600_000;

const PHOTO: Photo = Photo {
    date_taken_ms: 0,
    file_id: None,
    width: 1200,
    height: 800,
};

fn photo_at(date_taken_ms: i64) -> Photo {
    Photo {
        date_taken_ms,
        ..PHOTO
    }
}

#[test]
fn equal_timestamps_keep_device_order_and_use_album_file_ids() {
    assert_eq!(ordered_indices(&[PHOTO; 3]), [0, 1, 2]);
    let photos = [7, 9, 5].map(|id| Photo {
        file_id: Some(id),
        ..PHOTO
    });
    assert_eq!(ordered_indices(&photos), [2, 0, 1]);
}

#[test]
fn empty_and_single_photo_imports() {
    assert!(imported_book(&[]).is_empty());
    assert!(spreads(0).is_empty());
    let pages = imported_book(&[PHOTO]);
    assert_eq!(pages.len(), MIN_PAGES);
    assert_eq!(pages[0].variant, Some("1-full"));
    assert!(pages[1..].iter().all(|page| page.frames().is_empty()));
}

#[test]
fn oversized_album_fits_within_page_capacity() {
    let photos: Vec<Photo> = (0..1000).map(|i| photo_at(i * 60_000)).collect();
    let selected = selected_indices(&photos);
    assert_eq!(selected.len(), capacity(MAX_PAGES));
    assert_eq!(selected.first(), Some(&0));
    assert!(selected.windows(2).all(|pair| pair[0] < pair[1]));
    let pages = imported_book(&photos);
    assert_eq!(pages.len(), MAX_PAGES);
    assert!(
        pages
            .iter()
            .all(|page| page.frames().len() == page.photo_indices.len())
    );
    let placed = pages.iter().flat_map(|page| &page.photo_indices);
    assert!(placed.eq(&selected));
}

#[test]
fn under_limit_keeps_every_photo_including_bursts() {
    let limit = capacity(MAX_PAGES);
    let photos: Vec<Photo> = (0..limit).map(|i| photo_at(i as i64 * 500)).collect();
    let expected: Vec<usize> = (0..limit).collect();
    assert_eq!(selected_indices(&photos), expected);
}

#[test]
fn burst_collapses_to_its_first_photo_when_over_the_limit() {
    let limit = capacity(MAX_PAGES);
    let burst_len = 50;
    let spaced_len = limit - 1;
    let mut photos: Vec<Photo> = (0..burst_len).map(|i| photo_at(i as i64 * 500)).collect();
    let after_burst = (burst_len - 1) as i64 * 500 + 2_000;
    for i in 0..spaced_len {
        photos.push(photo_at(after_burst + i as i64 * 10_000));
    }

    let selected = selected_indices(&photos);

    let mut expected = vec![0];
    expected.extend(burst_len..burst_len + spaced_len);
    assert_eq!(selected, expected);
}

#[test]
fn scans_in_two_timestamp_groups_fill_back_up_to_limit() {
    let limit = capacity(MAX_PAGES);
    let mut photos = vec![photo_at(HOUR_MS); 200];
    photos.resize(350, photo_at(0));

    let selected = selected_indices(&photos);

    assert_eq!(selected.len(), limit);
    let in_first = selected
        .iter()
        .filter(|&&i| photos[i].date_taken_ms == 0)
        .count();
    let in_second = selected
        .iter()
        .filter(|&&i| photos[i].date_taken_ms == HOUR_MS)
        .count();
    assert!(in_first > 0 && in_second > in_first);
    assert_eq!(in_first + in_second, limit);
    assert!(
        selected
            .windows(2)
            .all(|pair| photos[pair[0]].date_taken_ms <= photos[pair[1]].date_taken_ms)
    );
}

#[test]
fn quiet_stretch_with_one_photo_is_represented_next_to_a_busy_one() {
    let limit = capacity(MAX_PAGES);
    let mut photos = vec![photo_at(0)];
    for i in 0..limit + 100 {
        photos.push(photo_at(100 * HOUR_MS + i as i64 * 10_000));
    }

    let selected = selected_indices(&photos);

    assert_eq!(selected.len(), limit);
    assert_eq!(selected[0], 0);
}

#[test]
fn extra_picks_go_to_busier_slices() {
    let limit = capacity(MAX_PAGES);
    let mut photos: Vec<Photo> = (0..300).map(|i| photo_at(i * 10_000)).collect();
    photos.extend((0..100).map(|i| photo_at(111 * HOUR_MS + i * 10_000)));
    photos.push(photo_at((limit - 1) as i64 * HOUR_MS));
    photos.push(photo_at(limit as i64 * HOUR_MS));

    let selected = selected_indices(&photos);

    assert_eq!(selected.len(), limit);
    let in_first = selected.iter().filter(|&&i| i < 300).count();
    let in_middle = selected
        .iter()
        .filter(|&&i| (300..400).contains(&i))
        .count();
    let in_last = selected.iter().filter(|&&i| i >= 400).count();
    assert_eq!((in_first, in_middle, in_last), (167, 55, 1));
    assert!(selected.contains(&0));
    assert!(selected.contains(&300));
    assert!(selected.contains(&400));
}

#[test]
fn equal_averages_favor_the_earlier_slice() {
    let limit = capacity(MAX_PAGES);
    let mut photos: Vec<Photo> = (0..200).map(|i| photo_at(i * 10_000)).collect();
    let last_slice = (limit - 1) as i64 * HOUR_MS;
    photos.extend((0..199).map(|i| photo_at(last_slice + i * 10_000)));
    photos.push(photo_at(limit as i64 * HOUR_MS));

    let selected = selected_indices(&photos);

    assert_eq!(selected.len(), limit);
    let in_first = selected.iter().filter(|&&i| i < 200).count();
    let in_last = selected.iter().filter(|&&i| i >= 200).count();
    assert_eq!((in_first, in_last), (limit.div_ceil(2), limit / 2));
}

#[test]
fn selection_returns_indices_in_time_order() {
    let limit = capacity(MAX_PAGES);
    let count = limit + 100;
    let photos: Vec<Photo> = (0..count)
        .rev()
        .map(|i| photo_at(i as i64 * 10_000))
        .collect();

    let selected = selected_indices(&photos);

    assert_eq!(selected.len(), limit);
    assert!(
        selected
            .windows(2)
            .all(|pair| photos[pair[0]].date_taken_ms < photos[pair[1]].date_taken_ms)
    );
}

#[test]
fn identical_timestamps_do_not_panic() {
    let photos = vec![PHOTO; 1000];
    let selected = selected_indices(&photos);
    assert_eq!(selected.len(), capacity(MAX_PAGES));
    assert_eq!(selected.first(), Some(&0));
    assert!(selected.windows(2).all(|pair| pair[0] < pair[1]));
}

#[test]
fn variants_stay_on_the_page_and_mirror_both_ways() {
    for layout in VARIANTS.iter() {
        for frame in &layout.frames {
            assert!(frame.x >= 0.0 && frame.y >= 0.0);
            assert!(frame.width > 0.0 && frame.height > 0.0);
            assert!(frame.x + frame.width <= 100.0 && frame.y + frame.height <= 100.0);
        }
        if let Some(key) = layout.mirror {
            assert_eq!(variant(key).and_then(|v| v.mirror), Some(layout.key));
        }
    }
}
