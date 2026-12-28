import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/page_image.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";
import "package:photos/ui/viewer/photobook/turn.dart";

class BookScrubber extends StatefulWidget {
  const BookScrubber({required this.turn, super.key});
  final TurnController turn;

  @override
  State<BookScrubber> createState() => _BookScrubberState();
}

class _BookScrubberState extends State<BookScrubber> {
  double? _drag;
  double _thumb = 0;
  bool _held = false;

  static Widget _transition(Widget child, Animation<double> animation) =>
      FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: animation.drive(Tween(begin: .9, end: 1)),
          alignment: Alignment.bottomCenter,
          child: child,
        ),
      );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.turn.target,
    builder: (context, current, _) => _controls(context, current),
  );

  Widget _controls(BuildContext context, int current) {
    final turn = widget.turn;
    final deck = turn.deck;
    final doc = deck.doc;
    final colors = context.componentColors;
    final s = context.strings;
    final value = _drag ?? current.toDouble();
    final segments = doc.classic ? monthSegments(doc) : null;
    final active = doc.monthAt(doc.pageAt(value.round()));
    String label(double position) {
      final spread = position.round();
      final pages = doc.spreadLabel(spread, s);
      final month = doc.monthAt(doc.pageAt(spread));
      return month == null ? pages : "${month.name} · $pages";
    }

    Widget arrow(int step) {
      final enabled = current + step >= 0 && current + step <= doc.last;
      return SizedBox.square(
        dimension: 44,
        child: IconButton(
          tooltip: step < 0 ? s.photobookPreviousPages : s.photobookNextPages,
          onPressed: enabled ? () => turn.step(step) : null,
          icon: HugeIcon(
            icon: step < 0
                ? HugeIcons.strokeRoundedArrowLeft01
                : HugeIcons.strokeRoundedArrowRight01,
            size: 20,
            color: enabled ? colors.textLight : colors.textLightest,
          ),
        ),
      );
    }

    final inline = MediaQuery.orientationOf(context) == Orientation.landscape;
    const radius = 20.0;
    const fade = Duration(milliseconds: 120);
    Widget arrows(double labelWidth) => IgnorePointer(
      ignoring: _held,
      child: AnimatedOpacity(
        opacity: _held ? 0 : 1,
        duration: fade,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            arrow(-1),
            SizedBox(
              width: labelWidth,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label(current.toDouble()),
                  style: TextStyles.bodyBold.copyWith(color: colors.textBase),
                ),
              ),
            ),
            arrow(1),
          ],
        ),
      ),
    );
    final slider = SizedBox(
      height: 44,
      child: Listener(
        onPointerDown: (_) => setState(() {
          deck.preview(null);
          _held = true;
          _thumb = value;
        }),
        onPointerUp: (_) => setState(() => _held = false),
        onPointerCancel: (_) => setState(() => _held = false),
        child: SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: doc.classic ? 4 : 2,
            trackShape: segments == null
                ? const RoundedRectSliderTrackShape()
                : _MonthTrack(segments),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: radius),
          ),
          child: Slider(
            value: value,
            max: doc.last.toDouble(),
            activeColor: colors.green,
            inactiveColor: colors.strokeDark,
            semanticFormatterCallback: label,
            onChanged: (next) {
              if (next.round() != (_drag ?? value).round()) {
                if (_held) unawaited(HapticFeedback.selectionClick());
                deck.preview(next.round());
              }
              setState(() => _thumb = _drag = next);
            },
            onChangeEnd: (next) {
              setState(() => _drag = null);
              final spread = next.round();
              deck.preview(spread, () {
                if (mounted) turn.onSelect(doc.pageAt(spread));
              });
            },
          ),
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
      child: LayoutBuilder(
        builder: (context, box) {
          final labelWidth = inline
              ? (box.maxWidth - 88 - 80).clamp(0.0, doc.classic ? 170.0 : 104.0)
              : (box.maxWidth - 88).clamp(0.0, doc.classic ? 208.0 : 136.0);
          final width = box.maxWidth - 2 * radius;
          final start = inline ? labelWidth + 88 : 0.0;
          final x =
              start +
              radius +
              (box.maxWidth - start - 2 * radius) * _thumb / doc.last;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              if (inline)
                Row(
                  children: [
                    arrows(labelWidth),
                    Expanded(child: slider),
                  ],
                )
              else
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [arrows(labelWidth), slider],
                ),
              if (!inline && segments != null)
                for (final segment in segments)
                  if (segment.month != null && width * segment.length >= 14)
                    PositionedDirectional(
                      start:
                          radius +
                          width * (segment.start + segment.length / 2) -
                          7,
                      bottom: 0,
                      width: 14,
                      height: 14,
                      child: IgnorePointer(
                        child: ExcludeSemantics(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              segment.month!.name.characters.first,
                              style: TextStyles.mini.copyWith(
                                color: segment.month == active
                                    ? colors.textBase
                                    : colors.textLight,
                                fontWeight: segment.month == active
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
              PositionedDirectional(
                start: (x - _SpreadCard.width / 2).clamp(
                  0.0,
                  box.maxWidth - _SpreadCard.width,
                ),
                bottom: 22 + Spacing.md,
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: AnimatedSwitcher(
                      duration: fade,
                      transitionBuilder: _transition,
                      child: _held
                          ? _SpreadCard(deck, _thumb.round())
                          : const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SpreadCard extends StatelessWidget {
  const _SpreadCard(this.deck, this.spread);
  static const width = 128.0;
  final Deck deck;
  final int spread;

  @override
  Widget build(BuildContext context) {
    final doc = deck.doc;
    final colors = context.componentColors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: width,
      padding: const EdgeInsets.all(Spacing.sm),
      decoration: BoxDecoration(
        color: dark ? colors.fillDarkest : colors.fillDarker,
        border: dark ? Border.all(color: colors.strokeDark, width: 0) : null,
        borderRadius: Radii.buttonBorder,
        boxShadow: Shadows.soft,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final i in [2 * spread - 1, 2 * spread])
                if (i >= 0 && i < doc.faces.length)
                  SizedBox.square(
                    dimension: (width - 2 * Spacing.sm) / 2,
                    child: ColoredBox(
                      color: pagePaper,
                      child: DecoratedBox(
                        position: DecorationPosition.foreground,
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.black38, width: 0),
                        ),
                        child: doc.faces[i] == null
                            ? null
                            : PageImage(deck, doc.faces[i]!),
                      ),
                    ),
                  ),
            ],
          ),
          const SizedBox(height: Spacing.xs),
          if (doc.monthAt(doc.pageAt(spread)) case final month?)
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                month.name,
                style: TextStyles.bodyBold.copyWith(color: colors.textBase),
              ),
            ),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              doc.spreadLabel(spread, context.strings),
              style: TextStyles.mini.copyWith(color: colors.textBase),
            ),
          ),
        ],
      ),
    );
  }
}

