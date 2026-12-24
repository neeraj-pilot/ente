import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photos/src/rust/api/photobook_api.dart';
import 'package:photos/ui/viewer/photobook/deck.dart';
import 'package:photos/ui/viewer/photobook/motion.dart';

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

class TurnController extends ChangeNotifier {
  TurnController(this.deck, TickerProvider vsync, this.onSelect) {
    ticker = vsync.createTicker(_tick);
    deck.addListener(notifyListeners);
  }
  final Deck deck;
  final ValueChanged<int> onSelect;
  final mesh = _Mesh();
  final fold = ui.Gradient.linear(
    Offset.zero,
    const Offset(1, 0),
    const [Color(0x360f0902), Color(0x100f0902), Color(0x000f0902)],
    const [0, .32, 1],
  );
  final shadow = ui.Gradient.linear(Offset.zero, const Offset(1, 0), const [
    Color(0xff0d0904),
    Color(0x000d0904),
  ]);
  late final Ticker ticker;
  double position = 0, grip = 0;
  double _start = 0, _speed = 0;
  int target = 0;
  Offset _down = Offset.zero;
  VelocityTracker? _tracker;
  int? _pointer;
  double _drag = 0;
  double _previous = 0;
  final _timing = DragTiming();
  int get last => deck.doc.last;
  double edge(Size size) => math.min(size.width * .45, size.height * .76);

  void jump(int spread) {
    ticker.stop();
    _pointer = null;
    grip = 0;
    target = spread;
    position = spread.toDouble();
    deck.focus(spread);
    notifyListeners();
  }

  void step(int delta) {
    if (_pointer != null) return;
    grip = 0;
    _animate(target + delta, 0);
  }

  void _animate(int spread, double speed) {
    ticker.stop();
    target = spread.clamp(0, last);
    _start = position;
    _speed = speed;
    if (_start == target ||
        WidgetsBinding
            .instance
            .platformDispatcher
            .accessibilityFeatures
            .disableAnimations) {
      jump(target);
      onSelect(
        target == last
            ? deck.doc.pages.length - 1
            : deck.doc.faces[target * 2] ?? 0,
      );
    } else {
      ticker.start();
    }
  }

  void _tick(Duration elapsed) {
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
      target: target.toDouble(),
      velocity: _speed,
      seconds: elapsed.inMicroseconds / 1e6,
    ).clamp(0.0, last.toDouble());
    deck.focus(position.round());
    notifyListeners();
    if (position == target) {
      ticker.stop();
      onSelect(
        target == last
            ? deck.doc.pages.length - 1
            : deck.doc.faces[target * 2] ?? 0,
      );
    }
  }

  void down(PointerDownEvent event, Size size) {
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
    if (event.pointer != _pointer) return;
    _pointer = null;
    if (position == _start) position = _drag;
    if (event is PointerCancelEvent) return _animate(position.round(), 0);
    final point = event.localPosition;
    if ((point - _down).distance < 7) {
      final page = _start.round();
      final right = point.dx >= size.width / 2;
      if (_start == page &&
          page > 0 &&
          page < last &&
          (point.dy - size.height / 2).abs() < edge(size) / 2 &&
          (point.dx - size.width / 2).abs() < edge(size)) {
        final selected = deck.doc.faces[2 * page + (right ? 0 : -1)];
        if (selected != null) {
          jump(page);
          onSelect(selected);
          return;
        }
      }
      return _animate(
        _start == page
            ? page + ((!right && page > 0) || page == last ? -1 : 1)
            : page,
        0,
      );
    }
    final speed =
        -_tracker!.getVelocity().pixelsPerSecond.dx / (1.58 * edge(size));
    _animate((_drag + speed.clamp(-3.0, 3.0) * .16).round(), speed);
  }

  @override
  void dispose() {
    deck.removeListener(notifyListeners);
    ticker.dispose();
    fold.dispose();
    shadow.dispose();
    super.dispose();
  }
}

class OpenBook extends StatelessWidget {
  const OpenBook(this.turn, {super.key});
  final TurnController turn;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final size = box.biggest;
      return Semantics(
        label: 'Turn pages',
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
    final shift = math.max(0.0, pos - turn.last + 1) - math.max(0.0, 1 - pos);
    final width = math.min(
      turn.edge(size) * (1 + .49 * shift.abs()),
      size.height * .78,
    );
    canvas.save();
    canvas.translate(
      size.width / 2 + shift * width * .5,
      (size.height - width) / 2,
    );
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
    canvas.scale(w * .12, w);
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
