import "dart:async";
import "dart:io";

import "package:material_ui/material_ui.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/src/rust/api/photobook_api.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";
import "package:photos/ui/viewer/photobook/print_session.dart";

const deliveryCountries = [
  "AU",
  "AT",
  "BE",
  "CA",
  "CZ",
  "DK",
  "FI",
  "FR",
  "DE",
  "HK",
  "IE",
  "IL",
  "IT",
  "JP",
  "MY",
  "NL",
  "NZ",
  "NO",
  "PL",
  "PT",
  "SG",
  "ES",
  "SE",
  "CH",
  "GB",
  "US",
];

enum Delivery { choose, checking, available, unavailable, failed }

enum PrintStage {
  review,
  preparing,
  uploading,
  opening,
  paymentReady,
  opened,
  sharing,
  pdfReady,
  failed,
}

typedef PrintTarget = ({int page, int? slot});

class BookOrder extends ChangeNotifier with WidgetsBindingObserver {
  BookOrder(this.deck, this.settings) : book = deck.doc {
    final region =
        settings.photobookCountry ??
        WidgetsBinding.instance.platformDispatcher.locale.countryCode;
    country = deliveryCountries.contains(region) ? region : null;
    WidgetsBinding.instance.addObserver(this);
  }

  final AlbumDeck deck;
  final LocalSettings settings;
  final Document book;
  late final checks = book.data["print_check"] as Json;
  late final empty = (checks["empty"] as List).cast<int>();
  late final soft = _targets("soft");
  late final missing = _targets("missing");
  List<PrintTarget> _targets(String key) => [
    for (final pair in (checks[key] as List).cast<List>())
      (page: pair.first as int, slot: pair.last as int),
  ];

  String? country;
  String get amount {
    final region =
        country ??
        WidgetsBinding.instance.platformDispatcher.locale.countryCode ??
        "";
    final symbol = switch (photobookCurrency(country: region)) {
      "EUR" => "€",
      _ => region == "US" ? r"$" : r"US$",
    };
    return "$symbol${book.data["price"]}";
  }

  Delivery delivery = Delivery.choose;
  PrintStage stage = PrintStage.review;
  PrintError? error;
  PrintTarget? unavailable;
  int page = 1;
  int percent = 0;
  bool sheetOpen = false;
  bool cancelling = false;
  bool copyFailed = false;
  bool _closed = false;
  bool _ready = false;
  bool _resultSeen = false;
  bool _started = false;
  Uri? _checkout;
  Rect? _shareOrigin;
  PrintSession? _session;
  Completer<void>? _foreground;
  Future<void> Function()? dismissLeavePrompt;

  bool get canOrder => delivery == Delivery.available && missing.isEmpty;
  bool get canShareCopy => !exporting && !running && _ready && _session!.hasPdf;
  bool get openingFailed => _checkout != null;
  bool get pdfFailed => stage == PrintStage.failed && (exporting || !_ready);
  bool get sharingFailed => exporting && _ready;
  bool get exporting => _shareOrigin != null;
  bool get running => switch (stage) {
    PrintStage.preparing ||
    PrintStage.uploading ||
    PrintStage.opening ||
    PrintStage.sharing => true,
    _ => false,
  };
  bool get hasUnseenResult =>
      !_resultSeen &&
      switch (stage) {
        PrintStage.pdfReady ||
        PrintStage.paymentReady ||
        PrintStage.failed => true,
        _ => false,
      };
  bool get showJob => running || hasUnseenResult;
  bool get resumable =>
      _started && percent < 100 && error == PrintError.network;
  double get progress => switch (stage) {
    PrintStage.preparing => page / book.pages.length,
    PrintStage.uploading => percent / 100,
    _ => 1,
  };

  PrintSession createSession() => PrintSession(deck);

  void _discard() {
    final previous = _session;
    _session = null;
    if (previous != null) unawaited(previous.close());
    _ready = _started = copyFailed = false;
    _checkout = null;
    percent = 0;
    delivery = Delivery.choose;
  }

  void chooseCountry(String code) {
    country = code;
    unawaited(settings.setPhotobookCountry(code));
    unawaited(checkDelivery());
  }

  Future<void> checkDelivery() async {
    final value = country;
    if (running || _started || value == null) return;
    _discard();
    error = null;
    delivery = Delivery.checking;
    final session = _session = createSession();
    notifyListeners();
    try {
      final available = await session.checkDelivery(value);
      if (session != _session) return;
      delivery = available ? Delivery.available : Delivery.unavailable;
    } catch (e) {
      if (session != _session) return;
      error = e is PrintError ? e : null;
      delivery = Delivery.failed;
    }
    notifyListeners();
  }

