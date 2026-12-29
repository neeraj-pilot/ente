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
fn bursts_collapse_only_above_capacity() {
    let limit = capacity(MAX_PAGES);
    let mut photos: Vec<_> = (0..limit).map(|i| photo_at(i as i64 * 10_000)).collect();
    photos[1] = photo_at(500);
    assert_eq!(selected_indices(&photos), (0..limit).collect::<Vec<_>>());
    photos.push(photo_at(limit as i64 * 10_000));
    assert!(
        selected_indices(&photos)
            .into_iter()
            .eq([0].into_iter().chain(2..=limit))
    );
}

#[test]
fn scans_in_two_timestamp_groups_fill_back_up_to_limit() {
    let mut photos = vec![photo_at(HOUR_MS); 200];
    photos.resize(350, photo_at(0));
    let selected = selected_indices(&photos);
    assert_eq!(selected.len(), capacity(MAX_PAGES));
    assert!(selected.iter().any(|&i| i >= 200));
    assert!(selected.iter().any(|&i| i < 200));
    assert!(selected.is_sorted_by_key(|&i| photos[i].date_taken_ms));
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
    let first = selected.partition_point(|&i| i < 300);
    assert_eq!(first, 167);
    assert_eq!(selected[first], 300);
    assert_eq!(selected.last(), Some(&400));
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
