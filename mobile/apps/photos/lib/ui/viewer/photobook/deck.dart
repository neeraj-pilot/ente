import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:collection/collection.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef Json = Map<String, dynamic>;

ui.Rect frameRect(Json frame, [double scale = 1]) => ui.Rect.fromLTWH(
  scale * (frame['x'] as num),
  scale * (frame['y'] as num),
  scale * (frame['width'] as num),
  scale * (frame['height'] as num),
);

ui.Rect scaledFrame(ui.Rect frame, double edge) =>
    frame.topLeft * (edge / 100) & (frame.size * (edge / 100));

class BookMonth {
  BookMonth(Json data)
    : number = data['number'] as int,
      name = data['name'] as String,
      start = data['start'] as int,
      total = data['total'] as int,
      unused = data['unused'] as int,
      canShrink = data['can_shrink'] as bool,
      days = [
        for (final range in data['days'] as List)
          range == null ? null : (range[0] as int, range[1] as int),
      ];

  final int number, start, total, unused;
  final String name;
  final bool canShrink;
  final List<(int, int)?> days;
  int get count => days.length * 2;
  int get end => start + count;

  String? date(int page, StringsLocalizations s) {
    final range = days[(page - start) ~/ 2];
    if (range == null) return null;
    final (first, last) = range;
    return first == last
        ? s.photobookDay(day: first, month: name)
        : s.photobookDays(first: first, last: last, month: name);
  }
}

class Document {
  Document(this.data);
  factory Document.parse(String reply) {
    final result = jsonDecode(reply) as Json;
    if (result['error'] case final String error) {
      throw PlatformException(code: error);
    }
    return Document(result);
  }

  final Json data;
  late final book = data['book'] as Json;
  late final photos = (book['photos'] as List).cast<Json>();
  late final pages = (book['pages'] as List).cast<Json>();
  late final faces = (data['faces'] as List).cast<int?>();
  late final layouts = (data['variants'] as List).cast<Json>();
  late final unused = (data['unused'] as List)
      .cast<String>()
      .map(int.parse)
      .toList();
  late final placed = <int, int>{
    for (var i = 0; i < pages.length; i++)
      if (!isSpread(i) || pages[i]['source'] == true)
        for (final id in ids(i)) id: i,
  };
  int room(int i) {
    if (i == pages.length - 1 || isSpread(i)) return 0;
    return (i == 0 || opener(i) ? 1 : 4) - slots(i).length;
  }

  bool paired(int i) => i >= 2 && i < pages.length - 2;
  bool get classic => book['year'] != null;
  bool opener(int page) => pages[page]['month'] != null;
  bool isHeading(int page, String field) =>
      page == 0 || (opener(page) && field == 'top');

  late final months = [
    if (classic)
      for (final row in (data['months'] as List? ?? const []).cast<Json>())
        BookMonth(row),
  ];
  late final monthPages = {for (final m in months) m.number: m.count};
  BookMonth? monthAt(int page) =>
      months.firstWhereOrNull((m) => m.start <= page && page < m.end);

  bool canInsert(int page) =>
      pages.length < 100 && (!classic || (monthAt(page)?.count ?? 8) < 8);

  bool canRemove(int page) {
    if (!paired(page)) return false;
    if (!classic) return pages.length > 24;
    final month = monthAt(page);
    return month != null && (month.start != (page & ~1) || month.count == 2);
  }

  ({int? fullMonth, bool bookFull}) pageLimits(Map<int, int> counts) {
    var total = pages.length;
    int? fullMonth;
    for (final MapEntry(key: month, value: photos) in counts.entries) {
      final existing = monthPages[month] ?? 0;
      final added = 2 * ((photos + (existing == 0 ? 3 : 0) + 7) ~/ 8);
      if (existing + added > 8) fullMonth ??= month;
      total += added;
    }
    return (fullMonth: fullMonth, bookFull: pages.length >= 100 || total > 100);
  }

