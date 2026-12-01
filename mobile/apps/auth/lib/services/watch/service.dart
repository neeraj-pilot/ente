import 'dart:async';
import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/events/codes_updated_event.dart';
import 'package:ente_auth/models/watch/state.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/src/rust/api/watch_api.dart' as rust;
import 'package:ente_auth/store/code_store.dart';
import 'package:ente_auth/utils/code_sort.dart';
import 'package:ente_events/event_bus.dart';
import 'package:ente_events/models/signed_out_event.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class WatchService extends ChangeNotifier with WidgetsBindingObserver {
  WatchService._(this._preferences);

  static const _preferenceKey = 'watchScope';
  static const _channel = MethodChannel('io.ente.auth/watch');
  static const _events = EventChannel('io.ente.auth/watch/state');
  static WatchService? _instance;
  static WatchService get instance => _instance!;
  static WatchService? get instanceOrNull => _instance;

  static Future<void> initialize() async {
    if (!Platform.isIOS && !Platform.isAndroid) return;
    final service = WatchService._(await SharedPreferences.getInstance());
    _instance = service;
    unawaited(service._start());
  }

  static void appLockChanged(bool locked) => _instance?._setLocked(locked);

  static void scheduleRefresh() => _instance?._schedule();

  static Future<void> clearBeforeLogout() async {
    if (_instance == null && !Platform.isIOS && !Platform.isAndroid) return;
    try {
      if (_instance case final service?) {
        await service._clearForLogout();
      } else {
        await _clearNative(await SharedPreferences.getInstance());
      }
    } on MissingPluginException {
      return;
    } on Object {
      _instance?._failed('watchUnavailable');
    }
  }

  final SharedPreferences _preferences;

  String vaultScope() {
    final config = Configuration.instance;
    if (config.hasConfiguredAccount()) return 'account:${config.getUserID()}';
    return config.hasOptedForOfflineMode() ? 'offline' : 'none';
  }

  WatchState state = const WatchState();
  String? errorCode;
  int omittedCount = 0;
  bool _available = false;
  bool get isPlatformSupported => _available;
  bool _locked = true;
  bool _foreground = false;
  bool _pendingClear = false;
  int _generation = 0;
  Future<void> _tail = Future.value();
  Timer? _debounce;
  Completer<void>? _resumed;

  Future<void> _start() async {
    _foreground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    Bus.instance.on<SignedOutEvent>().listen((_) {
      if (_pendingClear) _schedule();
    });
    try {
      await _readNative();
      _available = true;
      _events.receiveBroadcastStream().listen(
        (_) => _schedule(),
        onError: (Object _) => _failed('watchUnavailable'),
      );
      Bus.instance.on<CodesUpdatedEvent>().listen((_) => _schedule());
      await refresh();
    } on MissingPluginException {
      _available = false;
      notifyListeners();
    } on Object {
      _failed('watchUnavailable');
    }
  }

  static Future<_Native> _readNative() async {
    final value = await _channel.invokeMapMethod<Object?, Object?>('state');
    return _Native.fromMap(value!);
  }

  // Reads the stored record and watch statuses, lets Rust decide, and hands
  // the result back to the platform to store and offer to the watch.
  Future<bool> _sync(
    Future<rust.WatchPhoneUpdate> Function(_Native native)? operation,
  ) async {
    final native = await _readNative();
    final epoch = native.vaultEpoch;
    if (!native.available || epoch == null) {
      _accept(WatchState(vaultEpoch: epoch));
      return false;
    }
    final rust.WatchPhoneUpdate update;
    try {
      update =
          await (operation ??
              (native) => rust.watchRefresh(
                record: native.record,
                epoch: epoch,
                statuses: native.statuses,
              ))(native);
    } on rust.WatchPhoneError catch (error) {
      throw PlatformException(code: error.name);
    }
    await _channel.invokeMethod<void>('store', {
      'record': update.record,
      'envelope': update.envelope,
      'enrollmentID': update.enrollmentId,
    });
    _accept(
      WatchState(
        phase: WatchPhase.values.byName(update.phase.name),
        enrollmentID: update.enrollmentId,
        requestID: update.requestId,
        vaultEpoch: epoch,
      ),
    );
    return true;
  }

  Future<void> _apply(
    Future<rust.WatchPhoneUpdate> Function(_Native native) operation,
  ) async {
    if (!await _sync(operation)) {
      throw PlatformException(code: 'watchUnavailable');
    }
  }

  void _accept(WatchState next) {
    state = next;
    notifyListeners();
  }

  void _failed(String code) {
    errorCode = code;
    notifyListeners();
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void _schedule() {
    _generation++;
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 150),
      () => unawaited(refresh()),
    );
  }

  void _setLocked(bool locked) {
    _locked = locked;
    _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    _foreground = lifecycle == AppLifecycleState.resumed;
    if (_foreground) {
      _resumed?.complete();
      _resumed = null;
    }
    _schedule();
  }

  Future<void> refresh() => _enqueue(() async {
    if (!_available && !_pendingClear) return;
    try {
      errorCode = null;
      if (_pendingClear) {
        await _clear();
        _pendingClear = false;
        _available = true;
        await _saveScope(vaultScope());
        return;
      }
      await _sync(null);
      if (_locked || !_foreground || state.vaultEpoch == null) return;
      await _reconcile();
      final generation = _generation;
      final scope = vaultScope();
      if (scope == 'none' ||
          !_current(generation, scope) ||
          !state.canPublish) {
        return;
      }
      final id = state.enrollmentID!;
      final epoch = state.vaultEpoch!;
      final codes = await CodeStore.instance.getAllCodes(
        requireCompleteRead: true,
      );
      await _preferences.reload();
      if (!_current(generation, scope) ||
          state.enrollmentID != id ||
          state.vaultEpoch != epoch) {
        return;
      }
      sortAuthCodes(codes, PreferenceService.instance.codeSortKey());
      final snapshot = await rust.watchSnapshot(
        codes: [
          for (final code in codes)
            if (!code.hasError)
              rust.WatchCode(
                id: code.generatedID!.toString(),
                record: code.toOTPAuthUrlFormat(),
              ),
        ],
      );
      await _sync(
        (native) => rust.watchPublish(
          record: native.record,
          epoch: native.vaultEpoch!,
          statuses: native.statuses,
          snapshot: snapshot.data,
          enrollmentId: id,
          vaultEpoch: epoch,
        ),
      );
      omittedCount = snapshot.omitted;
      errorCode = null;
      notifyListeners();
    } on PlatformException catch (error) {
      _failed(error.code);
    } on Object {
      _failed('watchUnavailable');
    }
  });

  bool _current(int generation, String scope) =>
      !_locked &&
      _foreground &&
      generation == _generation &&
      scope == vaultScope();

  Future<void> _saveScope(String scope) async {
    if (!await _preferences.setString(_preferenceKey, scope)) {
      throw StateError('Could not save watch scope.');
    }
  }

  Future<void> _reconcile() async {
    await _preferences.reload();
    final scope = vaultScope();
    if (_preferences.getString(_preferenceKey) == scope) return;
    await _clear();
    await _saveScope(scope);
  }

  static Future<void> _clearNative(SharedPreferences preferences) async {
    Object? preferenceError;
    try {
      if (!await preferences.remove(_preferenceKey)) {
        preferenceError = StateError('Could not clear watch scope.');
      }
    } on Object catch (error) {
      preferenceError = error;
    }
    await _channel.invokeMethod<void>('clear');
    if (preferenceError != null) throw preferenceError;
  }

  Future<void> _clear() async {
    omittedCount = 0;
    await _clearNative(_preferences);
    await _sync(null);
  }

  Future<void> _clearForLogout() {
    _generation++;
    return _enqueue(() async {
      _pendingClear = true;
      try {
        await _clear();
        _pendingClear = false;
      } on MissingPluginException {
        _pendingClear = false;
        rethrow;
      }
    });
  }

  Future<void> approve(WatchState target, String scope) => _enqueue(() async {
    await _prepareChange(target, scope);
    final id = state.requestID;
    if (state.phase != WatchPhase.approval || id == null) {
      throw PlatformException(code: 'wrongEnrollment');
    }
    await _apply(
      (native) => rust.watchApprove(
        record: native.record,
        epoch: native.vaultEpoch!,
        statuses: native.statuses,
        enrollmentId: id,
      ),
    );
    _schedule();
  });

  Future<void> disable(WatchState target, String scope) => _enqueue(() async {
    await _prepareChange(target, scope);
    final id = target.enrollmentID;
    if (id == null) throw PlatformException(code: 'wrongEnrollment');
    await _apply(
      (native) => rust.watchDisable(
        record: native.record,
        epoch: native.vaultEpoch!,
        statuses: native.statuses,
        enrollmentId: id,
      ),
    );
  });

  Future<void> _prepareChange(WatchState target, String scope) async {
    if (!_foreground && !_locked) {
      _resumed ??= Completer<void>();
      await _resumed!.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw PlatformException(code: 'phoneLocked'),
      );
    }
    if (_locked || !_foreground) throw PlatformException(code: 'phoneLocked');
    await _sync(null);
    if (state.phase == WatchPhase.unavailable) {
      throw PlatformException(code: 'watchUnavailable');
    }
    await _reconcile();
    if (_locked || !_foreground) {
      throw PlatformException(code: 'phoneLocked');
    }
    if (scope != vaultScope() ||
        target.vaultEpoch != state.vaultEpoch ||
        target.enrollmentID != state.enrollmentID ||
        target.requestID != state.requestID) {
      throw PlatformException(code: 'wrongEnrollment');
    }
  }
}

class _Native {
  const _Native({
    required this.available,
    required this.vaultEpoch,
    required this.record,
    required this.statuses,
  });

  factory _Native.fromMap(Map<Object?, Object?> value) => _Native(
    available: value['available']! as bool,
    vaultEpoch: value['vaultEpoch'] as String?,
    record: value['record'] as Uint8List?,
    statuses: [
      for (final status in value['statuses']! as List<Object?>)
        if (status case {
          'connected': final bool connected,
          'data': final Uint8List data,
        })
          rust.WatchSeenStatus(connected: connected, data: data),
    ],
  );

  final bool available;
  final String? vaultEpoch;
  final Uint8List? record;
  final List<rust.WatchSeenStatus> statuses;
}
