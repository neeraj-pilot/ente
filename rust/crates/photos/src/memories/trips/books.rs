use std::cmp::Reverse;
use std::collections::{HashMap, HashSet};

use super::{Trip, TripAnalysis};
use crate::memories::calendar::LocalDate;
use crate::memories::output::{TripBook, TripName};
use crate::memories::photo::{Photo, sort_chronologically};
use crate::memories::places::Places;

const KNOWN_CAMERA_MIN_DAYS: usize = 10;

pub(in crate::memories) fn trip_books<'p>(
    analysis: &TripAnalysis<'p>,
    photos: &'p [Photo],
    cameras: &HashMap<i64, String>,
    places: &Places,
) -> Vec<TripBook> {
    let library_cameras = library_cameras(photos, cameras);
    let mut unlocated: Vec<Vec<&'p Photo>> = vec![Vec::new(); analysis.trips.len()];
    for photo in photos {
        if photo.is_video || photo.location.is_some() {
            continue;
        }
        if let Some(index) = trip_containing(&analysis.trips, photo.creation_time) {
            unlocated[index].push(photo);
        }
    }
    analysis
        .trips
        .iter()
        .zip(unlocated)
        .rev()
        .filter_map(|(trip, extra)| build_book(trip, &extra, &library_cameras, cameras, places))
        .collect()
}

fn library_cameras<'a>(photos: &[Photo], cameras: &'a HashMap<i64, String>) -> HashSet<&'a str> {
    let mut days_by_camera: HashMap<&'a str, HashSet<LocalDate>> = HashMap::new();
    for photo in photos {
        if photo.shared || photo.is_video {
            continue;
        }
        if let Some(name) = camera(cameras, photo.id) {
            days_by_camera.entry(name).or_default().insert(photo.date);
        }
    }
    days_by_camera
        .into_iter()
        .filter_map(|(name, days)| (days.len() >= KNOWN_CAMERA_MIN_DAYS).then_some(name))
        .collect()
}

