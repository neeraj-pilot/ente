import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photos/src/rust/api/photobook_api.dart';
import 'package:photos/ui/viewer/photobook/deck.dart';
import 'package:photos/ui/viewer/photobook/motion.dart';

const foldWidth = .12;
const pageFold = LinearGradient(
  colors: [Color(0x360f0902), Color(0x100f0902), Color(0x000f0902)],
  stops: [0, .32, 1],
);

const _segments = 64;

class _Mesh {
  static const count = (_segments + 1) * 4;
  final xy = Float32List(count);
  final colors = Int32List(count ~/ 2);
  final uv = Float32List(count);

  void draw(
    Canvas canvas,
    Deck deck,
    int front,
    double progress,
    double grip,
    double width,
  ) {
    final (ribs, pivot) = photobookTurn(progress: progress, grip: grip);
    final split = pivot.toInt();
    for (int i = 0; i <= _segments; i++) {
      final j = 4 * i;
      xy[j] = xy[j + 2] = ribs[j] * width;
      xy[j + 1] = ribs[j + 1] * width;
      xy[j + 3] = ribs[j + 2] * width;
      final shade = (255 * ribs[j + 3]).round();
      colors[i * 2] = colors[i * 2 + 1] = 0xff000000 | shade * 0x010101;
    }
    side(canvas, deck, front, 0, split, false);
    side(canvas, deck, front + 1, split, _segments, true);
  }

  void side(
    Canvas canvas,
    Deck deck,
    int face,
    int start,
    int end,
    bool reverse,
  ) {
    if (start >= end) return;
    final texture = deck.pages[deck.doc.faces[face]];
    final pixels = texture?.image.width.toDouble() ?? 1;
    for (int i = start; i <= end; i++) {
      final x = i * pixels / _segments;
      uv[4 * i] = uv[4 * i + 2] = reverse ? pixels - x : x;
      uv[4 * i + 3] = pixels;
    }
    final mesh = ui.Vertices.raw(
      ui.VertexMode.triangleStrip,
      Float32List.sublistView(xy, 4 * start, 4 * (end + 1)),
      textureCoordinates: Float32List.sublistView(uv, 4 * start, 4 * (end + 1)),
      colors: Int32List.sublistView(colors, 2 * start, 2 * (end + 1)),
    );
    canvas.drawVertices(
      mesh,
      BlendMode.modulate,
      texture?.paint ?? (Paint()..color = Colors.white),
    );
    mesh.dispose();
  }
}

class BookZoom {
  const BookZoom([this.scale = 1, this.offset = Offset.zero]);

  final double scale;
  final Offset offset;

  BookZoom move(
    Size viewport,
    Size book,
    Offset from,
    Offset to,
    double factor,
  ) {
    final next = (scale * factor).clamp(1.0, 4.0);
    final pan = to + (offset - from) * (next / scale);
    final dx = math.max(0.0, (book.width * next - viewport.width) / 2);
    final dy = math.max(0.0, (book.height * next - viewport.height) / 2);
    return BookZoom(next, Offset(pan.dx.clamp(-dx, dx), pan.dy.clamp(-dy, dy)));
  }
}

class TurnController extends ChangeNotifier {
  TurnController(
    this.deck,
    TickerProvider vsync,
    this.onSelect,
    this.onTap, {
    this.onTurn,
  }) {
    ticker = vsync.createTicker(_tick);
    bookOpacity = AnimationController(
      vsync: vsync,
      value: 1,
      duration: const Duration(milliseconds: 120),
    );
    preview = AnimationController(
      vsync: vsync,
      duration: const Duration(milliseconds: 250),
    )..addListener(notifyListeners);
    deck.addListener(notifyListeners);
  }
  final Deck deck;
  final stageKey = GlobalKey();
  final ValueChanged<int> onSelect;
  final ValueChanged<int> onTap;
  final VoidCallback? onTurn;
  final mesh = _Mesh();
  final fold = pageFold.createShader(const Rect.fromLTWH(0, 0, 1, 1));
  final shadow = ui.Gradient.linear(Offset.zero, const Offset(1, 0), const [
    Color(0xff0d0904),
    Color(0x000d0904),
  ]);
  late final Ticker ticker;
  late final AnimationController bookOpacity;
  late final AnimationController preview;
  int? _beforeTitle;

  bool get _reduced => WidgetsBinding
      .instance
      .platformDispatcher
      .accessibilityFeatures
      .disableAnimations;

  Future<void> setPreview(bool reading) async {
    if (!reading) resetZoom();
    if (reading) deck.reading = true;
    if (_reduced) {
      preview.value = reading ? 1 : 0;
    } else if (reading) {
      await preview.forward();
    } else {
      await preview.reverse();
    }
    if (!reading) deck.reading = false;
  }