  int get last => faces.length ~/ 2;
  int get focus => data['focus'] as int;
  String get title => book['title'] as String;
  String? get titleField =>
      book['custom_cover_title'] == true ? null : captionFields(0).first;
  int spread(int page) => (faces.indexOf(page) + 1) ~/ 2;
  int pageAt(int spread) => visible(spread).last;
  String label(int i, StringsLocalizations strings) => i == 0
      ? strings.photobookFrontCover
      : i == pages.length - 1
      ? strings.photobookBackCover
      : strings.photobookPageNumber(page: i);
  String spreadLabel(int spread, StringsLocalizations strings) {
    final pair = visible(spread);
    return pair.first == pair.last
        ? label(pair.first, strings)
        : strings.photobookPages(left: pair.first, right: pair.last);
  }

  bool isSpread(int page) => pages[page]['spread'] == true;
  bool canSpread(int page) {
    if (isSpread(page)) return true;
    if (page < 2 || page >= pages.length - 2 || slots(page).length != 1) {
      return false;
    }
    if (opener(page & ~1)) return false;
    final other = page ^ 1;
    return slots(other).isEmpty && pages[other]['center'] == '';
  }

  List<String> captionFields(int page) => isSpread(page)
      ? const []
      : slots(page).isEmpty
      ? const ['center']
      : const ['top', 'bottom'];

  List<Json> layoutsFor(int page) {
    final count = slots(page).length;
    if (count == 0 || isSpread(page)) return const [];
    if (opener(page) &&
        (pages[page]['top'] != '' || pages[page]['bottom'] != '')) {
      return const [];
    }
    return layouts
        .where(
          (layout) =>
              (layout['frames'] as List).length == count &&
              (page == 0 || opener(page) || layout['cover_only'] == false),
        )
        .toList();
  }

  List<Json> slots(int i) => (pages[i]['slots'] as List).cast<Json>();
  int photoId(Json slot) =>
      int.parse(photos[slot['photo'] as int]['id'] as String);
  Iterable<int> ids(int i) => slots(i).map(photoId);

  List<ui.Rect> frames(int page) {
    if (isSpread(page)) {
      return [ui.Rect.fromLTWH(page.isEven ? 0 : -100, 0, 200, 100)];
    }
    if (slots(page).isEmpty) return const [];
    final layout = layouts.firstWhere((v) => v['key'] == pages[page]['layout']);
    return (layout['frames'] as List).cast<Json>().map(frameRect).toList();
  }

  Iterable<int?> facesAt(int spread) =>
      spread == 0 ? faces.take(1) : faces.skip(spread * 2 - 1).take(2);

  Iterable<int> visible(int spread) =>
      spread < 0 ? const [] : facesAt(spread).whereType<int>();

  Iterable<int> near(int center) sync* {
    for (int delta = 0; delta <= last; delta++) {
      for (final side in [center + delta, if (delta > 0) center - delta]) {
        if (side < 0 || side > last) continue;
        yield* visible(side);
      }
    }
  }
}

class Texture {
  Texture(this.image, {required this.fullBleed});
  final bool fullBleed;
  final ui.Image image;
  ui.ImageShader? _shader;
  late final paint = ui.Paint()
    ..shader = (_shader = ui.ImageShader(
      image,
      ui.TileMode.clamp,
      ui.TileMode.clamp,
      Float64List.fromList([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]),
      filterQuality: ui.FilterQuality.low,
    ));
  Texture clone() => Texture(image.clone(), fullBleed: fullBleed);

  void dispose() {
    _shader?.dispose();
    image.dispose();
  }
}

abstract class Deck extends ChangeNotifier {
  Future<ui.Image?> render(int page, int size);

  late Document doc;
  final _zoomed = <int, Texture>{};
  final _sharp = <int, Texture>{};
  final _small = <int, Texture>{};
  late final Map<int, Texture> pages = CombinedMapView([
    _zoomed,
    _sharp,
    _small,
  ]);
  final _tiles = <int, ValueNotifier<ui.Image?>>{};
  ValueListenable<ui.Image?> tile(int page) =>
      _tiles.putIfAbsent(page, () => ValueNotifier(pages[page]?.image));

