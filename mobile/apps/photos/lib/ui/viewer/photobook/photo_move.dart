import "dart:async";
import "dart:ui" as ui;

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/deck.dart";

class PhotoMove extends StatefulWidget {
  const PhotoMove({
    required this.doc,
    required this.page,
    required this.image,
    required this.child,
    required this.enabled,
    required this.onMoving,
    required this.onTurn,
    required this.edit,
    super.key,
  });
  final Document doc;
  final int page;
  final ui.Image? Function() image;
  final Widget child;
  final bool enabled;
  final ValueChanged<bool> onMoving;
  final ValueChanged<int> onTurn;
  final Future<bool> Function(int, Json) edit;

  @override
  State<PhotoMove> createState() => _PhotoMoveState();
}

class _PhotoMoveState extends State<PhotoMove> {
  final portal = OverlayPortalController();
  final point = ValueNotifier(Offset.zero);
  Timer? timer;
  int direction = 0;
  int? source;
  late int slot;
  ui.Image? image;
  late Rect crop;
  late Offset grab;
  late Size lifted;

  Rect get _page {
    final box = context.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  List<Rect> _frames(Rect page) => [
    for (final frame in widget.doc.frames(widget.page))
      scaledFrame(frame, page.width).shift(page.topLeft).intersect(page),
  ];

  Rect _out(Size size) {
    if (size.width > size.height) {
      final page = _page;
      final view = View.of(context);
      final right = view.padding.right / view.devicePixelRatio;
      return Rect.fromLTRB(
        page.right + Spacing.lg,
        page.bottom - 68,
        size.width - right - Spacing.md,
        page.bottom,
      );
    }
    return Rect.fromLTWH(16, size.height - 112, size.width - 32, 68);
  }

  void _start(LongPressStartDetails event) {
    final page = _page;
    final frames = _frames(page);
    slot = frames.indexWhere((frame) => frame.contains(event.globalPosition));
    if (slot < 0) return;
    source = widget.page;
    image = widget.image()?.clone();
    final frame = frames[slot];
    grab = event.globalPosition - frame.topLeft;
    lifted = frame.size;
    crop = frame.shift(-page.topLeft);
    if (image != null) {
      final scale = image!.width / page.width;
      crop = crop.topLeft * scale & (crop.size * scale);
    }
    point.value = event.globalPosition;
    widget.onMoving(true);
    portal.show();
    unawaited(HapticFeedback.selectionClick());
  }

  void _move(LongPressMoveUpdateDetails event) {
    if (source == null) return;
    final p = event.globalPosition;
    point.value = p;
    final page = _page;
    final next =
        p.dy < page.top ||
            p.dy > page.bottom ||
            _out(MediaQuery.sizeOf(context)).contains(p)
        ? 0
        : p.dx < page.left + 26
        ? -1
        : p.dx > page.right - 26
        ? 1
        : 0;
    if (next == direction) return;
    timer?.cancel();
    direction = next;
    if (next != 0) timer = Timer(const Duration(milliseconds: 500), _turn);
  }

  void _turn() {
    final next = widget.page + direction;
    if (next < 0 || next >= widget.doc.pages.length) return;
    widget.onTurn(next);
    timer = Timer(const Duration(milliseconds: 850), _turn);
  }

  Json? _change(Offset p, Size size) {
    if (_out(size).contains(p)) return {"op": "remove", "slot": slot};
    final page = _page;
    if (!page.contains(p) || direction != 0) return null;
    final to = widget.page;
    if (widget.doc.isSpread(source!) && (source! ^ 1) == to) return null;
    final other = _frames(page).indexWhere((frame) => frame.contains(p));
    if (other >= 0) {
      if (source == to && slot == other) return null;
      return {"op": "swap", "slot": slot, "page": to, "other": other};
    }
    if (source == to || widget.doc.room(to) == 0) return null;
    return {"op": "move", "slot": slot, "page": to};
  }

  void _finish([Offset? p]) {
    final from = source;
    if (from == null) return;
    timer?.cancel();
    final change = p == null ? null : _change(p, MediaQuery.sizeOf(context));
    direction = 0;
    source = null;
    portal.hide();
    image?.dispose();
    image = null;
    widget.onMoving(false);
    if (change != null) {
      unawaited(HapticFeedback.selectionClick());
      unawaited(widget.edit(from, change));
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    image?.dispose();
    point.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: portal,
    overlayChildBuilder: (_) => IgnorePointer(
      child: ValueListenableBuilder(
        valueListenable: point,
        builder: (_, p, _) => _feedback(p),
      ),
    ),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: widget.enabled ? _start : null,
      onLongPressMoveUpdate: widget.enabled ? _move : null,
      onLongPressEnd: widget.enabled
          ? (event) => _finish(event.globalPosition)
          : null,
      onLongPressCancel: widget.enabled ? _finish : null,
      child: widget.child,
    ),
  );

  Widget _feedback(Offset p) {
    final size = MediaQuery.sizeOf(context);
    final page = _page;
    final colors = context.componentColors;
    final s = context.strings;
    final wide = size.width > size.height;
    final out = _out(size);
    final change = _change(p, size);
    final swap = change?["op"] == "swap";
    final hint = switch (change?["op"]) {
      "swap" => s.photobookSwapHint,
      "move" => s.photobookAddHere,
      "remove" => s.photobookRemoveHint,
      _ => s.photobookPutBackHint,
    };
    Widget label(String text, {bool light = false}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: light ? Colors.white : backgroundBaseDark,
        borderRadius: Radii.buttonBorder,
      ),
      child: Text(
        text,
        style: TextStyles.mini.copyWith(
          color: light ? textBaseLight : Colors.white,
        ),
      ),
    );
    return Stack(
      children: [
        if (source == widget.page)
          Positioned.fromRect(
            rect: _frames(page)[slot],
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xfff7f6f2),
                border: Border.all(color: const Color(0x22000000)),
              ),
            ),
          ),
        if (swap || change?["op"] == "move")
          Positioned.fromRect(
            rect: swap ? _frames(page)[change!["other"] as int] : page,
            child: Container(
              decoration: BoxDecoration(
                color: colors.green.withValues(alpha: .20),
                border: Border.all(color: colors.green, width: 3),
              ),
            ),
          ),
        for (final delta in [-1, 1])
          if (widget.page + delta >= 0 &&
              widget.page + delta < widget.doc.pages.length)
            Positioned(
              top: page.center.dy - 24,
              left: delta < 0 ? 0 : null,
              right: delta > 0 ? 0 : null,
              child: label(
                widget.doc.label(widget.page + delta, s),
                light: direction == delta,
              ),
            ),
        Positioned.fromRect(
          rect: out,
          child: Container(
            decoration: BoxDecoration(
              color: change?["op"] == "remove"
                  ? colors.warning.withValues(alpha: .2)
                  : colors.backgroundBase,
              borderRadius: Radii.buttonBorder,
              border: Border.all(color: colors.strokeDark, width: 2),
            ),
            alignment: Alignment.center,
            child: Text(
              s.photobookTakeOut,
              style: TextStyles.body.copyWith(color: colors.textBase),
            ),
          ),
        ),
        TweenAnimationBuilder<double>(
          key: const ValueKey("lift"),
          tween: Tween(begin: 0, end: 1),
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          builder: (_, t, child) {
            final scale = 1 - t * .4;
            return Positioned.fromRect(
              rect: (p - grab * scale - Offset(0, 16 * t)) & (lifted * scale),
              child: child!,
            );
          },
          child: DecoratedBox(
            decoration: const BoxDecoration(
              color: Colors.white,
              boxShadow: Shadows.floating,
            ),
            child: image == null
                ? const Icon(Icons.image)
                : CustomPaint(painter: _LiftedPhoto(image!, crop)),
          ),
        ),
        if (swap)
          Positioned.fromRect(
            rect: _frames(page)[change!["other"] as int],
            child: Align(
              alignment: Alignment.topCenter,
              child: label(s.photobookSwap, light: true),
            ),
          ),
        Positioned(
          top: wide ? out.top - 32 : page.top - 20,
          left: wide ? out.left : 0,
          right: wide ? size.width - out.right : 0,
          child: Center(
            child: Text(
              hint,
              style: TextStyles.mini.copyWith(
                color: colors.textBase,
                backgroundColor: colors.backgroundBase,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _LiftedPhoto extends CustomPainter {
  const _LiftedPhoto(this.image, this.crop);
  final ui.Image image;
  final Rect crop;
  @override
  void paint(Canvas canvas, Size size) {
    final fit = applyBoxFit(BoxFit.cover, crop.size, size);
    canvas.drawImageRect(
      image,
      Alignment.center.inscribe(fit.source, crop),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  @override
  bool shouldRepaint(_LiftedPhoto oldDelegate) => image != oldDelegate.image;
}