  Future<void> openTitle(int page) {
    if (ticker.isActive || _pointer != null) jump(deck.doc.spread(page));
    _beforeTitle = page;
    return _visit(0);
  }

  Future<void> closeTitle() {
    final page = _beforeTitle!;
    _beforeTitle = null;
    return _visit(page);
  }

  Future<void> _visit(int page) async {
    final spread = deck.doc.spread(page);
    if (position == spread) return;
    final ready = Completer<void>();
    deck.preview(spread, ready.complete);
    await ready.future;
    if (deck.isClosed) return;
    final animate = !_reduced;
    if (animate) await bookOpacity.reverse();
    if (deck.isClosed) return;
    onSelect(page);
    if (animate) await bookOpacity.forward();
  }

  final _touches = <int, Offset>{};
  late ({BookZoom zoom, Offset focus, double span}) _pinch;
  BookZoom magnification = const BookZoom();
  ({double scale, int? spread})? _settling;
  Size _viewport = Size.zero;
  double _pixelRatio = 1;
  bool _landscape = false;

  void layout(Size size, double pixelRatio, {required bool landscape}) {
    _landscape = landscape;
    if (size != _viewport) resetZoom(repaint: false);
    _viewport = size;
    _pixelRatio = pixelRatio;
  }

  void resetZoom({bool repaint = true}) {
    if (_touches.isNotEmpty) _pointer = null;
    if (_settling != null) ticker.stop();
    _settling = null;
    _touches.clear();
    if (magnification.scale == 1) return;
    magnification = const BookZoom();
    deck.highResolution = false;
    if (repaint) notifyListeners();
  }

  void settleZoom({int? thenTurnTo}) {
    if (_reduced || magnification.scale == 1) {
      resetZoom();
      if (thenTurnTo != null) _animate(thenTurnTo, 0);
      return;
    }
    _pointer = null;
    _touches.clear();
    _settling = (
      scale: _settling?.scale ?? magnification.scale,
      spread: thenTurnTo,
    );
    if (!ticker.isActive) ticker.start();
  }

  void _startPinch() {
    final a = _touches.values.first, b = _touches.values.last;
    _pinch = (zoom: magnification, focus: (a + b) / 2, span: (a - b).distance);
  }

  void _magnify(BookZoom start, Offset before, Offset after, double factor) {
    final width = widthAt(_viewport, coverShift);
    final book = Size(width * (2 - coverShift.abs()), width);
    final origin = _viewport.center(Offset.zero);
    magnification = start.move(
      _viewport,
      book,
      before - origin,
      after - origin,
      factor,
    );
    if (magnification.scale == 1) {
      deck.highResolution = false;
    } else if (width * magnification.scale * _pixelRatio > 1440) {
      deck.highResolution = true;
    }
    notifyListeners();
  }

  double position = 0, grip = 0;
  double _start = 0, _speed = 0;
  final target = ValueNotifier<int>(0);
  Offset _down = Offset.zero;
  VelocityTracker? _tracker;
  int? _pointer;
  double _drag = 0;
  double _previous = 0;
  final _timing = DragTiming();
  int get last => deck.doc.last;
  double get zoom => Curves.easeInOutCubic.transform(preview.value);

  double edge(Size size) => widthAt(size, 0);

  double normalWidth(Size size, double shift) {
    final edge = math.min(size.width * .45, size.height * .76);
    return math.min(edge * (1 + .49 * shift.abs()), size.height * .78);
  }

  double widthAt(Size size, double shift) {
    final full = math.min((size.width - 16) / (2 - shift.abs()), size.height);
    return _landscape
        ? full
        : ui.lerpDouble(normalWidth(size, shift), full, zoom)!;
  }

  double get coverShift =>
      math.max(0.0, position - last + 1) - math.max(0.0, 1 - position);

  ({Rect page, Rect? clip}) pagePosition(int page) {
    final stage = stageKey.currentContext!.findRenderObject()! as RenderBox;
    final origin = stage.localToGlobal(Offset.zero);
    return (
      page: pageRect(page, stage.size).shift(origin),
      clip: magnification.scale > 1 ? origin & stage.size : null,
    );
  }

  Rect pageRect(int page, Size size) {
    final spread = deck.doc.spread(page);
    final cover = spread == 0 || spread == last;
    final width = widthAt(size, cover ? 1 : 0) * magnification.scale;
    final offset = cover ? 0.0 : (page.isEven ? -.5 : .5) * width;
    return Rect.fromCenter(
      center: size.center(magnification.offset) + Offset(offset, 0),
      width: width,
      height: width,
    );
  }

  void jump(int spread) {
    if (spread != position || _settling != null) resetZoom(repaint: false);
    deck.preview(null);
    ticker.stop();
    _pointer = null;
    grip = 0;
    target.value = spread;
    position = spread.toDouble();
    deck.focus(spread);
    notifyListeners();
  }

