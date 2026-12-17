import "dart:io";

import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:logging/logging.dart";
import "package:path/path.dart" as p;
import "package:photos/db/upload_locks_db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/module/upload/model/media_upload_data.dart";
import "package:photos/module/upload/service/file_uploader.dart";
import "package:photos/module/upload/service/multipart.dart";
import "package:photos/module/upload/upload_artifact.dart";
import "package:photos/module/upload/upload_data.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channelName = "test.origin_file_fallback/local_media";
  const channel = MethodChannel(channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tempDir;
  late LocalMediaClient client;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp("origin_file_fallback_");
    client = LocalMediaClient(methodChannel: channel, isAndroidOverride: true);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  File createUnreadableFile(String name) {
    final file = File(p.join(tempDir.path, name))..writeAsStringSync("secret");
    final chmodResult = Process.runSync("chmod", ["000", file.path]);
    expect(chmodResult.exitCode, 0, reason: "${chmodResult.stderr}");
    addTearDown(() {
      if (file.existsSync()) {
        Process.runSync("chmod", ["644", file.path]);
      }
    });
    return file;
  }

  test("readable file is used directly", () async {
    final sourceFile = File(p.join(tempDir.path, "IMG_0001.jpg"))
      ..writeAsStringSync("photo-bytes");
    var stageCalls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      stageCalls++;
      return null;
    });

    final resolved = await stageOriginFileIfUnreadable(
      sourceFile,
      localID: "42",
      generatedID: 7,
      tempDirectory: tempDir.path,
      localMediaClient: client,
    );

    expect(resolved.path, sourceFile.path);
    expect(stageCalls, 0);
  });

  test("refused file is copied via ContentResolver", () async {
    final sourceFile = createUnreadableFile("IMG_0002.jpg");
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, "localMedia.stageOriginFile");
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final targetPath = args["targetPath"]! as String;
      expect(args["localID"], "101");
      await File(targetPath).writeAsString("copied-bytes");
      return targetPath;
    });

    final resolved = await stageOriginFileIfUnreadable(
      sourceFile,
      localID: "101",
      generatedID: 9,
      tempDirectory: tempDir.path,
      localMediaClient: client,
    );

    expect(resolved.path, isNot(sourceFile.path));
    expect(resolved.readAsStringSync(), "copied-bytes");
    expect(isStagedOriginArtifactPath(resolved.path), isTrue);
    expect(isUploadTempArtifactPath(resolved.path), isFalse);
  });

  test(
    "failed copy throws original PathAccessException and reports to Sentry once",
    () async {
      final sourceFile = createUnreadableFile("IMG_0003.jpg");
      final records = <LogRecord>[];
      final sub = Logger("UploadData").onRecord.listen(records.add);
      addTearDown(sub.cancel);

      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(
          code: "local_media_stage_failed",
          message: "FileNotFoundException: Permission denied",
        );
      });

      await expectLater(
        () => stageOriginFileIfUnreadable(
          sourceFile,
          localID: "201",
          generatedID: 11,
          tempDirectory: tempDir.path,
          localMediaClient: client,
        ),
        throwsA(isA<PathAccessException>()),
      );

      await expectLater(
        () => stageOriginFileIfUnreadable(
          sourceFile,
          localID: "202",
          generatedID: 12,
          tempDirectory: tempDir.path,
          localMediaClient: client,
        ),
        throwsA(isA<PathAccessException>()),
      );

      expect(records.where((record) => record.error != null).length, 1);
      expect(records.where((record) => record.level == Level.INFO).length, 1);
    },
  );

  test("only the staged copy gets deleted after upload attempt", () async {
    final originalFile = File(p.join(tempDir.path, "IMG_0004.jpg"))
      ..writeAsStringSync("original");
    final stagedFile = File(
      p.join(tempDir.path, "upload_file_test_1.origin.staged"),
    )..writeAsStringSync("staged");
    final locksDB = _FakeUploadLocksDB()..throwOnGetEncryptedFileName = true;
    final multiPartUploader = _FakeMultiPartUploader();

    for (final candidate in [originalFile, stagedFile]) {
      final uploader = FileUploader.forTesting(
        uploadLocks: locksDB,
        getUploadData: (_) async => MediaUploadData(
          sourceFile: candidate,
          thumbnail: null,
          isDeleted: false,
          fileHash: "hash",
          derivedMetadata: const DerivedMediaMetadata(),
        ),
        allowUpload: (_) => true,
        getTempDirectory: () => "${tempDir.path}/",
        multiPartUploader: multiPartUploader,
      );
      final enteFile = EnteFile()
        ..generatedID = 1
        ..localID = p.basename(candidate.path)
        ..fileType = FileType.image
        ..title = p.basename(candidate.path);

      await expectLater(uploader.forceUpload(enteFile, 1), throwsStateError);
    }

    expect(originalFile.existsSync(), isTrue);
    expect(stagedFile.existsSync(), isFalse);
  });
}

class _FakeMultiPartUploader extends Fake implements MultiPartUploader {}

class _FakeUploadLocksDB extends Fake implements UploadLocksDB {
  final Map<String, String> _locks = {};
  bool throwOnGetEncryptedFileName = false;

  @override
  Future<bool> tryAcquireLock(String id, String owner, int time) async {
    if (_locks.containsKey(id)) {
      return false;
    }
    _locks[id] = owner;
    return true;
  }

  @override
  Future<int> releaseLock(String id, String owner) async =>
      _locks.remove(id) == owner ? 1 : 0;

  @override
  Future<String> getLockData(String id) async => _locks[id] ?? "";

  @override
  Future<String?> getEncryptedFileName(
    String localId,
    String fileHash,
    int collectionID,
  ) async {
    if (throwOnGetEncryptedFileName) {
      throw StateError("stop after prep");
    }
    return null;
  }
}
