import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:path_provider_platform_interface/path_provider_platform_interface.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/db/device_files_db.dart";
import "package:photos/db/files_db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:tuple/tuple.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final files = FilesDB.instance;
  late Directory directory;
  late PathProviderPlatform previousPathProvider;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp("files_db_hash_");
    previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _PathProvider(directory.path);
  });

  tearDownAll(() async {
    await (await files.sqliteAsyncDB).close();
    PathProviderPlatform.instance = previousPathProvider;
    await directory.delete(recursive: true);
  });

  test("matches owned hashes and treats shared hashes as data", () async {
    await files.clearTable();
    await files.insertMultiple([
      _storedFile(uploadedFileID: 1, ownerID: 7, hash: "owned-hash"),
      _storedFile(uploadedFileID: 2, ownerID: 8, hash: "other-owner-hash"),
      _storedFile(uploadedFileID: 3, ownerID: 8, hash: "owned-hash"),
      _storedFile(uploadedFileID: 4, ownerID: 7, hash: "image-hash:video-hash"),
      _storedFile(uploadedFileID: 5, ownerID: 7, hash: "quote'only"),
    ]);

    final ordinary = await files
        .getUserOwnedFilesWithSameHashForGivenListOfFiles([
          _sharedFile("owned-hash"),
          _sharedFile("other-owner-hash"),
          _sharedFile("image-hash:video-hash"),
        ], 7);
    expect(
      ordinary.keys,
      unorderedEquals(["owned-hash", "image-hash:video-hash"]),
    );
    expect(ordinary["owned-hash"]?.uploadedFileID, 1);
    expect(ordinary["owned-hash"]?.ownerID, 7);
    expect(ordinary["image-hash:video-hash"]?.uploadedFileID, 4);

    final quoted = await files.getUserOwnedFilesWithSameHashForGivenListOfFiles(
      [_sharedFile("quote'only")],
      7,
    );
    expect(quoted.keys, ["quote'only"]);
    expect(quoted["quote'only"]?.uploadedFileID, 5);
  });

  test("merges results across hash lookup batches", () async {
    await files.clearTable();
    const count = 1001;
    final hashes = List.generate(count, (index) => "hash-$index");
    await files.insertMultiple([
      for (var index = 0; index < count; index++)
        _storedFile(uploadedFileID: index + 1, ownerID: 7, hash: hashes[index]),
    ]);

    final matches = await files
        .getUserOwnedFilesWithSameHashForGivenListOfFiles(
          hashes.map(_sharedFile).toList(),
          7,
        );

    expect(matches, hasLength(count));
    expect(matches["hash-1000"]?.uploadedFileID, 1001);
  });

  test("looks up files by uploaded ID and collection", () async {
    await files.clearTable();
    const pairs = [(1, 10), (1, 20), (-1, 10), (1, -1), (-1, -1)];
    await files.insertMultiple([
      for (final (id, collection) in pairs)
        _storedFile(uploadedFileID: id, ownerID: 7, hash: "")
          ..collectionID = collection,
    ]);
    for (final (id, collection) in pairs) {
      final file = await files.getUploadedFile(id, collection);
      expect(file, isNotNull);
      expect(file!.uploadedFileID, id == -1 ? null : id);
      expect(file.collectionID, collection == -1 ? null : collection);
    }
    expect(await files.getUploadedFile(2, 10), isNull);
    final db = await files.sqliteAsyncDB;
    await db.execute(
      "UPDATE files SET uploaded_file_id = NULL WHERE collection_id = 20",
    );
    expect(await files.getUploadedFile(1, 20), isNull);
  });

  test("writes and removes device album mappings across chunks", () async {
    final db = await files.sqliteAsyncDB;
    await db.execute("DELETE FROM device_files");
    await db.execute(
      "INSERT INTO device_files (id, path_id) VALUES ('0', 'album-a')",
    );
    final shared = {for (var i = 0; i < 7001; i++) "$i"};
    final mappings = {
      "album-a": shared,
      "album-b": shared,
      "album-c": {for (var i = 0; i < 7001; i++) "c-$i"},
    };

    await files.insertPathIDToLocalIDMapping(mappings);
    expect(await files.getDevicePathIDToLocalIDMap(), mappings);

    await files.deletePathIDToLocalIDMapping({
      "album-a": mappings["album-a"]!,
      "album-b": {for (var i = 1; i < 7001; i++) "$i"},
    });
    expect(await files.getDevicePathIDToLocalIDMap(), {
      "album-b": {"0"},
      "album-c": mappings["album-c"],
    });
  });

  test("cid_uid and uploaded_file_id queries preserve sentinel semantics", () async {
    await files.clearTable();
    await files.insertMultiple([
      _storedFile(uploadedFileID: 10, ownerID: 7, hash: "h10")
        ..collectionID = 100
        ..creationTime = 1000,
      _storedFile(uploadedFileID: 20, ownerID: 7, hash: "h20")
        ..collectionID = 100
        ..creationTime = 2000,
      _storedFile(uploadedFileID: -1, ownerID: 7, hash: "h-unup")
        ..collectionID = 100
        ..creationTime = 3000,
      _storedFile(uploadedFileID: 10, ownerID: 7, hash: "h10")
        ..collectionID = 200
        ..creationTime = 1500,
    ]);
    final db = await files.sqliteAsyncDB;
    // Insert a legacy NULL uploaded_file_id row in collection 100.
    await db.execute(
      "INSERT INTO files (local_id, uploaded_file_id, owner_id, collection_id, title, modification_time, creation_time) "
      "VALUES ('legacy-null', NULL, 7, 100, 'legacy.jpg', 100, 4000)",
    );

    expect(await files.getUploadedFileIDs(100), unorderedEquals([10, 20]));
    expect(await files.collectionFileCount(100), 2);
    expect(await files.getExistingFileIDsByCollection({(10, 100), (99, 100)}), {
      100: {10},
    });
    final batch = await files.getUploadedFilesBatch([20, 99, 10], 100);
    expect(batch.map((f) => f?.uploadedFileID).toList(), [20, null, 10]);
    expect(await files.doesFileExistInCollection(10, 100), isTrue);
    expect(await files.doesFileExistInCollection(99, 100), isFalse);
    expect(await files.doesFileExistInCollection(-1, 100), isTrue);
    expect(
      await files.getUploadedFileIDsInCollections({100, 200}),
      unorderedEquals([10, 20]),
    );
    expect(await files.getCollectionIDToMaxCreationTime(), {
      100: 2000,
      200: 1500,
    });
    final (ids, hashes) = await files.getUploadAndHash(100);
    expect(ids, unorderedEquals([10, 20]));
    expect(hashes, {"h10": 10, "h20": 20});

    expect(
      await files.getAllCollectionIDsOfFile(10),
      unorderedEquals([100, 200]),
    );
    expect((await files.getAnyUploadedFile(20))?.collectionID, 100);
    await files.updateSizeForUploadIDs({10: 4242});
    expect((await files.getUploadedFile(10, 100))?.fileSize, 4242);
    expect((await files.getUploadedFile(10, 200))?.fileSize, 4242);

    expect(await files.deleteFilesFromCollection(100, [20]), 1);
    expect(await files.collectionFileCount(100), 1);
    await files.removeFromCollection(100, [10]);
    expect(await files.collectionFileCount(100), 0);

    Future<String> plan(String sql, [List<Object?> params = const []]) async {
      final rows = await db.getAll("EXPLAIN QUERY PLAN $sql", params);
      return rows.map((r) => r["detail"] as String).join(" | ");
    }

    expect(
      await plan(
        "SELECT uploaded_file_id FROM files WHERE collection_id = ? AND collection_id != -1 AND uploaded_file_id IS NOT NULL AND uploaded_file_id != -1",
        [100],
      ),
      contains("cid_uid"),
    );
    expect(
      await plan(
        "SELECT COUNT(*) FROM files WHERE collection_id = ? AND collection_id != -1 AND uploaded_file_id IS NOT NULL AND uploaded_file_id != -1",
        [100],
      ),
      contains("cid_uid"),
    );
    expect(
      await plan(
        "SELECT uploaded_file_id FROM files WHERE collection_id = ? AND uploaded_file_id IN (?,?) AND collection_id != -1 AND uploaded_file_id != -1",
        [100, 10, 20],
      ),
      contains("cid_uid"),
    );
    expect(
      await plan(
        "SELECT * FROM files WHERE uploaded_file_id IN (?,?) AND collection_id = ? AND collection_id != -1 AND uploaded_file_id != -1",
        [10, 20, 100],
      ),
      contains("cid_uid"),
    );
    expect(
      await plan(
        "SELECT 1 FROM files WHERE uploaded_file_id = ? AND collection_id = ? AND collection_id != -1 AND uploaded_file_id != -1 LIMIT 1",
        [10, 100],
      ),
      contains("cid_uid"),
    );
    expect(
      await plan(
        "SELECT DISTINCT uploaded_file_id FROM files WHERE collection_id IN (100,200) AND collection_id != -1 AND uploaded_file_id IS NOT NULL AND uploaded_file_id != -1",
      ),
      contains("cid_uid"),
    );
    expect(
      await plan(
        "SELECT collection_id, MAX(creation_time) FROM files WHERE (collection_id IS NOT NULL AND collection_id != -1 AND uploaded_file_id IS NOT NULL AND uploaded_file_id != -1) GROUP BY collection_id",
      ),
      contains("cid_uid"),
    );
    expect(
      await plan(
        "SELECT uploaded_file_id, hash FROM files WHERE collection_id = ? AND collection_id != -1 AND uploaded_file_id IS NOT NULL AND uploaded_file_id != -1",
        [100],
      ),
      contains("cid_uid"),
    );
    expect(
      await plan(
        "DELETE FROM files WHERE collection_id = ? AND uploaded_file_id IN (10,20) AND collection_id != -1 AND uploaded_file_id != -1",
        [100],
      ),
      contains("cid_uid"),
    );
    expect(
      await plan(
        "SELECT DISTINCT collection_id FROM files WHERE uploaded_file_id = ? AND collection_id != -1",
        [10],
      ),
      contains("uploaded_file_id_index"),
    );
    expect(
      await plan("SELECT * FROM files WHERE uploaded_file_id = ?", [10]),
      contains("uploaded_file_id_index"),
    );
    expect(
      await plan("UPDATE files SET file_size = ? WHERE uploaded_file_id = ?", [
        42,
        10,
      ]),
      contains("uploaded_file_id_index"),
    );
  });

  test("drops redundant df_id_idx and keeps autoindex lookup", () async {
    final db = await files.sqliteAsyncDB;
    final indexes = await db.getAll(
      "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'device_files'",
    );
    final indexNames = indexes.map((r) => r["name"] as String).toSet();
    expect(indexNames, isNot(contains("df_id_idx")));
    expect(indexNames, contains("df_path_id_idx"));

    final planRows = await db.getAll(
      "EXPLAIN QUERY PLAN SELECT path_id FROM device_files WHERE id = ?",
      ["loc-1"],
    );
    expect(
      planRows.map((r) => r["detail"] as String).join(" | "),
      contains("sqlite_autoindex_device_files_1"),
    );
  });

  test(
    "updateDeviceCoverWithCount batches updates and preserves should_backup folders",
    () async {
      final db = await files.sqliteAsyncDB;
      await files.clearTable();
      await db.execute(
        "INSERT INTO device_collections (id, name, count, cover_id, modified_at, should_backup) "
        "VALUES ('keep-backup', 'Camera', 5, 'c0', 100, 1), "
        "('stale-nobackup', 'Temp', 2, 't0', 50, 0)",
      );
      await files.insertPathIDToLocalIDMapping({
        "keep-backup": {"c0"},
        "stale-nobackup": {"t0"},
      });

      final albums = [
        Tuple2(_FakeAssetPathEntity("alb-1", "Screenshots", 12, 500), "s-1"),
        Tuple2(_FakeAssetPathEntity("alb-2", "Downloads", 3, 600), "d-1"),
      ];

      expect(await files.updateDeviceCoverWithCount(albums), isTrue);
      // Re-running with identical metadata makes no changes.
      expect(await files.updateDeviceCoverWithCount(albums), isFalse);
      // Changing count triggers an update.
      expect(
        await files.updateDeviceCoverWithCount([
          Tuple2(_FakeAssetPathEntity("alb-1", "Screenshots", 13, 500), "s-1"),
          albums[1],
        ]),
        isTrue,
      );

      final collections = await db.getAll(
        "SELECT id, count, should_backup FROM device_collections ORDER BY id",
      );
      expect(collections, [
        {"id": "alb-1", "count": 13, "should_backup": 0},
        {"id": "alb-2", "count": 3, "should_backup": 0},
        {"id": "keep-backup", "count": 5, "should_backup": 1},
      ]);
      // Deleted non-backed-up folder's device_files mappings were cleaned up;
      // keep-backup lost its stale device_files entry too (matching pre-existing behavior),
      // while its should_backup=1 collection row stays.
      final mappings = await files.getDevicePathIDToLocalIDMap();
      expect(mappings, isEmpty);
    },
  );
}

EnteFile _storedFile({
  required int uploadedFileID,
  required int ownerID,
  required String hash,
}) => EnteFile()
  ..uploadedFileID = uploadedFileID
  ..ownerID = ownerID
  ..collectionID = 10
  ..title = "photo.jpg"
  ..fileType = FileType.image
  ..creationTime = 100
  ..modificationTime = 100
  ..hash = hash;

EnteFile _sharedFile(String hash) => EnteFile()
  ..ownerID = 9
  ..hash = hash;

class _PathProvider extends PathProviderPlatform {
  _PathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

class _FakeAssetPathEntity extends AssetPathEntity {
  _FakeAssetPathEntity(
    String id,
    String name,
    this._count,
    int modifiedAtMicros,
  ) : super(
        id: id,
        name: name,
        lastModified: DateTime.fromMicrosecondsSinceEpoch(modifiedAtMicros),
      );

  final int _count;

  @override
  Future<int> get assetCountAsync async => _count;
}