  void step(int delta) {
    if (_pointer != null) return;
    deck.preview(null);
    grip = 0;
    final from = _settling?.spread ?? target.value;
    settleZoom(thenTurnTo: (from + delta).clamp(0, last));
  }

  void _animate(int spread, double speed, {bool cancelled = false}) {
    ticker.stop();
    final previous = target.value;
    target.value = spread.clamp(0, last);
    _start = position;
    _speed = speed;
    if (_start == target.value || _reduced) {
      jump(target.value);
      onSelect(deck.doc.pageAt(target.value));
    } else {
      ticker.start();
      if (!cancelled && previous != target.value) onTurn?.call();
    }
  }

  void _tick(Duration elapsed) {
    if (_settling case final start?) {
      final t = (elapsed.inMicroseconds / 150000).clamp(0.0, 1.0);
      if (t == 1) {
        resetZoom();
        if (start.spread case final spread?) _animate(spread, 0);
      } else {
        final scale = ui.lerpDouble(
          start.scale,
          1,
          Curves.easeOut.transform(t),
        )!;
        _magnify(
          magnification,
          _viewport.center(Offset.zero),
          _viewport.center(Offset.zero),
          scale / magnification.scale,
        );
      }
      return;
    }
    if (_pointer != null) {
      final fraction = _timing.sample(
        SchedulerBinding.instance.currentSystemFrameTimeStamp,
      );
      final double next = (_drag + (_drag - _previous) * fraction).clamp(
        math.max(0.0, _start.ceilToDouble() - 1),
        math.min(last.toDouble(), _start.floorToDouble() + 1),
      );
      if (_timing.idle) ticker.stop();
      if (next != position) {
        position = next;
        notifyListeners();
      }
      return;
    }
    position = photobookSettle(
      from: _start,
      target: target.value.toDouble(),
      velocity: _speed,
      seconds: elapsed.inMicroseconds / 1e6,
    ).clamp(0.0, last.toDouble());
    deck.focus(position.round());
    notifyListeners();
    if (position == target.value) {
      ticker.stop();
      onSelect(deck.doc.pageAt(target.value));
    }
  }

  void down(PointerDownEvent event, Size size) {
    deck.preview(null);
    if (preview.isCompleted) {
      _settling = null;
      _touches[event.pointer] = event.localPosition;
      if (_touches.length > 1) {
        if (_touches.length == 2) _startPinch();
        ticker.stop();
        _pointer = null;
        position = _start.roundToDouble();
        target.value = position.toInt();
        deck.focus(target.value);
        notifyListeners();
        return;
      }
    }
    if (_pointer != null) return;
    _pointer = event.pointer;
    _down = event.localPosition;
    if (!ticker.isActive) {
      grip = ((_down.dy - size.height / 2) * 2 / edge(size)).clamp(-1.0, 1.0);
    }
    ticker.stop();
    _start = _drag = position;
    _timing.start(event.timeStamp);
    _tracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void move(PointerMoveEvent event, Size size) {
    if (_touches[event.pointer] case final previous?) {
      final point = event.localPosition;
      _touches[event.pointer] = point;
      if (_touches.length > 2) return;
      if (_touches.length == 2) {
        if (_pinch.span == 0) return _startPinch();
        final a = _touches.values.first, b = _touches.values.last;
        _magnify(
          _pinch.zoom,
          _pinch.focus,
          (a + b) / 2,
          (a - b).distance / _pinch.span,
        );
        return;
      }
      if (magnification.scale > 1 || _pointer == null) {
        if ((point - _down).distance >= 7) _pointer = null;
        _magnify(magnification, previous, point, 1);
        return;
      }
    }
    if (event.pointer != _pointer) return;
    _tracker!.addPosition(event.timeStamp, event.position);
    _previous = _drag;
    _timing.move(event.timeStamp);
    _drag = (_start - (event.localPosition.dx - _down.dx) / (1.58 * edge(size)))
        .clamp(
          math.max(0.0, _start.ceilToDouble() - 1),
          math.min(last.toDouble(), _start.floorToDouble() + 1),
        );
    if (!ticker.isActive) ticker.start();
  }

  void up(PointerEvent event, Size size) {
    if (_touches.remove(event.pointer) != null && _pointer == null) {
      if (_touches.length == 2) _startPinch();
      if (_touches.isEmpty &&
          magnification.scale > 1 &&
          magnification.scale < 1.1) {
        settleZoom();
      }
      return;
    }
    if (event.pointer != _pointer) return;
    _pointer = null;
    if (position == _start) position = _drag;
    if (event is PointerCancelEvent) {
      if (magnification.scale > 1) return;
      return _animate(position.round(), 0, cancelled: true);
    }
    final point = event.localPosition;
    if ((point - _down).distance < 7) {
      final page = _start.round();
      final right = point.dx >= size.width / 2;
      if (_start == page) {
        for (final i in deck.doc.visible(page)) {
          if (pageRect(i, size).contains(point)) {
            jump(page);
            onTap(i);
            return;
          }
        }
      }
      resetZoom();
      return _animate(
        _start == page
            ? page + ((!right && page > 0) || page == last ? -1 : 1)
            : page,
        0,
      );
    }
    if (magnification.scale > 1) return;
    final speed =
        -_tracker!.getVelocity().pixelsPerSecond.dx / (1.58 * edge(size));
    _animate((_drag + speed.clamp(-3.0, 3.0) * .16).round(), speed);
  }

  @override
  void dispose() {
    deck.removeListener(notifyListeners);
    ticker.dispose();
    target.dispose();
    bookOpacity.dispose();
    preview.dispose();
    fold.dispose();
    shadow.dispose();
    super.dispose();
  }
}

class OpenBook extends StatelessWidget {
  const OpenBook(this.turn, {this.landscape = false, super.key});
  final bool landscape;
  final TurnController turn;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final size = box.biggest;
      turn.layout(
        size,
        MediaQuery.devicePixelRatioOf(context),
        landscape: landscape,
      );
      return Semantics(
        label: context.strings.photobookTurn,
        onIncrease: () => turn.step(1),
        onDecrease: () => turn.step(-1),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (p) => turn.down(p, size),
          onPointerMove: (p) => turn.move(p, size),
          onPointerUp: (p) => turn.up(p, size),
          onPointerCancel: (p) => turn.up(p, size),
          child: RepaintBoundary(
            child: CustomPaint(
              size: size,
              painter: _BookPainter(turn),
              willChange: true,
            ),
          ),
        ),
      );
    },
  );
}

