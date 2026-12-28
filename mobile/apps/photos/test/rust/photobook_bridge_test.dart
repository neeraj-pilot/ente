import "dart:io";

import "package:flutter/services.dart";
import "package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/core/configuration.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/src/rust/api/memories_api.dart" as rust;
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/book_order.dart";
import "package:photos/ui/viewer/photobook/photobook_catalog.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final library = Platform.environment["ENTE_PHOTOS_FRB_LIBRARY"] ?? "";
  test(
    "a detected trip opens, saves and restores without an album",
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));
      final root = await Directory.systemTemp.createTemp("photobook-");
      const paths = MethodChannel("plugins.flutter.io/path_provider");
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(paths, (_) async => root.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(paths, null);
        await root.delete(recursive: true);
      });
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({Configuration.userIDKey: 7});
      await Configuration.instance.init(await SharedPreferences.getInstance());

      const home = rust.Coordinate(latitude: 52.37, longitude: 4.90);
      const away = rust.Coordinate(latitude: 48.86, longitude: 2.35);
      final start = DateTime.utc(2026, 5, 10);
      rust.MemoryFile photo(
        int id,
        DateTime time,
        rust.Coordinate? location, {
        bool shared = false,
      }) => rust.MemoryFile(
        id: id,
        creationTime: time.microsecondsSinceEpoch,
        localTime: time.microsecondsSinceEpoch,
        location: location,
        shared: shared,
        isVideo: false,
      );
      final photos = [
        for (var day = -360; day <= 150; day += 3)
          if (day.abs() > 3)
            photo(1000 + day, start.add(Duration(days: day)), home),
        for (var i = 0; i < 12; i++)
          photo(i + 1, start.add(Duration(hours: i * 3)), away),
        photo(13, start.add(const Duration(hours: 1)), null),
        photo(14, start.add(const Duration(hours: 2)), away, shared: true),
        photo(15, start.add(const Duration(hours: 4)), null),
      ];
      final trips = await rust.computeTripBooks(
        files: photos,
        cameras: {1: "Phone", 13: "Phone"},
        period: rust.Period(
          now: DateTime.utc(2026, 10, 29).microsecondsSinceEpoch,
          utcOffsetSeconds: 0,
        ),
      );
      final trip = trips.single;
      expect(trip.coverId, 4);
      expect(trip.mightBelong.inner, [15]);
      expect(trip.withYou.inner, [14]);
      final files = {
        for (final photo in photos)
          photo.id: EnteFile()
            ..uploadedFileID = photo.id
            ..title = "photo.jpg"
            ..fileType = FileType.image
            ..creationTime = photo.creationTime,
      };
      AlbumDeck open() => AlbumDeck(
        BookSource(
          title: "Paris",
          draftKey: trip.key,
          coverID: trip.coverId,
          trip: trip,
        ),
        {for (final id in trip.photoIDs) id: files[id]!},
      );
      final deck = open();
      addTearDown(deck.dispose);
      final book = await deck.open();
      deck.doc = book;
      final settings = LocalSettings(await SharedPreferences.getInstance());
      await settings.setPhotobookCountry("DE");
      final order = BookOrder(deck, settings);
      addTearDown(order.dispose);
      expect(order.amount, "€99");
      order.country = "US";
      expect(order.amount, r"$99");
      order.country = "CA";
      expect(order.amount, r"US$99");
      expect(order.empty.first, 14);
      expect(order.missing, isEmpty);
      expect(book.title, "Paris");
      expect(book.unused, [15]);
      expect(book.photos.map((p) => p["id"]), [
        "4",
        "1",
        "13",
        "14",
        "2",
        "3",
        for (var id = 5; id <= 12; id++) "$id",
      ]);
      await deck.edit(0, {"op": "title", "title": "May in Paris"});
      final changed = AlbumDeck(deck.source, {...deck.files}..remove(1));
      addTearDown(changed.dispose);
      changed.doc = await changed.open();
      final updated = BookOrder(changed, settings);
      addTearDown(updated.dispose);
      expect(updated.missing, [(page: 1, slot: 0)]);
      final reopened = open();
      addTearDown(reopened.dispose);
      final saved = await reopened.open();
      expect(saved.title, "May in Paris");
      expect(saved.titleField, "top");
      expect(saved.pages.first["top"], saved.title);
      final rebuilt = await reopened.edit(1, {"op": "regroup"});
      expect(rebuilt.pages, saved.pages);
      expect(rebuilt.photoId(rebuilt.slots(0).single), trip.coverId);
      reopened.doc = rebuilt;
      const crop = {"zoom": 2, "x": .25, "y": -.125};
      await reopened.edit(1, {"op": "crop", "slot": 0, "crop": crop});
      final rotated = await reopened.edit(1, {"op": "rotate", "slot": 0});
      expect(rotated.slots(1).single["rotation"], 90);
      expect(rotated.slots(1).single["crop"], {"zoom": 2, "x": .125, "y": .25});
      final undone = await reopened.history(1, redo: false);
      expect(undone.slots(1).single["crop"], crop);
      final replaced = await reopened.edit(1, {
        "op": "replace",
        "slot": 0,
        "photo": "15",
      });
      expect(replaced.unused, [1]);
      expect(replaced.placed[15], 1);
      final swapped = await reopened.edit(1, {
        "op": "replace",
        "slot": 0,
        "photo": "13",
      });
      expect(swapped.focus, 1);
      expect(swapped.placed[13], 1);
      expect(swapped.placed[15], 2);
      final restored = open();
      addTearDown(restored.dispose);
      final draft = await restored.open();
      expect(draft.focus, 1);
      expect(draft.placed[15], 2);
      final moved = await reopened.edit(2, {
        "op": "move",
        "slot": 0,
        "page": 3,
      });
      expect(moved.placed[15], 3);
      expect(moved.slots(2), isEmpty);
      final added = await reopened.edit(2, {
        "op": "add",
        "photos": ["1"],
      });
      expect(added.unused, isEmpty);
      final taken = await reopened.edit(3, {"op": "remove", "slot": 1});
      expect(taken.unused, [15]);
      final expanded = await reopened.edit(3, {
        "op": "addPages",
        "photos": ["15"],
      });
      expect(expanded.placed[15], 4);
      expect(expanded.pages.length, 26);
      final reordered = await reopened.edit(4, {"op": "moveSpread", "to": 6});
      expect(reordered.placed[15], 6);
      final blank = await reopened.edit(5, {"op": "insertSpread"});
      expect(blank.placed[15], 8);
      expect(blank.pages.length, 28);
      final smaller = await reopened.edit(9, {"op": "removeSpread"});
      expect(smaller.unused, [15]);
      expect(smaller.pages.length, 26);
      final custom = await reopened.edit(0, {
        "op": "captions",
        "top": "Left Bank",
        "bottom": "",
        "center": "",
      });
      expect(custom.titleField, isNull);
      final renamed = await reopened.edit(0, {
        "op": "title",
        "title": "Paris 2026",
      });
      expect(renamed.title, "Paris 2026");
      expect(renamed.pages.first["top"], "Left Bank");
      final reset = await reopened.edit(1, {"op": "startOver"});
      expect(reset.pages, book.pages);
      expect(reset.unused, [15]);
      expect(
        await Configuration.instance.photobookDrafts.read(7, trip.key),
        isNull,
      );
      final last = open();
      addTearDown(last.dispose);
      expect((await last.open()).pages, book.pages);
    },
    skip: library.isEmpty
        ? "Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust"
        : false,
  );
}
