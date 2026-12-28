import "dart:io";
import "dart:ui" show Locale;

import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/core/configuration.dart";
import "package:photos/db/files_db.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/metadata/common_keys.dart";
import "package:photos/service_locator.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/ui/viewer/photobook/photobook_catalog.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final files = FilesDB.instance;

  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp("photobook-years-");
    const paths = MethodChannel("plugins.flutter.io/path_provider");
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => root.path);
    addTearDown(() async {
      await (await files.sqliteAsyncDB).close();
      messenger.setMockMethodCallHandler(paths, null);
      await root.delete(recursive: true);
    });
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({Configuration.userIDKey: 7});
    final prefs = await SharedPreferences.getInstance();
    ServiceLocator.instance.localSettings = LocalSettings(prefs);
    await Configuration.instance.init(prefs);
  });

  setUp(files.clearTable);

  Future<void> insert(List<List<Object?>> rows) async {
    final db = await files.sqliteAsyncDB;
    await db.executeBatch("""
      INSERT INTO files (uploaded_file_id, collection_id, owner_id, file_type,
        title, device_folder, mmd_visibility, pub_mmd_encoded_json,
        local_datetime, creation_time, modification_time)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
    """, rows);
  }

  test(
    "years use local capture dates, require ten uploads and open in date order",
    () async {
      await insert([
        for (var id = 10; id >= 2; id--) _photo(id, 2026, day: id <= 5 ? 1 : 2),
        _photo(1, 2026, type: FileType.livePhoto),
        _photo(1, 2026, album: 2),
        for (var id = 11; id <= 21; id++) _photo(id, 2025),
        for (var id = 22; id <= 30; id++) _photo(id, 2024),
      ]);
      final years = await loadYearBooks(
        lookupStringsLocalizations(const Locale("en")),
      );
      expect(years.map((book) => book.title), ["2026", "2025"]);
      expect(years.map((book) => book.subtitle), ["10 photos", "11 photos"]);
      final summaries = await files.getPrintablePhotosByYear(7, {});
      expect(summaries[2026]!.cover.uploadedFileID, 6);
      expect(summaries[2025]!.cover.uploadedFileID, 16);
      final opened = await files.getPrintablePhotosForYear(7, {}, 2026);
      expect(
        opened.map((photo) => photo.uploadedFileID),
        List.generate(10, (i) => i + 1),
      );
    },
  );

  test(
    "year cover uses the full year in capture order, breaking ties by upload ID",
    () async {
      await insert([
        _photo(11, 2026),
        for (var id = 10; id >= 6; id--) _photo(id, 2026, day: 2, minute: 0),
        for (var id = 1; id <= 5; id++) _photo(id, 2026, day: 3),
        _photo(1, 2026, album: 2, day: 3),
        _photo(12, 2026, day: 3, owner: 8),
      ]);
      final summary = (await files.getPrintablePhotosByYear(7, {}))[2026]!;
      expect(summary.count, 11);
      expect(summary.cover.uploadedFileID, 10);
    },
  );

  test("album covers follow the Albums tab before filtering videos", () async {
    await insert([
      for (var album = 1; album <= 6; album++) ...[
        _photo(1, 2026, album: album),
        _photo(2, 2026, album: album, type: FileType.livePhoto),
        _photo(3, 2026, album: album, minute: 8),
        _photo(4, 2026, album: album, minute: 8),
        _photo(
          5,
          2026,
          album: album,
          type: FileType.video,
          minute: album == 5 ? 9 : 5,
        ),
      ],
      _photo(-1, 2026, minute: 10),
      _photo(6, 2026, album: 7, type: FileType.video),
      _photo(7, 2026, album: 8),
    ]);
    final db = await files.sqliteAsyncDB;
    await db.execute(
      "UPDATE files SET modification_time = 1 WHERE uploaded_file_id = 4",
    );
    final albums = await files.getPrintablePhotosByCollection({
      1: (coverID: null, ascending: false),
      2: (coverID: null, ascending: true),
      3: (coverID: 2, ascending: false),
      4: (coverID: 5, ascending: false),
      5: (coverID: null, ascending: false),
      6: (coverID: 7, ascending: false),
      7: (coverID: null, ascending: false),
    });
    expect(albums.length, 6);
    expect(albums.values.map((album) => album.count), everyElement(4));
    for (final id in [1, 2, 6]) {
      final cover = await files.getCollectionFileFirstOrLast(id, id == 2);
      expect(albums[id]!.cover.uploadedFileID, cover!.uploadedFileID);
    }
    expect(albums[1]!.cover.uploadedFileID, 4);
    expect(albums[3]!.cover.uploadedFileID, 2);
    expect(albums[4]!.cover.uploadedFileID, 1);
    expect(albums[5]!.cover.uploadedFileID, 1);
  });

  test(
    "the cover, count and selection exclude the same non-printable and private files",
    () async {
      await insert([
        _photo(-1, 2026),
        _photo(1, 2026, owner: 8),
        _photo(2, 2026, type: FileType.video),
        _photo(3, 2026, visibility: archiveVisibility),
        _photo(4, 2026, visibility: hiddenVisibility),
        _photo(5, 2026, title: "Screen Shot 1.png"),
        _photo(6, 2026, folder: "Screenshots"),
        _photo(7, 2026, metadata: '{"editedName":"SCREENSHOT.png"}'),
        _photo(8, 2026, album: 2),
        _photo(8, 2026),
        _photo(9, 2026, album: 3),
        for (var id = 10; id < 20; id++) _photo(id, 2026),
      ]);
      const excluded = {2, 3};
      final summary = (await files.getPrintablePhotosByYear(
        7,
        excluded,
      ))[2026]!;
      expect(summary.count, 10);
      expect(summary.cover.uploadedFileID, 15);
      final opened = await files.getPrintablePhotosForYear(7, excluded, 2026);
      expect(
        opened.map((photo) => photo.uploadedFileID),
        List.generate(10, (i) => i + 10),
      );
    },
  );
}

List<Object?> _photo(
  int id,
  int year, {
  int album = 1,
  int day = 1,
  int? minute,
  int owner = 7,
  FileType type = FileType.image,
  String title = "photo.jpg",
  String? folder,
  int visibility = visibleVisibility,
  String metadata = "{}",
}) {
  final local = DateTime.utc(
    year,
    1,
    day,
    0,
    minute ?? id.abs() - 1,
  ).microsecondsSinceEpoch;
  return [
    id,
    album,
    owner,
    getInt(type),
    title,
    folder,
    visibility,
    metadata,
    local,
    local - Duration.microsecondsPerHour,
  ];
}