fn trip_containing(trips: &[Trip<'_>], time: i64) -> Option<usize> {
    let index = trips
        .partition_point(|trip| trip.first.creation_time <= time)
        .checked_sub(1)?;
    (time <= trips[index].last.creation_time).then_some(index)
}

fn build_book<'p>(
    trip: &Trip<'p>,
    unlocated: &[&'p Photo],
    library_cameras: &HashSet<&str>,
    cameras: &HashMap<i64, String>,
    places: &Places,
) -> Option<TripBook> {
    let mut yours: Vec<&'p Photo> = Vec::new();
    let mut with_you: Vec<&'p Photo> = Vec::new();
    let mut might_belong: Vec<&'p Photo> = Vec::new();
    let mut trip_cameras: HashSet<&str> = HashSet::new();

    let located: Vec<_> = trip
        .members
        .iter()
        .copied()
        .filter(|member| !member.photo.is_video)
        .collect();
    for member in &located {
        let photo = member.photo;
        if photo.shared {
            with_you.push(photo);
        } else {
            yours.push(photo);
            if let Some(name) = camera(cameras, photo.id) {
                trip_cameras.insert(name);
            }
        }
    }

    for &photo in unlocated {
        let is_known_camera = camera(cameras, photo.id)
            .is_some_and(|name| library_cameras.contains(name) || trip_cameras.contains(name));
        if !photo.shared && is_known_camera {
            yours.push(photo);
        } else {
            might_belong.push(photo);
        }
    }

    for group in [&mut yours, &mut with_you, &mut might_belong] {
        sort_chronologically(group);
    }
    let cover_id = cover_id(&yours).or_else(|| cover_id(&with_you))?;

    Some(TripBook {
        location: trip.location,
        name: places
            .majority_city(&located)
            .map(TripName::Place)
            .or_else(|| trip.name.clone()),
        year: trip.year(),
        key: trip.key.clone(),
        first_local_time: trip.first.local_time,
        last_local_time: trip.last.local_time,
        cover_id,
        yours: ids(yours),
        with_you: ids(with_you),
        might_belong: ids(might_belong),
    })
}

fn camera(cameras: &HashMap<i64, String>, file_id: i64) -> Option<&str> {
    cameras
        .get(&file_id)
        .map(String::as_str)
        .map(str::trim)
        .filter(|name| !name.is_empty())
}

fn cover_id(photos: &[&Photo]) -> Option<i64> {
    let mut counts = HashMap::<LocalDate, usize>::new();
    for photo in photos {
        *counts.entry(photo.date).or_default() += 1;
    }
    let (day, count) = counts
        .into_iter()
        .max_by_key(|&(day, count)| (count, Reverse(day)))?;
    photos
        .iter()
        .filter(|photo| photo.date == day)
        .nth(count / 2)
        .map(|photo| photo.id)
}

fn ids(photos: Vec<&Photo>) -> Vec<i64> {
    photos.into_iter().map(|photo| photo.id).collect()
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use crate::memories::tests::{file, located_file, micros, period};
    use crate::memories::trips::v3::tests::{
        AMSTERDAM_HOME, Atlas, NOW, PARIS, ROME, library, shared, stay, trip_name,
    };
    use crate::memories::{MemoryFile, TripBook, compute_trip_books};

    const PHONE: &str = "Apple iPhone 15";
    const DSLR: &str = "Fujifilm X-T5";

    fn books(files: Vec<MemoryFile>, cameras: &[(&[i64], &str)]) -> Vec<TripBook> {
        let cameras: HashMap<i64, String> = cameras
            .iter()
            .flat_map(|&(ids, name)| ids.iter().map(move |&id| (id, name.to_owned())))
            .collect();
        compute_trip_books(&files, &cameras, period(NOW), Some(&Atlas))
    }

    fn paris_trip() -> Vec<MemoryFile> {
        stay(1000, "2024-05-10T10:00:00", 12, 180, PARIS)
    }

    #[test]
    fn cover_uses_the_middle_of_the_busiest_day_and_prefers_own_photos() {
        let mut trip = paris_trip();
        trip.extend(shared(stay(2000, "2024-05-10T11:00:00", 8, 30, PARIS)));
        let result = books(library(vec![trip], &AMSTERDAM_HOME), &[]);

        assert_eq!(result[0].cover_id, 1008);
    }

    #[test]
    fn cover_uses_shared_photos_when_there_are_no_own_photos() {
        let result = books(shared(library(vec![paris_trip()], &AMSTERDAM_HOME)), &[]);

        assert!(result[0].yours.is_empty());
        assert_eq!(result[0].cover_id, 1008);
    }

    #[test]
    fn own_photo_without_location_from_a_trip_camera_is_yours() {
        let mut files = library(vec![paris_trip()], &AMSTERDAM_HOME);
        files.push(file(5000, "2024-05-10T15:00:00"));

        let result = books(files, &[(&[1000, 5000], PHONE)]);

        assert_eq!(result.len(), 1);
        let book = &result[0];
        assert_eq!(book.name, Some(trip_name("Paris")));
        assert_eq!(book.year, 2024);
        assert_eq!(book.first_local_time, micros("2024-05-10T10:00:00"));
        assert_eq!(book.last_local_time, micros("2024-05-11T19:00:00"));
        assert_eq!(book.yours.len(), 13);
        assert!(book.yours.contains(&5000));
        assert!(book.with_you.is_empty());
        assert!(book.might_belong.is_empty());
    }

    #[test]
    fn own_photo_without_location_and_no_or_unknown_camera_might_belong() {
        let mut files = library(vec![paris_trip()], &AMSTERDAM_HOME);
        files.extend([
            file(5000, "2024-05-10T15:00:00"),
            file(5001, "2024-05-10T16:00:00"),
            file(5002, "2024-05-10T17:00:00"),
        ]);

        let result = books(
            files,
            &[
                (&[1000], PHONE),
                (&[5001], "Other Camera"),
                (&[5002], "   "),
            ],
        );

        let book = &result[0];
        assert_eq!(book.yours.len(), 12);
        assert!(book.with_you.is_empty());
        assert_eq!(book.might_belong, [5000, 5001, 5002]);
    }

    #[test]
    fn shared_photo_without_location_might_belong_even_with_a_known_camera() {
        let mut files = library(vec![paris_trip()], &AMSTERDAM_HOME);
        files.extend(shared(vec![file(5000, "2024-05-10T15:00:00")]));

        let result = books(files, &[(&[1000, 5000], PHONE)]);

        let book = &result[0];
        assert_eq!(book.yours.len(), 12);
        assert!(book.with_you.is_empty());
        assert_eq!(book.might_belong, [5000]);
    }

    #[test]
    fn unlocated_photos_outside_the_trip_span_are_in_no_group() {
        let mut files = library(vec![paris_trip()], &AMSTERDAM_HOME);
        files.extend([
            file(5000, "2024-05-10T09:59:59"),
            file(5001, "2024-05-11T19:00:01"),
            file(5002, "2024-05-10T10:00:00"),
            file(5003, "2024-05-11T19:00:00"),
        ]);

        let result = books(files, &[(&[1000, 5000, 5001, 5002, 5003], PHONE)]);

        let book = &result[0];
        assert!(!book.yours.contains(&5000));
        assert!(!book.yours.contains(&5001));
        assert!(book.yours.contains(&5002));
        assert!(book.yours.contains(&5003));
        assert!(book.might_belong.is_empty());
    }

    #[test]
    fn camera_known_only_from_ten_days_elsewhere_in_the_library_counts() {
        let mut files = library(vec![paris_trip()], &AMSTERDAM_HOME);
        let dslr_ids: Vec<i64> = (6000..6010).collect();
        for (index, &id) in dslr_ids.iter().enumerate() {
            files.push(file(id, &format!("2024-01-{:02}T12:00:00", index + 1)));
        }
        let mut nine_day_ids: Vec<i64> = (7000..7008).collect();
        for (index, &id) in nine_day_ids.iter().enumerate() {
            files.push(file(id, &format!("2024-02-{:02}T12:00:00", index + 1)));
        }
        for extra in 0..5 {
            let id = 7010 + extra;
            nine_day_ids.push(id);
            files.push(file(id, &format!("2024-02-08T13:{extra:02}:00")));
        }
        let shared_ids: Vec<i64> = (8000..8010).collect();
        let shared_files = shared_ids
            .iter()
            .enumerate()
            .map(|(index, &id)| file(id, &format!("2024-03-{:02}T12:00:00", index + 1)))
            .collect();
        files.extend(shared(shared_files));
        files.extend([
            file(5000, "2024-05-10T15:00:00"),
            file(5001, "2024-05-10T16:00:00"),
            file(5002, "2024-05-10T17:00:00"),
        ]);
        let mut dslr_all = dslr_ids;
        dslr_all.push(5000);
        let mut nine_day_all = nine_day_ids;
        nine_day_all.push(5001);
        let mut shared_all = shared_ids;
        shared_all.push(5002);

        let result = books(
            files,
            &[
                (&dslr_all, DSLR),
                (&nine_day_all, "Nine Days Camera"),
                (&shared_all, "Friend Camera"),
            ],
        );

        let book = &result[0];
        assert!(book.yours.contains(&5000));
        assert_eq!(book.yours.len(), 13);
        assert_eq!(book.might_belong, [5001, 5002]);
    }

    #[test]
    fn videos_are_in_no_group() {
        let mut trip = paris_trip();
        trip.extend([
            MemoryFile {
                is_video: true,
                ..located_file(1050, micros("2024-05-10T14:00:00"), PARIS)
            },
            MemoryFile {
                shared: true,
                is_video: true,
                ..located_file(1051, micros("2024-05-10T14:30:00"), PARIS)
            },
        ]);
        let mut files = library(vec![trip], &AMSTERDAM_HOME);
        files.extend([
            MemoryFile {
                is_video: true,
                ..file(5000, "2024-05-10T15:00:00")
            },
            MemoryFile {
                shared: true,
                is_video: true,
                ..file(5001, "2024-05-10T15:30:00")
            },
        ]);

        let result = books(files, &[(&[1000, 1050, 5000], PHONE)]);

        let book = &result[0];
        assert_eq!(book.yours.len(), 12);
        assert!(book.with_you.is_empty());
        assert!(book.might_belong.is_empty());
        for video in [1050, 1051, 5000, 5001] {
            assert!(!book.yours.contains(&video));
            assert!(!book.with_you.contains(&video));
            assert!(!book.might_belong.contains(&video));
        }
    }

    #[test]
    fn shared_located_member_is_with_you() {
        let mut trip = paris_trip();
        trip.extend(shared(vec![
            located_file(1500, micros("2024-05-10T14:00:00"), PARIS),
            located_file(1501, micros("2024-05-10T14:30:00"), ROME),
        ]));
        let files = library(vec![trip], &AMSTERDAM_HOME);

        let result = books(files, &[]);

        let book = &result[0];
        assert_eq!(book.yours.len(), 12);
        assert_eq!(book.with_you, [1500]);
        assert!(book.might_belong.is_empty());
    }

    #[test]
    fn bases_are_not_books_and_trips_come_newest_first() {
        let paris = paris_trip();
        let rome = stay(2000, "2024-10-10T10:00:00", 12, 180, ROME);
        let mut files = library(vec![paris, rome], &AMSTERDAM_HOME);
        files.push(file(5000, "2024-10-10T15:00:00"));

        let result = books(files, &[(&[1000, 5000], PHONE)]);

        let names: Vec<Option<_>> = result.iter().map(|book| book.name.clone()).collect();
        assert_eq!(names, [Some(trip_name("Rome")), Some(trip_name("Paris"))]);
        assert_eq!(result[0].might_belong, [5000]);
        assert!(!result[0].yours.contains(&5000));
    }

    #[test]
    fn every_group_is_ordered_by_time_then_id() {
        let mut trip = paris_trip();
        trip.extend(shared(vec![
            located_file(1503, micros("2024-05-10T14:00:00"), PARIS),
            located_file(1502, micros("2024-05-10T12:00:00"), PARIS),
            located_file(1501, micros("2024-05-10T12:00:00"), PARIS),
        ]));
        let mut files = library(vec![trip], &AMSTERDAM_HOME);
        files.extend([
            file(5020, "2024-05-10T11:00:00"),
            file(5010, "2024-05-10T11:00:00"),
            file(6003, "2024-05-10T14:00:00"),
            file(6002, "2024-05-10T12:00:00"),
            file(6001, "2024-05-10T12:00:00"),
        ]);
        files.reverse();

        let result = books(files, &[(&[1000, 5010, 5020], PHONE)]);

        let book = &result[0];
        assert_eq!(&book.yours[..4], [1000, 5010, 5020, 1001]);
        assert_eq!(book.cover_id, 1001);
        assert_eq!(book.with_you, [1501, 1502, 1503]);
        assert_eq!(book.might_belong, [6001, 6002, 6003]);
    }

    #[test]
    fn trip_with_only_videos_is_not_a_book() {
        let trip: Vec<MemoryFile> = paris_trip()
            .into_iter()
            .map(|file| MemoryFile {
                is_video: true,
                ..file
            })
            .collect();
        let mut files = library(vec![trip], &AMSTERDAM_HOME);
        files.push(file(5000, "2024-05-10T15:00:00"));

        assert!(books(files, &[]).is_empty());
    }

    #[test]
    fn unlocated_photo_on_a_shared_boundary_goes_to_the_later_trip() {
        let paris = stay(1000, "2024-05-01T12:00:00", 20, 24 * 60, PARIS);
        let rome = stay(2000, "2024-05-20T12:00:00", 20, 24 * 60, ROME);
        let mut files = library(vec![paris, rome], &AMSTERDAM_HOME);
        files.push(file(5000, "2024-05-20T12:00:00"));

        let result = books(files, &[]);

        assert_eq!(result.len(), 2);
        let (rome, paris) = (&result[0], &result[1]);
        assert_eq!(rome.name, Some(trip_name("Rome")));
        assert_eq!(paris.name, Some(trip_name("Paris")));
        assert_eq!(paris.last_local_time, rome.first_local_time);
        assert_eq!(rome.might_belong, [5000]);
        assert!(paris.might_belong.is_empty());
    }
}
