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
    String label(double position) => doc.spreadLabel(position.round(), s);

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
                  doc.spreadLabel(current, s),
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
            trackHeight: 2,
            trackShape: const RoundedRectSliderTrackShape(),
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
              ? (box.maxWidth - 88 - 80).clamp(0.0, 104.0)
              : 136.0;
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
