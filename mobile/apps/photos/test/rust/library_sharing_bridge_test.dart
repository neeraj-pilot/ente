import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/models/collection/collection.dart';
import 'package:photos/services/entity_service.dart';
import 'package:photos/services/library_sharing_store.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite_async/sqlite_async.dart';

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';
  group(
    'library sharing through Rust',
    () {
      late HttpServer server;
      late _FakeUserEntityServer backend;
      late Directory tempDir;
      late SqliteDatabase db;
      late SharedPreferences prefs;
      late EntityService entityService;
      late LibrarySharingEntityStore store;

      setUpAll(
        () =>
            EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library)),
      );
      setUp(() async {
        backend = _FakeUserEntityServer();
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen(backend.handle);
        addTearDown(() => server.close(force: true));

        tempDir = await Directory.systemTemp.createTemp('lib_sharing_bridge_');
        addTearDown(() => tempDir.delete(recursive: true));
        db = SqliteDatabase(path: '${tempDir.path}/entities.db');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS entities (
            id TEXT PRIMARY KEY NOT NULL,
            type TEXT NOT NULL,
            ownerID INTEGER NOT NULL,
            data TEXT NOT NULL DEFAULT '{}',
            updatedAt INTEGER NOT NULL
          );
        ''');
        addTearDown(db.close);

        SharedPreferences.setMockInitialValues({});
        prefs = await SharedPreferences.getInstance();
        final session = openTestSession(server.port);
        addTearDown(session.dispose);
        entityService = EntityService(
          prefs,
          sessionProvider: () => session,
          db: _FakeFilesDB(db),
        );
        store = LibrarySharingEntityStore(entityService);
      });

      test('writes, reads, and skips invalid local rows', () async {
        final created = await store.write(
          1,
          const LibrarySharingConfig(
            recipientUserID: 2,
            enabled: true,
            defaultRole: CollectionParticipantRole.collaborator,
            addedAutomatically: {9, 3},
            unsharedBefore: {1},
            hidden: {5},
          ),
        );
        expect(created.updatedAt, isNotNull);
        expect(prefs.getString('entity_key_library_share'), isNotNull);

        final readBack = await store.read(1, 2);
        expect(readBack, isNotNull);
        expect(readBack!.enabled, isTrue);
        expect(readBack.defaultRole, CollectionParticipantRole.collaborator);
        expect(readBack.addedAutomatically, {3, 9});
        expect(readBack.unsharedBefore, {1});
        expect(readBack.hidden, {5});

        // Insert a malformed row that should be skipped by readAll.
        await db.execute(
          'INSERT INTO entities (id, type, ownerID, data, updatedAt) VALUES (?, ?, ?, ?, ?)',
          ['ls_1_99', 'library_share', 1, '{"version":99}', 99],
        );
        final all = await store.readAll(1);
        expect(all.map((c) => c.recipientUserID).toList(), [2]);
      });

      test('retries unchanged write and merges concurrent edits on 409', () async {
        final created = await store.write(
          1,
          const LibrarySharingConfig(
            recipientUserID: 2,
            enabled: false,
            defaultRole: CollectionParticipantRole.viewer,
            unsharedBefore: {1},
          ),
        );

        // Concurrent remote write advances server updatedAt.
        final remoteSaved = await store.write(
          1,
          created.copyWith(
            enabled: true,
            defaultRole: CollectionParticipantRole.admin,
            addedAutomatically: {4},
            unsharedBefore: {1, 2},
          ),
        );
        expect(remoteSaved.updatedAt, greaterThan(created.updatedAt!));

        // Reset local cache and send an unchanged stale write: Rust pulls remote on 409.
        await prefs.setInt('entity_last_sync_time_library_share', 0);
        final unchanged = await store.write(1, created);
        expect(backend.conflicts, 1);
        expect(unchanged.enabled, isTrue);
        expect(unchanged.defaultRole, CollectionParticipantRole.admin);
        expect(unchanged.addedAutomatically, {4});
        expect(unchanged.unsharedBefore, {1, 2});

        // Concurrent edit on top of stale base merges sets and scalar changes.
        final merged = await store.write(
          1,
          created.copyWith(unsharedBefore: {}, hidden: {3}),
        );
        expect(backend.conflicts, 2);
        expect(merged.enabled, isTrue);
        expect(merged.defaultRole, CollectionParticipantRole.admin);
        expect(merged.addedAutomatically, {4});
        expect(merged.unsharedBefore, {2});
        expect(merged.hidden, {3});
        expect(merged.updatedAt, greaterThan(unchanged.updatedAt!));
      });
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}

class _FakeFilesDB extends Fake implements FilesDB {
  _FakeFilesDB(this._db);

  final SqliteDatabase _db;

  @override
  Future<SqliteDatabase> get sqliteAsyncDB async => _db;
}

class _FakeUserEntityServer {
  final Map<String, Map<String, dynamic>> _keys = {};
  final Map<String, Map<String, dynamic>> _entities = {};
  int _nextClock = 1;
  int _nextId = 1;
  int conflicts = 0;

  Future<void> handle(HttpRequest request) async {
    final path = request.uri.path;
    final method = request.method;
    if (path == '/user-entity/key' && method == 'GET') {
      final key = _keys[request.uri.queryParameters['type']!];
      if (key == null) {
        request.response.statusCode = HttpStatus.notFound;
      } else {
        _writeJson(request.response, key);
      }
    } else if (path == '/user-entity/key/ensure' && method == 'POST') {
      final body = await _readJson(request);
      final type = body['type'] as String;
      final key = _keys.putIfAbsent(
        type,
        () => {
          'userID': 1,
          'type': type,
          'encryptedKey': body['encryptedKey'],
          'header': body['header'],
          'createdAt': _nextClock++,
        },
      );
      _writeJson(request.response, key);
    } else if (path == '/user-entity/entity' && method == 'POST') {
      final body = await _readJson(request);
      final id = (body['id'] as String?) ?? 'e_${_nextId++}';
      final now = _nextClock++;
      final entity = {
        'id': id,
        'userID': 1,
        'type': body['type'],
        'encryptedData': body['encryptedData'],
        'header': body['header'],
        'isDeleted': false,
        'createdAt': now,
        'updatedAt': now,
      };
      _entities[id] = entity;
      _writeJson(request.response, entity);
    } else if (path == '/user-entity/entity' && method == 'PUT') {
      final body = await _readJson(request);
      final id = body['id'] as String;
      final existing = _entities[id];
      final expected = body['expectedUpdatedAt'] as int?;
      if (existing == null) {
        request.response.statusCode = HttpStatus.notFound;
      } else if (expected != null && existing['updatedAt'] != expected) {
        conflicts++;
        request.response.statusCode = HttpStatus.conflict;
      } else {
        final updated = {
          ...existing,
          'encryptedData': body['encryptedData'],
          'header': body['header'],
          'isDeleted': false,
          'updatedAt': _nextClock++,
        };
        _entities[id] = updated;
        _writeJson(request.response, updated);
      }
    } else if (path == '/user-entity/entity/diff' && method == 'GET') {
      final type = request.uri.queryParameters['type']!;
      final since = int.parse(request.uri.queryParameters['sinceTime']!);
      final limit = int.parse(request.uri.queryParameters['limit']!);
      final rows =
          _entities.values
              .where(
                (e) => e['type'] == type && (e['updatedAt'] as int) > since,
              )
              .toList()
            ..sort(
              (a, b) =>
                  (a['updatedAt'] as int).compareTo(b['updatedAt'] as int),
            );
      _writeJson(request.response, {'diff': rows.take(limit).toList()});
    } else {
      request.response.statusCode = HttpStatus.notFound;
    }
    await request.response.close();
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest request) async =>
      jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>;

  void _writeJson(HttpResponse response, Map<String, dynamic> body) {
    response
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
  }
}
