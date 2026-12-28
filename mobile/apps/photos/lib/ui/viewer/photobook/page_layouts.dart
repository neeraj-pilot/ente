import "dart:async";
import "dart:ui" as ui;

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart" show listEquals;
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";

class PageLayouts extends StatefulWidget {
  const PageLayouts({
    required this.deck,
    required this.doc,
    required this.page,
    required this.layouts,
    required this.onChoose,
    super.key,
  });

  final AlbumDeck deck;
  final Document doc;
  final int page;
  final List<Json> layouts;
  final ValueChanged<String> onChoose;

  @override
  State<PageLayouts> createState() => _PageLayoutsState();
}

class _PageLayoutsState extends State<PageLayouts> {
  static const extent = 72.0;
  late PageLayouts shown = widget;
  late List<int> ids;
  List<ui.Image?> images = [];
  int get current => shown.layouts.indexWhere(
    (layout) => layout["key"] == shown.doc.pages[shown.page]["layout"],
  );
  late final scroll = ScrollController(initialScrollOffset: current * extent);

  @override
  void initState() {
    super.initState();
    unawaited(_load(widget.doc.ids(widget.page).toList()));
  }

  Future<void> _load(List<int> next) async {
    ids = next;
    final loaded = await Future.wait(next.map(widget.deck.layoutImage));
    if (!mounted || ids != next) {
      for (final image in loaded) {
        image?.dispose();
      }
      return;
    }
    for (final image in images) {
      image?.dispose();
    }
    images = loaded;
    setState(_show);
  }

  @override
  void didUpdateWidget(PageLayouts oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.doc.ids(widget.page).toList();
    if (!listEquals(ids, next)) {
      unawaited(_load(next));
    } else if (shown == oldWidget) {
      _show();
    }
  }

  void _show() {
    final previous = current;
    shown = widget;
    if (previous == current) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients) _reveal();
    });
  }

  void _reveal() {
    final start = extent * current;
    final end = start + extent - scroll.position.viewportDimension;
    if (scroll.offset > start || scroll.offset < end) {
      final offset = scroll.offset > start ? start : end;
      if (MediaQuery.disableAnimationsOf(context)) {
        scroll.jumpTo(offset);
      } else {
        unawaited(
          scroll.animateTo(
            offset,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    scroll.dispose();
    for (final image in images) {
      image?.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = images.isNotEmpty && !images.contains(null);
    return AnimatedOpacity(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 100),
      opacity: ready ? 1 : 0,
      child: ready ? _strip(context) : null,
    );
  }

  Widget _strip(BuildContext context) {
    final colors = context.componentColors;
    final s = context.strings;
    final index = current;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
          child: Text(
            s.layout,
            style: TextStyles.mini.copyWith(color: colors.textLight),
          ),
        ),
        const SizedBox(height: Spacing.sm),
        SizedBox(
          height: 64,
          child: ListView.builder(
            controller: scroll,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
            itemExtent: extent,
            itemCount: shown.layouts.length,
            itemBuilder: (context, i) {
              final layout = shown.layouts[i];
              return Semantics(
                button: true,
                selected: i == index,
                label: s.photobookLayoutNumber(number: i + 1),
                child: GestureDetector(
                  onTap: shown == widget
                      ? () => widget.onChoose(layout["key"] as String)
                      : null,
                  child: Container(
                    margin: const EdgeInsets.only(right: Spacing.sm),
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(Radii.md),
                      border: Border.all(
                        color: i == index ? colors.green : colors.strokeFaint,
                        width: i == index ? 2 : 1,
                      ),
                    ),
                    child: CustomPaint(
                      painter: _LayoutPainter(
                        (layout["frames"] as List).cast<Json>(),
                        shown.doc.slots(shown.page),
                        images,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _LayoutPainter extends CustomPainter {
  _LayoutPainter(this.frames, this.slots, this.images);
  final List<Json> frames, slots;
  final List<ui.Image?> images;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < frames.length; i++) {
      drawBookPhoto(
        canvas,
        frameRect(frames[i], size.width / 100),
        slots[i],
        images[i],
        PhotoRender.layout,
      );
    }
  }

  @override
  bool shouldRepaint(_LayoutPainter oldDelegate) => true;
}
