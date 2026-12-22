import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/models/location/location.dart';
import 'package:photos/services/entity_service.dart';
import 'package:photos/services/location_service.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite_async/sqlite_async.dart';

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';
  group(
    'location tags through Rust',
    () {
      late HttpServer server;
      late _FakeUserEntityServer backend;
      late Directory tempDir;
      late SqliteDatabase db;
      late SharedPreferences prefs;
      late EntityService entityService;
      late LocationService locationService;

      setUpAll(
        () =>
            EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library)),
      );
      setUp(() async {
        backend = _FakeUserEntityServer();
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen(backend.handle);
        addTearDown(() => server.close(force: true));

        tempDir = await Directory.systemTemp.createTemp('loc_tags_bridge_');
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
        locationService = LocationService(
          entityService: entityService,
          autoLoadIndex: false,
        );
      });

      test(
        'creates, decodes, updates, matches radius, and deletes location tags',
        () async {
          await locationService.addLocation(
            'Home',
            const Location(latitude: 37.7749, longitude: -122.4194),
            10,
          );
          expect(prefs.getString('entity_key_location'), isNotNull);

          final createdTags = (await locationService.getLocationTags())
              .toList();
          expect(createdTags.length, 1);
          final home = createdTags.single;
          expect(home.item.name, 'Home');
          expect(home.item.radius, 10);
          expect(home.item.centerPoint.latitude, closeTo(37.7749, 1e-6));
          expect(home.item.centerPoint.longitude, closeTo(-122.4194, 1e-6));

          // Verify stored raw JSON includes Mercator ellipse axes computed in Rust.
          final storedRows = await db.getAll('SELECT data FROM entities');
          final raw =
              jsonDecode(storedRows.single['data'] as String)
                  as Map<String, dynamic>;
          expect(raw['aSquare'], isA<double>());
          expect(raw['bSquare'], isA<double>());
          expect(
            (raw['aSquare'] as double) > (raw['bSquare'] as double),
            isTrue,
          );

          // Update name, center, and radius.
          await locationService.updateLocationTag(
            locationTagEntity: home,
            newName: 'Work',
            newRadius: 2.5,
            newCenterPoint: const Location(
              latitude: 37.7897,
              longitude: -122.3972,
            ),
          );

          final updatedTags = (await locationService.getLocationTags())
              .toList();
          expect(updatedTags.single.item.name, 'Work');
          expect(updatedTags.single.item.radius, 2.5);

          final inside = await locationService.enclosingLocationTags(
            const Location(latitude: 37.79, longitude: -122.397),
          );
          expect(inside.map((e) => e.id).toList(), [home.id]);

          final outside = await locationService.enclosingLocationTags(
            const Location(latitude: 34.0522, longitude: -118.2437),
          );
          expect(outside, isEmpty);

          await locationService.deleteLocationTag(home.id);
          expect(await locationService.getLocationTags(), isEmpty);
          expect(backend.deletedIds, [home.id]);
        },
      );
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
  final List<String> deletedIds = [];
  int _nextClock = 1;
  int _nextId = 1;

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
      final id = (body['id'] as String?) ?? 'loc_${_nextId++}';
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
      if (existing == null) {
        request.response.statusCode = HttpStatus.notFound;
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
    } else if (path == '/user-entity/entity' && method == 'DELETE') {
      final id = request.uri.queryParameters['id']!;
      deletedIds.add(id);
      final existing = _entities[id];
      if (existing != null) {
        _entities[id] = {
          ...existing,
          'encryptedData': null,
          'header': null,
          'isDeleted': true,
          'updatedAt': _nextClock++,
        };
      }
      request.response.statusCode = HttpStatus.ok;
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