  final _pendingRefresh = <int, Object>{};
  int center = 0;
  int? _focusedPage;
  bool _reading = false;
  bool _highResolution = false;

  set highResolution(bool enabled) {
    if (enabled == _highResolution) return;
    _highResolution = enabled;
    if (enabled) {
      unawaited(_pump());
    } else {
      for (final page in _zoomed.keys) {
        _zoomed[page]!.dispose();
        _tiles[page]?.value = _sharp[page]?.image;
      }
      _zoomed.clear();
    }
  }

  bool get reading => _reading;
  int? _preview;
  VoidCallback? _onReady;

  void preview(int? spread, [VoidCallback? onReady]) {
    _preview = spread;
    _onReady = onReady;
    if (spread == null) return;
    if (doc.visible(spread).every(pages.containsKey)) {
      preview(null);
      onReady?.call();
    } else {
      unawaited(_pump());
    }
  }

  set reading(bool reading) {
    _reading = reading;
    unawaited(_pump());
  }

  void enlarge(int? page) {
    if (page == _focusedPage) return;
    _focusedPage = page;
    unawaited(_pump());
  }

  bool _busy = false;
  bool _closed = false;
  bool get isClosed => _closed;
  Completer<void>? _focusedReady;

  Future<void> waitForFocusedPage() async {
    final page = _focusedPage;
    if (page == null || !_busy) return;
    if (_sharp.containsKey(page) && !_pendingRefresh.containsKey(page)) return;
    await (_focusedReady ??= Completer<void>()).future;
  }

  void _finishFocus() {
    _focusedReady?.complete();
    _focusedReady = null;
  }

  void accept(Document next) {
    if (pages.isNotEmpty) _reusePages(next);
    preview(null);
    doc = next;
    if (_focusedPage != null) _focusedPage = doc.focus;
    focus(doc.spread(doc.focus), force: true);
  }

  List<Object> _key(Document book, int i) => [
    book.pages[i],
    book.ids(i).toList(),
    i == 0,
    i == book.pages.length - 1,
    book.isSpread(i) && i.isOdd,
  ];

  void _reusePages(Document next) {
    const equality = DeepCollectionEquality();
    final old = HashMap<List<Object>, int>(
      equals: equality.equals,
      hashCode: equality.hash,
    );
    final keys = {for (final i in pages.keys) i: _key(doc, i)};
    for (final entry in keys.entries) {
      if (!_pendingRefresh.containsKey(entry.key)) old[entry.value] = entry.key;
    }
    final changes = <int, int?>{};
    for (var i = 0; i < next.pages.length; i++) {
      final updated = _key(next, i);
      if (!equality.equals(keys[i], updated)) changes[i] = old[updated];
    }
    for (final i in keys.keys.where((i) => i >= next.pages.length)) {
      changes[i] = null;
    }
    void remap(Map<int, Texture> cache, {required bool sharp}) {
      final before = Map.of(cache);
      for (final entry in changes.entries) {
        final i = entry.key;
        if (sharp &&
            entry.value == null &&
            i < next.pages.length &&
            cache.containsKey(i)) {
          _pendingRefresh[i] = Object();
          continue;
        }
        if (sharp) _pendingRefresh.remove(i);
        cache.remove(i);
        if (before[entry.value] case final image?) cache[i] = image.clone();
      }
      for (final i in changes.keys) {
        if (cache[i] != before[i]) before[i]?.dispose();
      }
    }

    remap(_small, sharp: false);
    remap(_sharp, sharp: true);
    for (final i in changes.keys) {
      _tiles[i]?.value = pages[i]?.image;
    }
  }

  void refresh(int id) {
    for (final i in doc.near(center)) {
      if (doc.ids(i).contains(id)) _pendingRefresh[i] = Object();
    }
    _pump();
  }

