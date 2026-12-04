import "dart:convert";
import "dart:io";

import "package:computer/computer.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/core/configuration.dart";
import "package:photos/db/files_db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/search/search_types.dart";
import "package:photos/models/similar_files.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/services/favorites_service.dart";
import "package:photos/services/machine_learning/similar_images_service.dart";
import "package:photos/services/search_service.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathChannel = MethodChannel("plugins.flutter.io/path_provider");
  late Directory tempRoot;

  setUpAll(() async {
    tempRoot = await Directory.systemTemp.createTemp("search_perf_");
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (_) async => tempRoot.path);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({Configuration.userIDKey: 1});
    final prefs = await SharedPreferences.getInstance();
    await Configuration.instance.init(prefs);
    await Computer.shared().turnOn(workersCount: 1);
    await CollectionsService.instance.init(prefs);
    await FavoritesService.instance.initFav();

    await FilesDB.instance.insertMultiple([
      EnteFile()
        ..uploadedFileID = 1
        ..ownerID = 1
        ..collectionID = 10
        ..title = "photo (1).jpg"
        ..fileType = FileType.image
        ..creationTime = 100
        ..modificationTime = 100
        ..pubMmdEncodedJson = '{"caption":"[beach] sunset"}',
      EnteFile()
        ..uploadedFileID = 2
        ..ownerID = 1
        ..collectionID = 10
        ..title = "notes.png"
        ..fileType = FileType.image
        ..creationTime = 200
        ..modificationTime = 200,
    ]);
    SearchService.instance.invalidateFileCaches();
  });

  tearDownAll(() async {
    FavoritesService.instance.dispose();
    await Computer.shared().turnOff();
    await (await FilesDB.instance.sqliteAsyncDB).close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, null);
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test(
    "getCaptionAndNameResults handles regex metacharacters safely",
    () async {
      final nameResults = await SearchService.instance.getCaptionAndNameResults(
        "photo (1)",
      );
      expect(nameResults, hasLength(1));
      expect(nameResults.single.type(), ResultType.file);
      expect(nameResults.single.resultFiles().single.uploadedFileID, 1);

      final captionResults = await SearchService.instance
          .getCaptionAndNameResults("[beach]");
      expect(captionResults, hasLength(1));
      expect(captionResults.single.type(), ResultType.fileCaption);
      expect(captionResults.single.resultFiles().single.uploadedFileID, 1);
    },
  );

  testWidgets(
    "getFileTypeResults matches type names and short-circuits misses",
    (tester) async {
      late BuildContext capturedContext;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: Builder(
            builder: (context) {
              capturedContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      final miss = await SearchService.instance.getFileTypeResults(
        capturedContext,
        "zzz_no_such_type",
      );
      expect(miss, isEmpty);

      final hit = await SearchService.instance.getFileTypeResults(
        capturedContext,
        "ph",
      );
      expect(hit, hasLength(1));
      expect(hit.single.resultFiles(), hasLength(2));
    },
  );

  test(
    "SimilarFilesCache caches list and _addNewFilesToGroups merges via index",
    () async {
      final file1 = EnteFile()
        ..uploadedFileID = 1
        ..ownerID = 1
        ..collectionID = 10
        ..title = "1.jpg"
        ..fileType = FileType.image
        ..creationTime = 100
        ..modificationTime = 100;
      final file2 = EnteFile()
        ..uploadedFileID = 2
        ..ownerID = 1
        ..collectionID = 10
        ..title = "2.jpg"
        ..fileType = FileType.image
        ..creationTime = 200
        ..modificationTime = 200;
      final file3 = EnteFile()
        ..uploadedFileID = 3
        ..ownerID = 1
        ..collectionID = 10
        ..title = "3.jpg"
        ..fileType = FileType.image
        ..creationTime = 300
        ..modificationTime = 300;

      final cache = SimilarFilesCache(
        similarFilesJsonStringList: [
          jsonEncode({
            "fileIDs": [1, 2],
            "distance": 0.05,
          }),
        ],
        allCheckedFileIDs: {1, 2},
        distanceThreshold: 0.1,
        exact: false,
        cachedTime: 1000,
      );
      final first = await cache.similarFilesList();
      final second = await cache.similarFilesList();
      expect(identical(first, second), isTrue);
      expect(first, hasLength(1));

      final groups = [
        SimilarFiles([file1, file2], 0.05),
      ];
      SimilarImagesService.instance.addNewFilesToGroupsForTest(
        groups,
        {
          3: [(2, 0.08)],
        },
        {1: file1, 2: file2, 3: file3},
        const {},
        0.1,
      );
      expect(groups, hasLength(1));
      expect(groups.single.fileIds, unorderedEquals([1, 2, 3]));
      expect(groups.single.furthestDistance, 0.08);
    },
  );
}
