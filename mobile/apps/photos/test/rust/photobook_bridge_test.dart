import "dart:io";

import "package:flutter/services.dart";
import "package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/core/configuration.dart";
import "package:photos/db/files_db.dart";
import "package:photos/models/api/collection/user.dart";
import "package:photos/models/collection/collection.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/services/favorites_service.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/src/rust/api/memories_api.dart" as rust;
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/book_order.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";
import "package:photos/ui/viewer/photobook/photobook_catalog.dart";
import "package:photos/ui/viewer/photobook/print_session.dart";
import "package:photos/ui/viewer/photobook/tray_photos.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final library = Platform.environment["ENTE_PHOTOS_FRB_LIBRARY"] ?? "";
  final skip = library.isEmpty
      ? "Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust"
      : false;
  setUpAll(() async {
    if (library.isEmpty) return;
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
    final prefs = await SharedPreferences.getInstance();
    ServiceLocator.instance.localSettings = LocalSettings(prefs);
    await Configuration.instance.init(prefs);
  });

  test("a detected trip opens, saves and restores without an album", () async {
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
    expect(book.months, isEmpty);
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
    expect(replacementRows(changed.doc, changed.files, 1).day, isEmpty);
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
    final alternatives = replacementRows(undone, reopened.files, 1);
    expect(alternatives.day, [15]);
    final replaced = await reopened.edit(1, {
      "op": "replace",
      "slot": 0,
      "photo": alternatives.day.single.toString(),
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
    final moved = await reopened.edit(2, {"op": "move", "slot": 0, "page": 3});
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
  }, skip: skip);

  test("PDF cleanup distinguishes stale, active and unrelated files", () async {
    final temp = Directory(Configuration.instance.getTempDirectory());
    final stale = await temp.createTemp("book-");
    await File("${stale.path}/photobook.pdf").writeAsString("partial");
    final other = await temp.createTemp("other-");
    final unrelated = await File("${other.path}/photobook.pdf").create();
    final keep = await File(
      "${temp.path}/book-other/keep.pdf",
    ).create(recursive: true);
    final deck = AlbumDeck(
      const BookSource(title: "Print", draftKey: "print", coverID: 1),
      {
        1: EnteFile()
          ..uploadedFileID = 1
          ..title = "cover.jpg"
          ..fileType = FileType.image,
      },
    );
    addTearDown(deck.dispose);
    deck.doc = await deck.open();
    deck.files.clear();
    final session = PrintSession(deck);
    await expectLater(
      session.generate((_) {}),
      throwsA(isA<MissingOriginal>()),
    );
    expect(session.hasPdf, isTrue);
    await PrintSession.clearStalePdfs();
    expect(await stale.exists(), isFalse);
    expect(await unrelated.exists(), isTrue);
    expect(await keep.exists(), isTrue);
    expect(session.hasPdf, isTrue);
    await session.close();
    expect(session.hasPdf, isFalse);
  }, skip: skip);

  test(
    "Classic uses local New Year boundaries and cached favorites, and migrates only on start over",
    () async {
      final favorites = FavoritesService.instance;
      CollectionsService.instance.collectionIDToCollections[42] = Collection(
        42,
        User(id: 7, email: "owner@example.com"),
        "key",
        "nonce",
        "Favorites",
        null,
        null,
        CollectionType.favorites,
        CollectionAttributes(),
        const [],
        const [],
        1,
      );
      final db = await FilesDB.instance.sqliteAsyncDB;
      addTearDown(() async {
        favorites.dispose();
        await db.close();
      });
      await db.execute("""
      INSERT INTO files (uploaded_file_id, collection_id, owner_id, file_type,
        title, creation_time, modification_time)
      VALUES (2, 42, 7, 0, 'photo.jpg', 0, 0)
    """);
      final warming = favorites.initFav();
      EnteFile photo(int id, DateTime local, int offset) => EnteFile()
        ..uploadedFileID = id
        ..ownerID = 7
        ..collectionID = 1
        ..title = "photo.jpg"
        ..fileType = FileType.image
        ..localDateTime = local.microsecondsSinceEpoch
        ..creationTime = local
            .subtract(Duration(hours: offset))
            .microsecondsSinceEpoch;
      final files = {
        1: photo(1, DateTime.utc(2024, 1, 1, 0, 1), 5),
        2: photo(2, DateTime.utc(2024, 1, 1, 0, 2), 5),
        3: photo(3, DateTime.utc(2024, 7, 1), 0),
        4: photo(4, DateTime.utc(2024, 12, 31, 23, 59), -5),
      };
      const legacy = BookSource(
        title: "2024",
        draftKey: "year-2024",
        coverID: 3,
      );
      final classic = BookSource(
        title: legacy.title,
        draftKey: legacy.draftKey,
        coverID: 3,
        year: (
          number: 2024,
          names: [
            "Januar",
            "Februar",
            "März",
            "April",
            "Mai",
            "Juni",
            "Juli",
            "August",
            "September",
            "Oktober",
            "November",
            "Dezember",
          ],
        ),
      );
      AlbumDeck open(BookSource source) {
        final deck = AlbumDeck(source, files);
        addTearDown(deck.dispose);
        return deck;
      }

      final deck = open(classic);
      final fresh = deck.doc = await deck.open();
      await warming;
      expect(favorites.hasFavorites(), isTrue);
      expect(fresh.monthPages, {1: 2, 7: 2, 12: 2});
      final order = BookOrder(deck, localSettings);
      addTearDown(order.dispose);
      expect(order.empty, isNot(contains(1)));
      expect(order.empty, containsAll([for (var i = 8; i < 22; i++) i]));
      expect(fresh.ids(0), [3]);
      expect(fresh.ids(2), [2]);
      expect(fresh.ids(3), [1]);
      expect(fresh.pages[2]["top"], "Januar");
      expect(fresh.pages[4]["center"], "Juli");
      expect(fresh.ids(6), [4]);
      expect(fresh.pages[6]["top"], "Dezember");
      expect(fresh.canSpread(6), isFalse);
      expect(fresh.canInsert(1), isFalse);
      expect(fresh.canInsert(8), isFalse);
      expect(fresh.canInsert(3), isTrue);
      expect(fresh.canRemove(3), isTrue);
      expect(fresh.room(4), 1);
      expect(fresh.room(6), 0);
      expect(fresh.layoutsFor(2), isEmpty);
      final old = open(legacy);
      await old.open();
      final saved = await old.edit(1, {
        "op": "captions",
        "top": "Legacy",
        "bottom": "",
        "center": "Legacy",
      });
      final current = open(classic);
      final resumed = await current.open();
      expect(resumed.book, saved.book);
      expect(resumed.focus, 1);
      expect(resumed.classic, isFalse);
      expect(resumed.months, isEmpty);
      final reset = await current.edit(1, {"op": "startOver"});
      expect(reset.book, fresh.book);
      expect((await current.history(0, redo: false)).book, saved.book);
      await current.history(1, redo: true);
      final cleared = await current.edit(2, {
        "op": "captions",
        "top": "",
        "center": "",
        "bottom": "",
      });
      expect(cleared.layoutsFor(2).map((v) => v["key"]), contains("1-padded"));
      await current.edit(2, {"op": "layout", "key": "1-moderate"});
      final titled = await current.edit(2, {
        "op": "captions",
        "top": "Winter",
        "center": "",
        "bottom": "",
      });
      expect(titled.pages[2]["layout"], "1-padded");
      final removed = await current.edit(2, {"op": "removeSpread"});
      expect(removed.monthPages, {7: 2, 12: 2});
      expect(removed.pageLimits({1: 5}), (fullMonth: null, bookFull: false));
      expect(removed.pageLimits({1: 30}).fullMonth, 1);
      final added = await current.edit(0, {
        "op": "addPages",
        "photos": ["1", "2"],
      });
      expect(added.monthPages, fresh.monthPages);
      expect(added.pages[2]["top"], "Januar");
      expect(added.ids(2), [2]);
      final inserted = await current.edit(2, {"op": "insertSpread"});
      expect(inserted.canRemove(2), isFalse);
      expect(inserted.canRemove(5), isTrue);
      files[5] = photo(5, DateTime.utc(2024, 1, 23, 0, 1), 5);
      files[6] = photo(6, DateTime.utc(2024, 1, 23, 0, 2), 5);
      final reopened = open(classic);
      final savedInsert = await reopened.open();
      expect(savedInsert.book, inserted.book);
      expect(savedInsert.months.first.canShrink, isFalse);
      expect(savedInsert.months.first.unused, 2);
      final grown = await reopened.edit(2, {
        "op": "resizeMonth",
        "change": "grow",
      });
      expect(grown.monthPages[1], 6);
      expect(grown.monthAt(grown.focus)!.name, "Januar");
      expect(grown.months.first.days[1], (23, 23));
      expect(grown.ids(grown.focus), [5]);
      expect(grown.ids(grown.focus + 1), [6]);
      expect(grown.months.first.canShrink, isTrue);
      expect(grown.months.first.unused, 0);
      expect(
        (await reopened.history(grown.focus, redo: false)).book,
        inserted.book,
      );
      expect((await reopened.history(2, redo: true)).book, grown.book);
      final smaller = await reopened.edit(2, {
        "op": "resizeMonth",
        "change": "shrink",
      });
      expect(smaller.pages, inserted.pages);
      expect(smaller.months.first.canShrink, isFalse);
      expect(smaller.months.first.unused, 2);
      files[7] = photo(7, DateTime.utc(2024, 2, 1, 0, 1), 5);
      files[8] = photo(8, DateTime.utc(2024, 1, 1, 0, 2, 4), 5);
      files[9] = photo(9, DateTime.utc(2024, 1, 1, 23, 0), 5);
      final tray = open(classic);
      final before = await tray.open();
      final rows = replacementRows(before, files, 2);
      expect(rows.nearby, [8]);
      expect(rows.day, [9]);
      final replaced = await tray.edit(2, {
        "op": "replace",
        "slot": 0,
        "photo": rows.nearby.single.toString(),
      });
      expect(replaced.focus, 2);
      expect(replaced.ids(2), [8]);
      final calendar = TrayMonths(replaced.unused, files);
      expect(calendar.counts, {1: 4, 2: 1});
      expect(calendar.destinations([7, 5]), {1: 1, 2: 1});
      final expanded = await tray.edit(2, {
        "op": "addPages",
        "photos": ["7", "5"],
      });
      expect(expanded.monthPages, {1: 6, 2: 2, 7: 2, 12: 2});
      expect(expanded.monthAt(expanded.placed[7]!)!.number, 2);
      expect(expanded.monthAt(expanded.placed[5]!)!.number, 1);
      expect((await open(classic).open()).book, expanded.book);
    },
    skip: skip,
  );
}
