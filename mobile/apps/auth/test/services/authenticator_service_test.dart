import 'dart:convert';
import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/services/authenticated_session.dart';
import 'package:ente_auth/services/authenticator_service.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/src/rust/api/sync_api.dart';
import 'package:ente_auth/src/rust/frb_generated.dart';
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/session.dart';
import 'package:ente_auth/store/authenticator_db.dart';
import 'package:ente_base/models/key_attributes.dart';
import 'package:ente_crypto_api/ente_crypto_api.dart';
import 'package:ente_network/network.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late Directory root;
  late AuthenticatorDB db;
  late Configuration config;
  late AuthenticatorService service;
  late SharedPreferences prefs;
  final syncApi = _SyncApi();

  setUpAll(() async {
    EnteAuthRust.initMock(api: syncApi);
    root = await Directory.systemTemp.createTemp('auth_sync_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => root.path);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Ente Auth',
      packageName: 'io.ente.auth',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    registerCryptoApi(_Crypto());
    databaseFactory = databaseFactoryFfi;
    db = AuthenticatorDB.instance;
    config = Configuration.instance;
    await config.init([db]);
    await Network.instance.init(config);
    await PreferenceService.instance.init();
    service = AuthenticatorService.instance;
    await service.init();
    prefs = await SharedPreferences.getInstance();
  });

  setUp(() async {
    syncApi.reset();
    clearAuthenticatedSession();
    await db.clearTable();
    await prefs.clear();
    await config.setUserID(1);
    await config.setToken('token');
    await config.setKeyAttributes(
      KeyAttributes('', '', '', '', '', '', 0, 0, '', '', 'key', 'nonce'),
    );
    await config.setKey('a2V5');
    await config.setAuthSecretKey(null);
  });

  tearDownAll(() async {
    clearAuthenticatedSession();
    await (await db.database).close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, null);
    await root.delete(recursive: true);
  });

  test(
    'a pending empty diff leaves the sync cursor cleared after logout',
    () async {
      await prefs.setInt('lastEntitySyncTime', 1);
      await db.insertOrReplace([
        const AuthEntity(
          id: 'removed',
          encryptedData: 'data',
          header: 'header',
          createdAt: 1,
          updatedAt: 1,
        ),
      ]);
      final requestedCursors = <int>[];
      syncApi.diff = (cursor) async {
        requestedCursors.add(cursor);
        if (requestedCursors.length == 1) {
          return const AuthDiffPage(
            entities: [],
            deletedIds: ['removed'],
            nextCursor: 2,
            hasMore: true,
          );
        }
        expect(await db.getAll(), isEmpty);
        expect(prefs.getInt('lastEntitySyncTime'), 2);
        await config.logout();
        return AuthDiffPage(
          entities: const [],
          deletedIds: const [],
          nextCursor: cursor,
          hasMore: false,
        );
      };

      expect(await service.onlineSync(), isTrue);
      expect(requestedCursors, [1, 2]);
      expect(prefs.getInt('lastEntitySyncTime'), isNull);
    },
  );

  test(
    'insertOrReplace preserves pending local edits while applying remote updates',
    () async {
      await db.insertOrReplace([
        const AuthEntity(
          id: 'edited',
          encryptedData: 'remote-v1',
          header: 'h1',
          createdAt: 10,
          updatedAt: 10,
        ),
        const AuthEntity(
          id: 'unchanged',
          encryptedData: 'remote-old',
          header: 'h-old',
          createdAt: 10,
          updatedAt: 10,
        ),
      ]);
      final initialRows = await db.getAll();
      final editedRow = initialRows.firstWhere((row) => row.id == 'edited');
      await db.updateEntry(editedRow.generatedID, 'local-edit', 'h-local');

      await db.insertOrReplace([
        const AuthEntity(
          id: 'edited',
          encryptedData: 'remote-v1',
          header: 'h1',
          createdAt: 10,
          updatedAt: 10,
        ),
        const AuthEntity(
          id: 'unchanged',
          encryptedData: 'remote-new',
          header: 'h-new',
          createdAt: 10,
          updatedAt: 12,
        ),
        const AuthEntity(
          id: 'added',
          encryptedData: 'second-page',
          header: 'h-added',
          createdAt: 15,
          updatedAt: 15,
        ),
      ]);

      final rows = {for (final row in await db.getAll()) row.id!: row};
      expect(rows.keys, {'edited', 'unchanged', 'added'});
      expect(rows['edited']!.encryptedData, 'local-edit');
      expect(rows['edited']!.header, 'h-local');
      expect(rows['edited']!.shouldSync, isTrue);
      expect(rows['unchanged']!.encryptedData, 'remote-new');
      expect(rows['unchanged']!.shouldSync, isFalse);
      expect(rows['added']!.encryptedData, 'second-page');
      expect(rows['added']!.shouldSync, isFalse);
    },
  );

  test(
    'caches getOrCreateKey, encrypts add/update entries, and enforces requireCompleteRead in getEntities',
    () async {
      final fetchedKey = Uint8List.fromList(List.generate(32, (i) => i));
      var getKeyCalls = 0;
      syncApi
        ..getOrCreateKey = () async {
          getKeyCalls++;
          return fetchedKey;
        }
        ..encrypt = (plaintext, key) {
          expect(key, fetchedKey);
          return EncryptedEntity(
            encryptedData: 'enc:$plaintext',
            header: 'hdr',
          );
        }
        ..decrypt = (entries, key) async {
          expect(key, fetchedKey);
          return [
            for (final entry in entries)
              if (entry.encryptedData.startsWith('enc:'))
                DecryptedEntity.plaintext(
                  value: entry.encryptedData.substring(4),
                )
              else
                const DecryptedEntity.failed(message: 'corrupt'),
          ];
        };

      final key1 = await service.getOrCreateAuthDataKey(AccountMode.online);
      final key2 = await service.getOrCreateAuthDataKey(AccountMode.online);
      expect(key1, fetchedKey);
      expect(key2, fetchedKey);
      expect(getKeyCalls, 1);

      final id = await service.addEntry('first', false, AccountMode.online);
      await service.updateEntry(id, 'updated', false, AccountMode.online);
      await db.insert('bad-cipher', 'bad-header');

      final partial = await service.getEntities(AccountMode.online);
      expect(partial.map((e) => e.rawData), ['updated']);

      await expectLater(
        service.getEntities(AccountMode.online, requireCompleteRead: true),
        throwsStateError,
      );
    },
  );
}