class _BookPainter extends CustomPainter {
  _BookPainter(this.turn) : super(repaint: turn);
  final TurnController turn;
  final outline = Path();
  final shade = Paint();
  final paper = Paint()..color = const Color(0xfffffefb);
  final ink = Paint()..filterQuality = FilterQuality.low;
  final edge = Paint()..color = const Color(0xffc8bfb1);
  @override
  void paint(Canvas canvas, Size size) {
    final pos = turn.position;
    final left = math.min(pos.floor(), turn.last - 1);
    final p = pos - left;
    final shift = turn.coverShift;
    final width = turn.widthAt(size, shift);
    final center = size.center(turn.magnification.offset);
    canvas.save();
    if (turn.magnification.scale > 1) canvas.clipRect(Offset.zero & size);
    canvas.translate(center.dx, center.dy);
    canvas.scale(turn.magnification.scale);
    canvas.translate(shift * width * .5, -width / 2);
    if (left > 0 && p < 1) stationary(canvas, 2 * left - 1, true, p, width);
    if (left < turn.last - 1 && p > 0) {
      stationary(canvas, 2 * left + 2, false, p, width);
    }
    if (p == 0 || p == 1) {
      stationary(canvas, 2 * left + p.toInt(), p == 1, p, width);
    } else {
      turn.mesh.draw(canvas, turn.deck, 2 * left, p, turn.grip, width);
    }
    canvas.restore();
  }

  void stationary(Canvas canvas, int face, bool left, double p, double w) {
    final rect = Rect.fromLTWH(left ? -w : 0, 0, w, w);
    final image = turn.deck.pages[turn.deck.doc.faces[face]]?.image;
    canvas.drawShadow(
      outline
        ..reset()
        ..addRect(rect),
      const Color(0x66301c0b),
      6,
      false,
    );
    for (int i = 3; i > 0; i--) {
      final layer = rect.shift(Offset((left ? -1 : 1) * i * .75, i * .85));
      canvas.drawRect(layer, edge);
      canvas.drawRect(layer.deflate(.35), paper);
    }
    if (image == null) {
      canvas.drawRect(rect, paper);
    } else {
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        rect,
        ink,
      );
    }
    canvas.save();
    if (left) canvas.scale(-1, 1);
    canvas.save();
    canvas.scale(w * foldWidth, w);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 1, 1),
      shade
        ..shader = turn.fold
        ..color = Colors.white,
    );
    canvas.restore();
    final t = left ? 1 - p : p;
    if (t > 0 && t < 1) {
      final length = w * (1 - t) * 1.18;
      canvas.scale(length, w);
      canvas.drawRect(
        Rect.fromLTWH(0, 0, math.min(1, w / length), 1),
        shade
          ..shader = turn.shadow
          ..color = Color.fromARGB(
            (math.sin(t * math.pi) * 100).round(),
            255,
            255,
            255,
          ),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BookPainter old) => old.turn != turn;
}
