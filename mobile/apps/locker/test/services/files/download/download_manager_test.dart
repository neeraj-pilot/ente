import "dart:async";
import "dart:convert";
import "dart:io";
import "dart:typed_data";

import "package:dio/dio.dart";
import "package:ente_network/network.dart";
import "package:flutter_test/flutter_test.dart";
import "package:locker/services/configuration.dart";
import "package:locker/services/files/download/manager.dart";
import "package:package_info_plus/package_info_plus.dart";

import "../../../test_utils/configuration_test_util.dart";

void main() {
  late Directory root;
  late _FakeDownloadAdapter adapter;
  late DownloadManager manager;

  setUp(() async {
    PackageInfo.setMockInitialValues(
      appName: "Ente Locker",
      packageName: "io.ente.locker",
      version: "1.0.0",
      buildNumber: "1",
      buildSignature: "",
    );
    root = await setupLockerConfigurationForTest("dl_mgr");
    await Network.instance.init(Configuration.instance);
    adapter = _FakeDownloadAdapter();
    Network.instance.enteDio.httpClientAdapter = adapter;
    final dio = Dio()..httpClientAdapter = adapter;
    manager = DownloadManager(dio);
  });

  tearDown(() async {
    await manager.dispose();
    clearLockerConfigurationTestHandlers();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test(
    "combineChunks streams chunks and deletes them only on success",
    () async {
      final basePath = "${root.path}/temp_root/10.encrypted";
      await File("$basePath.1_part").writeAsString("part-one-");
      await File("$basePath.2_part").writeAsString("part-two");

      final outPath = await manager.combineChunks(basePath, 2);
      expect(outPath, basePath);
      expect(await File(basePath).readAsString(), "part-one-part-two");
      expect(File("$basePath.1_part").existsSync(), isFalse);
      expect(File("$basePath.2_part").existsSync(), isFalse);
    },
  );

  test(
    "combineChunks preserves chunks and deletes partial output on error",
    () async {
      final basePath = "${root.path}/temp_root/11.encrypted";
      final chunk1 = File("$basePath.1_part");
      await chunk1.writeAsString("chunk-1");

      await expectLater(
        manager.combineChunks(basePath, 2),
        throwsA(isA<PathNotFoundException>()),
      );
      expect(chunk1.existsSync(), isTrue);
      expect(File(basePath).existsSync(), isFalse);
    },
  );

  test("cancel completes pending download and retry succeeds", () async {
    final firstStarted = Completer<void>();
    var attempt = 0;

    adapter.handler = (options, cancelFuture) async {
      if (options.path.contains("/files/download/v3/")) {
        return ResponseBody.fromString(
          jsonEncode({"url": "https://cdn.example/locker"}),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      }
      attempt++;
      if (attempt == 1) {
        firstStarted.complete();
        if (cancelFuture != null) await cancelFuture;
        throw DioException.requestCancelled(
          requestOptions: options,
          reason: "cancelled",
        );
      }
      return ResponseBody.fromBytes(
        Uint8List.fromList(utf8.encode("locker-ok")),
        200,
      );
    };

    final firstFuture = manager.download(77, "doc.pdf", 9);
    await firstStarted.future;

    await manager.cancel(77);
    final r1 = await firstFuture.timeout(const Duration(seconds: 2));
    expect(r1.success, isFalse);

    final r2 = await manager
        .download(77, "doc.pdf", 9)
        .timeout(const Duration(seconds: 2));
    expect(r2.success, isTrue);
    expect(await File(r2.task.filePath!).readAsString(), "locker-ok");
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
