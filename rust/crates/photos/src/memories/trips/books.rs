use std::cmp::Reverse;
use std::collections::{HashMap, HashSet};

use super::{Trip, TripAnalysis};
use crate::memories::calendar::LocalDate;
use crate::memories::output::{TripBook, TripName};
use crate::memories::photo::{Photo, sort_chronologically};
use crate::memories::places::Places;

const KNOWN_CAMERA_MIN_DAYS: usize = 10;

pub(in crate::memories) fn trip_books(
    analysis: &TripAnalysis<'_>,
    photos: &[Photo],
    cameras: &HashMap<i64, String>,
    places: &Places,
) -> Vec<TripBook> {
    let mut days_by_camera: HashMap<&str, HashSet<LocalDate>> = HashMap::new();
    let mut unlocated = vec![Vec::new(); analysis.trips.len()];
    for photo in photos.iter().filter(|p| !p.is_video) {
        if !photo.shared
            && let Some(name) = camera(cameras, photo.id)
        {
            days_by_camera.entry(name).or_default().insert(photo.date);
        }
        if photo.location.is_none()
            && let Some(index) = trip_containing(&analysis.trips, photo.creation_time)
        {
            unlocated[index].push(photo);
        }
    }
    let library_cameras = days_by_camera
        .into_iter()
        .filter_map(|(name, days)| (days.len() >= KNOWN_CAMERA_MIN_DAYS).then_some(name))
        .collect();
    analysis
        .trips
        .iter()
        .zip(unlocated)
        .rev()
        .filter_map(|(trip, extra)| build_book(trip, &extra, &library_cameras, cameras, places))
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
    let located: Vec<_> = trip
        .members
        .iter()
        .copied()
        .filter(|member| !member.photo.is_video)
        .collect();
    let (mut with_you, mut yours): (Vec<_>, Vec<_>) =
        located.iter().map(|m| m.photo).partition(|p| p.shared);
    let trip_cameras: HashSet<_> = yours.iter().filter_map(|p| camera(cameras, p.id)).collect();
    let mut might_belong = Vec::new();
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
    let name = cameras.get(&file_id)?.trim();
    (!name.is_empty()).then_some(name)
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

    use crate::memories::tests::{file, period};
    use crate::memories::trips::v3::tests::{
        AMSTERDAM_HOME, Atlas, NOW, PARIS, ROME, library, shared, stay, trip_name,
    };
    use crate::memories::{MemoryFile, TripBook, compute_trip_books};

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
    fn a_trip_camera_only_admits_unlocated_photos_from_the_owner() {
        let mut files = library(vec![paris_trip()], &AMSTERDAM_HOME);
        files.push(file(5000, "2024-05-10T14:00:00"));
        files.extend(shared(vec![file(5001, "2024-05-10T15:00:00")]));
        files.push(file(5002, "2024-05-10T16:00:00"));
        let result = books(files, &[(&[1000, 5000, 5001], "Phone")]);
        assert!(result[0].yours.contains(&5000));
        assert_eq!(result[0].might_belong, [5001, 5002]);
    }

    #[test]
    fn a_library_camera_needs_ten_distinct_days_of_own_photos() {
        let mut files = library(vec![paris_trip()], &AMSTERDAM_HOME);
        for day in 1..=9 {
            files.push(file(6000 + day, &format!("2024-01-{day:02}T12:00:00")));
        }
        files.push(file(6010, "2024-01-09T15:00:00"));
        files.extend(shared(vec![file(6011, "2024-01-10T15:00:00")]));
        files.push(file(6012, "2024-05-10T15:00:00"));
        let ids: Vec<_> = (6001..=6012).collect();
        let cameras = [(ids.as_slice(), "Camera")];
        let known = books(files.clone(), &cameras);
        assert!(known[0].yours.contains(&6012));
        files.retain(|f| f.id != 6001);
        assert_eq!(books(files, &cameras)[0].might_belong, [6012]);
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
