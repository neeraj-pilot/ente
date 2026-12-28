import "dart:ui" show Locale;

import "package:ente_strings/ente_strings.dart";
import "package:flutter_rust_bridge/flutter_rust_bridge.dart" show Int64List;
import "package:flutter_test/flutter_test.dart";
import "package:intl/date_symbol_data_local.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/metadata/file_magic.dart";
import "package:photos/src/rust/api/memories_api.dart" as rust;
import "package:photos/ui/viewer/photobook/photobook_catalog.dart";

void main() {
  setUpAll(() => initializeDateFormatting());
  final strings = lookupStringsLocalizations(const Locale("en"));
  final covers = {
    for (final id in [1, 2, 3]) id: EnteFile()..uploadedFileID = id,
  };

  test("groups trips by year and keeps the newest first within each year", () {
    final years = tripYears(
      [
        _trip(1, "2026-11-02", name: const rust.TripName.place("Rome")),
        _trip(
          2,
          "2026-05-31",
          end: "2026-06-01",
          name: const rust.TripName.pair(first: "Paris", second: "Lyon"),
        ),
        _trip(3, "2025-12-30", end: "2026-01-01"),
      ],
      covers,
      strings,
    );
    expect(years.map((year) => year.label), ["2026", "2025"]);
    expect(years.first.trips.map((trip) => trip.title), [
      "Rome",
      "Paris & Lyon",
    ]);
    expect(years.first.trips.map((trip) => trip.subtitle), [
      "Nov 2026",
      "May–Jun 2026",
    ]);
    expect(years.last.trips.single.title, "Trip");
    expect(years.last.trips.single.subtitle, "Dec 2025–Jan 2026");
  });

  test("uses the locale and the captured month without a timezone shift", () {
    final years = tripYears(
      [_trip(1, "2026-05-31T23:55:00")],
      covers,
      lookupStringsLocalizations(const Locale("fr")),
    );
    expect(years.single.trips.single.subtitle, "mai 2026");
  });

  test("uses the Rust cover and keeps the photo groups in order", () {
    final trip = _trip(2, "2026-02-01", yours: [1, 2], withYou: [3]);
    expect(trip.photoIDs, [1, 2, 3, 99]);
    expect(tripYears([trip], {2: covers[2]!}, strings), hasLength(1));
    expect(tripYears([trip], {1: covers[1]!}, strings), isEmpty);
    final shared = _trip(3, "2026-02-01", yours: [], withYou: [3]);
    expect(shared.photoIDs, [3, 99]);
  });

  test("a camera can have only a make or only a model", () {
    String? label(String? make, String? model) =>
        (EnteFile()
              ..pubMagicMetadata = PubMagicMetadata(
                cameraMake: make,
                cameraModel: model,
              ))
            .cameraLabel;
    expect(label(" Fuji ", " X-T5 "), "Fuji X-T5");
    expect(label("Fuji", " "), "Fuji");
    expect(label(null, "X-T5"), "X-T5");
    expect(label(" ", null), isNull);
  });
}

rust.TripBook _trip(
  int id,
  String start, {
  String? end,
  rust.TripName? name,
  List<int>? yours,
  List<int> withYou = const [],
}) {
  DateTime wallClock(String time) =>
      DateTime.parse(time.contains("T") ? "${time}Z" : "${time}T00:00:00Z");
  final first = wallClock(start);
  return rust.TripBook(
    location: const rust.Coordinate(latitude: 48, longitude: 2),
    name: name,
    year: first.year,
    key: "trip_$id",
    firstLocalTime: first.microsecondsSinceEpoch,
    lastLocalTime: end == null
        ? first.microsecondsSinceEpoch
        : wallClock(end).microsecondsSinceEpoch,
    coverId: id,
    yours: Int64List.fromList(yours ?? [id]),
    withYou: Int64List.fromList(withYou),
    mightBelong: Int64List.fromList([99]),
  );
}