  void _set(PrintStage value) {
    stage = value;
    if (!_closed) notifyListeners();
  }

  void cancel() {
    if (!running || cancelling) return;
    cancelling = true;
    _session?.stop();
    _resume();
    if (!_closed) notifyListeners();
  }

  void reset() {
    _discard();
    error = null;
    unavailable = null;
    _shareOrigin = null;
    _set(PrintStage.review);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _resume();
  }

  void _resume() {
    _foreground?.complete();
    _foreground = null;
  }

  bool get _inPreview => deck.reading && !sheetOpen;

  Future<bool> _canLaunch() async {
    if (_inPreview) return false;
    await dismissLeavePrompt?.call();
    if (!cancelling &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      _foreground = Completer<void>();
      await _foreground!.future;
    }
    return !_inPreview;
  }

  void markResultSeen() {
    if (_closed || !hasUnseenResult) return;
    _resultSeen = true;
    notifyListeners();
  }

  void show({Rect? shareOrigin}) {
    if (shareOrigin != null) {
      unawaited(share(shareOrigin));
      return;
    }
    if (exporting && !running && !hasUnseenResult) reset();
    if (stage == PrintStage.review && delivery != Delivery.checking) {
      unawaited(checkDelivery());
    }
  }

  Future<void> share(Rect origin) {
    if (running) return Future.value();
    if (delivery == Delivery.checking || delivery == Delivery.failed) {
      _discard();
    }
    _shareOrigin = origin;
    return run();
  }

  Future<bool> _share(PrintSession session, Rect origin) async {
    _set(PrintStage.sharing);
    final launch = await _canLaunch();
    session.checkActive();
    if (!launch) return true;
    final shown = await session.share(origin);
    if (shown) _resultSeen = true;
    return shown;
  }

  Future<void> shareCopy(Rect origin) async {
    if (!canShareCopy) return;
    final previous = stage;
    try {
      copyFailed = !await _share(_session!, origin);
    } catch (_) {
      copyFailed = true;
    } finally {
      _finish(previous);
    }
  }

  Future<void> retry() async {
    if (!exporting && delivery != Delivery.available) {
      _set(PrintStage.review);
      final destination = country;
      await checkDelivery();
      if (_closed || country != destination || delivery != Delivery.available) {
        return;
      }
    }
    await run();
  }

  Future<void> run() async {
    if (running || _closed) return;
    if (!exporting && !canOrder) return;
    final session = _session ??= createSession();
    _resultSeen = false;
    error = null;
    unavailable = null;
    copyFailed = false;
    final keepAwake = !_ready || (!exporting && percent < 100);
    if (keepAwake) session.keepAwake(true);
    var result = PrintStage.failed;
    try {
      if (!_ready) {
        page = 1;
        _set(PrintStage.preparing);
        await session.generate((index) {
          page = index;
          _set(PrintStage.preparing);
        });
        session.checkActive();
        _ready = true;
      }
      if (_shareOrigin case final origin?) {
        if (await _share(session, origin)) result = PrintStage.pdfReady;
      } else {
        while (percent < 100) {
          _started = true;
          _set(PrintStage.uploading);
          percent = await session.uploadNext();
          session.checkActive();
        }
        _set(PrintStage.opening);
        _checkout ??= await session.checkout();
        session.checkActive();
        final launch = await _canLaunch();
        session.checkActive();
        if (!launch) {
          result = PrintStage.paymentReady;
        } else if (await session.open(_checkout!)) {
          result = PrintStage.opened;
        }
      }
    } on MissingOriginal catch (e) {
      unavailable = (page: e.page, slot: e.slot);
    } on PrintError catch (e) {
      error = e;
      if (e == PrintError.expired) percent = 0;
      if (percent < 100 && e != PrintError.network) {
        _started = false;
        percent = 0;
      }
      if (e == PrintError.cancelled) cancelling = true;
    } on FileSystemException {
      error = PrintError.storage;
    } catch (_) {
      error = null;
    } finally {
      if (keepAwake) session.keepAwake(false);
      _finish(result);
    }
  }

  void _finish(PrintStage result) {
    unawaited(dismissLeavePrompt?.call());
    if (_closed || cancelling) {
      cancelling = false;
      reset();
    } else {
      if (!_ready) _discard();
      _set(result);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _closed = true;
    if (running) {
      cancel();
    } else {
      _discard();
    }
    super.dispose();
  }
}
