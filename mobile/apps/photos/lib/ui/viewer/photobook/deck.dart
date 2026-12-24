import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef Json = Map<String, dynamic>;

ui.Rect frameRect(Json frame, [double scale = 1]) => ui.Rect.fromLTWH(
  scale * (frame['x'] as num),
  scale * (frame['y'] as num),
  scale * (frame['width'] as num),
  scale * (frame['height'] as num),
);

class Document {
  Document(this.data);
  factory Document.parse(String reply) {
    final result = jsonDecode(reply) as Json;
    if (result['error'] case final String error) {
      throw PlatformException(
        code: error,
        message: switch (error) {
          'Title' => 'Use up to 150 characters without emoji.',
          'Required' => 'A book needs at least 24 pages.',
          'Spread' => 'Use one photo next to an empty page.',
          _ => 'Couldn’t complete this action ($error).',
        },
      );
    }
    return Document(result);
  }

  final Json data;
  late final book = data['book'] as Json;
  late final photos = (book['photos'] as List).cast<Json>();
  late final pages = (book['pages'] as List).cast<Json>();
  late final faces = (data['faces'] as List).cast<int?>();
  late final layouts = (data['variants'] as List).cast<Json>();
  int get last => faces.length ~/ 2;
  int get focus => data['focus'] as int;
  String get title => book['title'] as String;
  int spread(int page) => (faces.indexOf(page) + 1) ~/ 2;
  String label(int i) => i == 0
      ? 'Front cover'
      : i == pages.length - 1
      ? 'Back cover'
      : 'Page $i';
  List<Json> slots(int i) => (pages[i]['slots'] as List).cast<Json>();
  int photoId(Json slot) =>
      int.parse(photos[slot['photo'] as int]['id'] as String);
  Iterable<int> ids(int i) => slots(i).map(photoId);

  List<ui.Rect> frames(int page) {
    if (pages[page]['spread'] == true) {
      return [ui.Rect.fromLTWH(page.isEven ? 0 : -100, 0, 200, 100)];
    }
    final layout = layouts.firstWhere((v) => v['key'] == pages[page]['layout']);
    return (layout['frames'] as List).cast<Json>().map(frameRect).toList();
  }

  Iterable<int> visible(int spread) sync* {
    for (final i in [spread * 2 - 1, spread * 2]) {
      if (i >= 0 && i < faces.length && faces[i] != null) yield faces[i]!;
    }
  }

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
  Texture(this.image);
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
  void dispose() {
    _shader?.dispose();
    image.dispose();
  }
}

abstract class Deck extends ChangeNotifier {
  Future<ui.Image?> render(int page, int size);

  late Document doc;
  final pages = <int, Texture>{};
  final _tiles = <int, ValueNotifier<ui.Image?>>{};
  ValueListenable<ui.Image?> tile(int page) {
    final value = _tiles.putIfAbsent(
      page,
      () => ValueNotifier(pages[page]?.image),
    );
    if (value.value == null) unawaited(_pump());
    return value;
  }

  void _evict(int page) {
    _tiles[page]?.value = null;
    pages.remove(page)?.dispose();
  }

  final _invalid = <int>{};
  int center = 0;
  bool _busy = false;
  bool _closed = false;
  bool get isClosed => _closed;
  int _revision = 0;

  void accept(Document next) {
    for (final i in pages.keys.toList()) {
      if (i >= next.pages.length ||
          (i == doc.pages.length - 1) != (i == next.pages.length - 1) ||
          !const DeepCollectionEquality().equals(doc.pages[i], next.pages[i])) {
        _evict(i);
      }
    }
    doc = next;
    _revision++;
    focus(doc.spread(doc.focus), force: true);
  }

  void refresh(int id) {
    for (final i in doc.near(center)) {
      if (doc.ids(i).contains(id)) _invalid.add(i);
    }
    _pump();
  }

  int _size(int page) {
    if ((doc.spread(page) - center).abs() > 1) {
      return _tiles.containsKey(page) ? 144 : 0;
    }
    return page == 0 || page == doc.pages.length - 1 ? 768 : 600;
  }

  void focus(int spread, {bool force = false}) {
    if (!force && center == spread) return;
    center = spread;
    for (final page in pages.keys.toList()) {
      if ((doc.spread(page) - center).abs() > 2 &&
          pages[page]!.image.width > 144) {
        _evict(page);
      }
    }
    _pump();
  }

  Future<void> _pump() async {
    if (_busy || _closed) return;
    _busy = true;
    final failed = <int>{};
    try {
      while (!_closed) {
        final page = doc.near(center).where((i) {
          if (failed.contains(i)) return false;
          final size = _size(i);
          return size > 0 &&
              (_invalid.contains(i) || (pages[i]?.image.width ?? 0) < size);
        }).firstOrNull;
        if (page == null) break;
        final size = _size(page);
        _invalid.remove(page);
        final revision = _revision;
        final image = await render(page, size);
        bool expired() =>
            _closed ||
            revision != _revision ||
            _invalid.contains(page) ||
            size > _size(page);
        if (revision != _revision) failed.clear();
        if (expired()) {
          image?.dispose();
          continue;
        }
        if (image == null) {
          failed.add(page);
          continue;
        }
        pages[page]?.dispose();
        pages[page] = Texture(image);
        _tiles[page]?.value = image;
        if ((doc.spread(page) - center).abs() <= 1) notifyListeners();
      }
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _closed = true;
    for (final tile in _tiles.values) {
      tile.dispose();
    }
    for (final page in pages.values) {
      page.dispose();
    }
    super.dispose();
  }
}
