import "dart:async";
import "dart:convert";
import "dart:io";

import "package:dio/dio.dart";
import "package:flutter/services.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:package_info_plus/package_info_plus.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/network/network.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/module/download/decrypt.dart";
import "package:photos/module/download/gallery_download_queue_service.dart";
import "package:photos/module/download/manager.dart";
import "package:photos/service_locator.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathChannel = MethodChannel("plugins.flutter.io/path_provider");
  const userAgentChannel = MethodChannel("ua_client_hints");
  late Directory tempRoot;
  late Dio downloadDio;
  late _FakeDownloadAdapter adapter;
  late DownloadManager manager;

  setUpAll(() async {
    tempRoot = await Directory.systemTemp.createTemp("photos_dl_mgr_");
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (_) async => tempRoot.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          userAgentChannel,
          (_) async => <String, String>{"appName": "Photos", "version": "1"},
        );
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({Configuration.userIDKey: 1});
    final prefs = await SharedPreferences.getInstance();
    await Configuration.instance.init(prefs);

    final pkgInfo = PackageInfo(
      appName: "Ente",
      packageName: "io.ente.photos",
      version: "1.0.0",
      buildNumber: "1",
    );
    await NetworkClient.instance.init(pkgInfo, prefs);
    ServiceLocator.instance.init(prefs, Dio(), Dio(), Dio(), pkgInfo);
  });

  setUp(() async {
    for (final entity in tempRoot.listSync()) {
      await entity.delete(recursive: true);
    }
    adapter = _FakeDownloadAdapter();
    NetworkClient.instance.enteDio.httpClientAdapter = adapter;
    downloadDio = Dio()..httpClientAdapter = adapter;
    manager = DownloadManager(downloadDio);
  });

  tearDown(() async {
    await manager.dispose();
  });

  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(userAgentChannel, null);
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test(
    "combineChunks streams chunks and deletes them only on success",
    () async {
      final basePath = "${tempRoot.path}/10.encrypted";
      await File(
        DownloadManager.chunkFilePath(basePath, 1),
      ).writeAsString("hello ");
      await File(
        DownloadManager.chunkFilePath(basePath, 2),
      ).writeAsString("world");

      final outPath = await manager.combineChunks(basePath, 2);
      expect(outPath, basePath);
      expect(await File(basePath).readAsString(), "hello world");
      expect(
        File(DownloadManager.chunkFilePath(basePath, 1)).existsSync(),
        isFalse,
      );
      expect(
        File(DownloadManager.chunkFilePath(basePath, 2)).existsSync(),
        isFalse,
      );
    },
  );

  test(
    "combineChunks preserves chunks and deletes partial output on error",
    () async {
      final basePath = "${tempRoot.path}/11.encrypted";
      final chunk1 = File(DownloadManager.chunkFilePath(basePath, 1));
      await chunk1.writeAsString("chunk-1-data");

      await expectLater(
        manager.combineChunks(basePath, 2),
        throwsA(isA<PathNotFoundException>()),
      );
      expect(chunk1.existsSync(), isTrue);
      expect(File(basePath).existsSync(), isFalse);
    },
  );

  test(
    "cancel completes pending download and does not clobber immediate retry",
    () async {
      final firstRequestStarted = Completer<void>();
      final holdFirstRequest = Completer<void>();
      var attempt = 0;

      adapter.handler = (options, cancelFuture) async {
        if (options.path.contains("/files/download/v3/")) {
          return ResponseBody.fromString(
            jsonEncode({"url": "https://cdn.example/file"}),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        attempt++;
        if (attempt == 1) {
          firstRequestStarted.complete();
          await Future.any([holdFirstRequest.future, ?cancelFuture]);
          throw DioException.requestCancelled(
            requestOptions: options,
            reason: "cancelled",
          );
        }
        return ResponseBody.fromBytes(
          Uint8List.fromList(utf8.encode("ok-data")),
          200,
        );
      };

      final firstFuture = manager.download(42, "video.mp4", 7);
      await firstRequestStarted.future;

      await manager.cancel(42);
      final firstResult = await firstFuture.timeout(const Duration(seconds: 2));
      expect(firstResult.success, isFalse);

      final retryFuture = manager.download(42, "video.mp4", 7);
      final retryResult = await retryFuture.timeout(const Duration(seconds: 2));
      expect(retryResult.success, isTrue);
      expect(await File(retryResult.task.filePath!).readAsString(), "ok-data");
    },
  );

  test("re-downloads cleanly after completed temp file is deleted", () async {
    var payload = "first-payload";
    adapter.handler = (options, _) async {
      if (options.path.contains("/files/download/v3/")) {
        return ResponseBody.fromString(
          jsonEncode({"url": "https://cdn.example/file"}),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      }
      return ResponseBody.fromBytes(
        Uint8List.fromList(utf8.encode(payload)),
        200,
      );
    };

    final r1 = await manager.download(99, "vid.mp4", payload.length);
    expect(r1.success, isTrue);
    await File(r1.task.filePath!).delete();

    payload = "fresh-payload";
    final r2 = await manager.download(99, "vid.mp4", payload.length);
    expect(r2.success, isTrue);
    expect(await File(r2.task.filePath!).readAsString(), "fresh-payload");
  });

  test("decrypt temp paths and queue serialization keep files isolated", () {
    final fileA = EnteFile()
      ..generatedID = 101
      ..uploadedFileID = 5001
      ..ownerID = 1
      ..collectionID = 2
      ..title = "a.jpg"
      ..fileType = FileType.image
      ..encryptedKey = "k"
      ..keyDecryptionNonce = "n"
      ..fileDecryptionHeader = "h"
      ..fileSize = 10;

    final fileB = EnteFile()
      ..uploadedFileID = 5002
      ..collectionID = 2
      ..fileType = FileType.image;

    final json = GalleryDownloadQueueService.instance.serializeQueuedFile(
      fileA,
      persistToFilesDB: true,
    );
    final restored = GalleryDownloadQueueService.instance.deserializeQueuedFile(
      json,
    );
    expect(restored?.generatedID, 101);

    final encB = getEncryptedFilePath(fileB);
    final decB = getDecryptedFilePath(fileB);
    expect(encB, isNot(contains("null.encrypted")));
    expect(decB, isNot(contains("null.decrypted")));
    expect(encB, endsWith("u_5002.encrypted"));
    expect(decB, endsWith("u_5002.decrypted"));
  });
}

class _FakeDownloadAdapter implements HttpClientAdapter {
  Future<ResponseBody> Function(
    RequestOptions options,
    Future<void>? cancelFuture,
  )?
  handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    return handler!(options, cancelFuture);
  }

  @override
  void close({bool force = false}) {}
}
