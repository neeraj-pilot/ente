import "package:collection/collection.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/widgets.dart";
import "package:intl/intl.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/constants.dart";
import "package:photos/db/files_db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/local_date_time.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/services/memories/memory_sources.dart";
import "package:photos/src/rust/api/memories_api.dart" as rust;
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/editor.dart";
import "package:photos/ui/viewer/photobook/open_photobook.dart";
import "package:photos/ui/viewer/photobook/photobook_models.dart";

class CatalogPhotobook extends Photobook {
  CatalogPhotobook({
    required super.title,
    required super.subtitle,
    required EnteFile cover,
    required this.open,
  }) : super(
         cover: (_) => ThumbnailWidget(
           cover,
           rawThumbnail: true,
           thumbnailSize: thumbnailLargeSize,
           useRequestedThumbnailSizeForLocalCache: true,
           useCachedThumbnailAsPlaceholder: true,
         ),
       );

  final Future<void> Function(BuildContext) open;
}

Future<List<Photobook>> loadAlbumBooks(StringsLocalizations strings) async {
  final albums = await CollectionsService.instance
      .getCollectionForOnEnteSection();
  final photos = await FilesDB.instance.getPrintablePhotosByCollection({
    for (final album in albums)
      album.id: (
        coverID: album.hasCover ? album.pubMagicMetadata.coverID : null,
        ascending: album.pubMagicMetadata.asc ?? false,
      ),
  });
  return [
    for (final album in albums)
      if (photos[album.id] case (:final count, :final cover))
        CatalogPhotobook(
          title: album.displayName,
          subtitle: strings.photosCount(count: count),
          cover: cover,
          open: (context) async {
            final files = await FilesDB.instance.getAllFilesCollection(
              album.id,
            );
            if (!context.mounted) return;
            await openPhotobook(
              context,
              album,
              files,
              coverID: cover.uploadedFileID,
            );
          },
        ),
  ];
}

Future<List<Photobook>> loadYearBooks(StringsLocalizations strings) async {
  final userID = Configuration.instance.getUserID()!;
  final photos = await FilesDB.instance.getPrintablePhotosByYear(
    userID,
    excludedMemoryCollections(excludeScreenshots: true),
  );
  return [
    for (final MapEntry(key: year, value: summary) in photos.entries)
      CatalogPhotobook(
        title: year.toString(),
        subtitle: strings.photosCount(count: summary.count),
        cover: summary.cover,
        open: (context) async {
          final files = await FilesDB.instance.getPrintablePhotosForYear(
            userID,
            excludedMemoryCollections(excludeScreenshots: true),
            year,
          );
          if (!context.mounted) return;
          final month = DateFormat.LLLL(strings.localeName);
          await openPhotobookEditor(
            context,
            BookSource(
              title: year.toString(),
              year: (
                number: year,
                names: [
                  for (var m = 1; m <= 12; m++)
                    month.format(DateTime.utc(year, m)),
                ],
              ),
              draftKey: "year-$year",
              coverID: summary.cover.uploadedFileID,
            ),
            files,
          );
        },
      ),
  ];
}

extension TripPhotos on rust.TripBook {
  List<int> get photoIDs => [
    ...yours.inner,
    ...withYou.inner,
    ...mightBelong.inner,
  ];
}

Future<List<PhotobookTripYear>> loadTripBooks(
  StringsLocalizations strings,
) async {
  final trips = await rustMemoriesComputer.tripBooks;
  final covers = await getFilesAndMapForMemories(
    uploadedFileIDs: [for (final trip in trips) trip.coverId],
    excludeScreenshots: true,
  );
  return tripYears(trips, covers, strings);
}

List<PhotobookTripYear> tripYears(
  List<rust.TripBook> trips,
  Map<int, EnteFile> covers,
  StringsLocalizations strings,
) {
  final byYear = groupBy(
    trips.where((trip) => covers.containsKey(trip.coverId)),
    (trip) => trip.year,
  );
  return [
    for (final year in byYear.keys.sorted((a, b) => b.compareTo(a)))
      PhotobookTripYear(
        label: year.toString(),
        trips: [
          for (final trip in byYear[year]!)
            _tripBook(trip, covers[trip.coverId]!, strings),
        ],
      ),
  ];
}

Photobook _tripBook(
  rust.TripBook trip,
  EnteFile cover,
  StringsLocalizations strings,
) {
  final title = switch (trip.name) {
    rust.TripName_Place(:final field0) when field0.trim().isNotEmpty => field0,
    rust.TripName_Pair(:final first, :final second) => strings.tripLocationPair(
      firstLocation: first,
      secondLocation: second,
    ),
    _ => strings.layoutTrip,
  };
  return CatalogPhotobook(
    title: title,
    subtitle: _tripDates(trip, strings),
    cover: cover,
    open: (context) async {
      final ids = trip.photoIDs;
      final files = await getFilesAndMapForMemories(
        uploadedFileIDs: ids,
        excludeScreenshots: true,
      );
      if (!context.mounted) return;
      await openPhotobookEditor(
        context,
        BookSource(
          title: title,
          draftKey: trip.key,
          coverID: trip.coverId,
          trip: trip,
        ),
        [for (final id in ids) ?files[id]],
      );
    },
  );
}

String _tripDates(rust.TripBook trip, StringsLocalizations strings) {
  final start = wallClockDateTime(trip.firstLocalTime);
  final end = wallClockDateTime(trip.lastLocalTime);
  final monthYear = DateFormat.yMMM(strings.localeName);
  final sameYear = start.year == end.year;
  if (sameYear && start.month == end.month) return monthYear.format(start);
  return strings.photobookMonthRange(
    start: (sameYear ? DateFormat.MMM(strings.localeName) : monthYear).format(
      start,
    ),
    end: monthYear.format(end),
  );
}