class _SyncApi extends Fake implements EnteAuthRustApi {
  Future<AuthDiffPage> Function(int)? diff;
  Future<Uint8List> Function()? getOrCreateKey;
  EncryptedEntity Function(String, List<int>)? encrypt;
  Future<List<DecryptedEntity>> Function(List<EncryptedEntity>, List<int>)?
  decrypt;

  void reset() {
    diff = null;
    getOrCreateKey = null;
    encrypt = null;
    decrypt = null;
  }

  @override
  Session enteFrbLibSessionOpenSession({required OpenSessionInput input}) =>
      _Session();

  @override
  Future<AuthDiffPage> crateApiSyncApiGetDiff({
    required Session session,
    required int sinceTime,
  }) => diff!(sinceTime);

  @override
  Future<Uint8List> crateApiSyncApiGetOrCreateKey({required Session session}) =>
      getOrCreateKey!();

  @override
  EncryptedEntity crateApiSyncApiEncryptEntity({
    required String plaintext,
    required List<int> key,
  }) => encrypt!(plaintext, key);

  @override
  Future<List<DecryptedEntity>> crateApiSyncApiDecryptEntities({
    required List<EncryptedEntity> entries,
    required List<int> key,
  }) => decrypt!(entries, key);
}

class _Session extends Fake implements Session {
  @override
  void dispose() {}

  @override
  void updateAuthToken({required String authToken}) {}
}

class _Crypto extends Fake implements CryptoApi {
  @override
  Uint8List base642bin(String value) => base64Decode(value);
}