typedef MonthSegment = ({double start, double length, BookMonth? month});

List<MonthSegment> monthSegments(Document doc) {
  final segments = <MonthSegment>[];
  var start = 0.0;
  void add(double end, [BookMonth? month]) {
    if (end <= start) return;
    segments.add((
      start: start / doc.last,
      length: (end - start) / doc.last,
      month: month,
    ));
    start = end;
  }

  // Each end spread gets half a tick because the thumb stops at its center.
  add(1.5);
  for (final month in doc.months) {
    add(start + month.count / 2, month);
  }
  add(doc.last - 1.5);
  add(doc.last.toDouble());
  return segments;
}

class _MonthTrack extends RoundedRectSliderTrackShape {
  const _MonthTrack(this.segments);
  final List<MonthSegment> segments;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 0,
  }) {
    final track = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
    );
    final path = Path();
    for (final segment in segments) {
      final width = segment.length * track.width;
      final start = segment.start * track.width;
      final left = textDirection == TextDirection.ltr
          ? track.left + start
          : track.right - start - width;
      final gap = (width / 3).clamp(0.0, 3.0);
      final rect = Rect.fromLTWH(
        left + gap / 2,
        track.top,
        width - gap,
        track.height,
      );
      path.addRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(track.height / 2)),
      );
    }
    context.canvas
      ..save()
      ..clipPath(path);
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: 0,
    );
    context.canvas.restore();
  }
}