  int _size(int page) {
    if (_reading && doc.spread(page) == center) {
      if (_highResolution &&
          _sharp[page]?.image.width == 1440 &&
          !_pendingRefresh.containsKey(page)) {
        return 2160;
      }
      return 1440;
    }
    if (page == _focusedPage) return 1440;
    if ((doc.spread(page) - center).abs() > 1) return 0;
    return page == 0 || page == doc.pages.length - 1 ? 768 : 600;
  }

  void focus(int spread, {bool force = false}) {
    if (!force && center == spread) return;
    highResolution = false;
    center = spread;
    for (final page in _sharp.keys.toList()) {
      final distance = (doc.spread(page) - center).abs();
      if (distance > (_sharp[page]!.image.width > 768 ? 1 : 2)) {
        _sharp.remove(page)!.dispose();
        _pendingRefresh.remove(page);
        _tiles[page]?.value = _small[page]?.image;
      }
    }
    _pump();
  }

  Future<void> _pump() async {
    if (_busy || _closed) return;
    _busy = true;
    final failed = <(int, int)>{};
    bool needsSharp(int i) {
      final size = _size(i);
      final width = pages[i]?.image.width ?? 0;
      return size > 0 &&
          !failed.contains((i, size)) &&
          (_pendingRefresh.containsKey(i) ||
              width < size ||
              (!_reading && width > size));
    }

    bool needsSmall(int i) =>
        !_small.containsKey(i) && !failed.contains((i, 144));
    try {
      while (!_closed) {
        final destination = _preview;
        final pending = destination == null
            ? null
            : doc
                  .visible(destination)
                  .firstWhereOrNull(
                    (i) => !_sharp.containsKey(i) && needsSmall(i),
                  );
        if (pending == null && _onReady != null) {
          final ready = _onReady!;
          preview(null);
          ready();
          continue;
        }
        final focused = _focusedPage;
        final renderFocus = focused != null && needsSharp(focused);
        if (!renderFocus) _finishFocus();
        final current = renderFocus
            ? focused
            : doc.visible(center).firstWhereOrNull(needsSharp);
        final sharp =
            current ??
            (pending == null
                ? doc
                      .visible(center + 1)
                      .followedBy(doc.visible(center - 1))
                      .firstWhereOrNull(needsSharp)
                : null);
        final page =
            sharp ?? pending ?? doc.near(center).firstWhereOrNull(needsSmall);
        if (page == null) break;
        final size = sharp != null ? _size(page) : 144;
        final refresh = _pendingRefresh[page];
        final source = doc;
        final image = await render(page, size);
        if (_closed) {
          image?.dispose();
          break;
        }
        if (source != doc) {
          failed.clear();
          if (page >= doc.pages.length ||
              !const DeepCollectionEquality().equals(
                _key(source, page),
                _key(doc, page),
              )) {
            image?.dispose();
            continue;
          }
        }
        if (image == null ||
            (sharp != null &&
                (_pendingRefresh[page] != refresh || size != _size(page)))) {
          if (image == null) failed.add((page, size));
          image?.dispose();
          continue;
        }
        if (sharp != null) {
          _pendingRefresh.remove(page);
          _zoomed.remove(page)?.dispose();
        }
        final cache = switch (size) {
          144 => _small,
          2160 => _zoomed,
          _ => _sharp,
        };
        cache[page]?.dispose();
        cache[page] = Texture(
          image,
          fullBleed: doc.pages[page]['layout'] == '1-full',
        );
        if (sharp != null || !_sharp.containsKey(page)) {
          _tiles[page]?.value = image;
          if ((doc.spread(page) - center).abs() <= 1) notifyListeners();
        }
      }
    } finally {
      _busy = false;
      _finishFocus();
    }
  }

  @override
  void dispose() {
    _closed = true;
    for (final tile in _tiles.values) {
      tile.dispose();
    }
    for (final page in [
      ..._zoomed.values,
      ..._sharp.values,
      ..._small.values,
    ]) {
      page.dispose();
    }
    super.dispose();
  }
}
