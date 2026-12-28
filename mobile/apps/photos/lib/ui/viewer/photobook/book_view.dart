import "dart:async";
import "dart:math" as math;
import "dart:ui" show lerpDouble;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/all_pages.dart";
import "package:photos/ui/viewer/photobook/book_order.dart";
import "package:photos/ui/viewer/photobook/book_scrubber.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/editor_controls.dart";
import "package:photos/ui/viewer/photobook/editor_sheet.dart";
import "package:photos/ui/viewer/photobook/month_pages.dart";
import "package:photos/ui/viewer/photobook/print_book.dart";
import "package:photos/ui/viewer/photobook/turn.dart";

class BookBackdrop extends StatefulWidget {
  const BookBackdrop({required this.opacity, required this.child, super.key});
  final Animation<double> opacity;
  final Widget child;

  @override
  State<BookBackdrop> createState() => _BookBackdropState();
}

class _BookBackdropState extends State<BookBackdrop> {
  final snapshot = SnapshotController();

  @override
  void dispose() {
    snapshot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final background = context.componentColors.backgroundBase;
    return AnimatedBuilder(
      animation: widget.opacity,
      child: SnapshotWidget(controller: snapshot, child: widget.child),
      builder: (_, book) {
        final alpha = widget.opacity.value;
        snapshot.allowSnapshotting = alpha > 0 && alpha < 1;
        return Stack(
          fit: StackFit.expand,
          children: [
            Offstage(offstage: alpha == 1, child: book),
            if (snapshot.allowSnapshotting)
              ColoredBox(color: background.withValues(alpha: alpha)),
          ],
        );
      },
    );
  }
}

class BookView extends StatelessWidget {
  const BookView({
    required this.order,
    required this.onOrder,
    required this.onHistory,
    required this.onTitle,
    required this.turn,
    required this.page,
    required this.onLeave,
    required this.photos,
    required this.edit,
    required this.more,
    this.editing = false,
    super.key,
  });

  final BookOrder order;
  final VoidCallback? onOrder;
  final Future<bool> Function(bool)? onHistory;
  final VoidCallback onTitle;
  final TurnController turn;
  final int page;
  final VoidCallback onLeave, photos;
  final Future<bool> Function(int, Json) edit;
  final VoidCallback more;
  final bool editing;

  Future<void> _allPages(BuildContext context) async {
    final deck = turn.deck;
    final doc = deck.doc;
    final spread = doc.spread(page);
    final s = context.strings;
    final chosen = await showEditorSheet<int>(
      context: context,
      builder: (context) => doc.classic
          ? MonthPages(
              deck: deck,
              initialSpread: spread,
              edit: edit,
              undo: () => onHistory!(false),
            )
          : EditorSheet(
              title: s.photobookAllPages,
              listHeight: .69,
              content: AllPages(deck: deck, initialSpread: spread, edit: edit),
            ),
    );
    if (chosen != null && context.mounted) turn.onSelect(chosen);
  }

  Widget _tools(BuildContext context, bool rail) {
    final s = context.strings;
    return EditorBar(
      inset: false,
      child: Flex(
        direction: rail ? Axis.vertical : Axis.horizontal,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          EditorTool(
            s.photos,
            HugeIcons.strokeRoundedImage02,
            order.running ? null : photos,
            count: turn.deck.doc.unused.length,
          ),
          EditorTool(
            s.photobookAllPages,
            HugeIcons.strokeRoundedGridView,
            order.running || (turn.deck.doc.classic && onHistory == null)
                ? null
                : () => _allPages(context),
          ),
          EditorTool(
            s.more,
            HugeIcons.strokeRoundedMoreHorizontal,
            order.running ? null : more,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final rail = MediaQuery.orientationOf(context) == Orientation.landscape;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final book = FadeTransition(
      opacity: turn.bookOpacity,
      child: OpenBook(turn, key: turn.stageKey, landscape: rail),
    );
    final scrubber = FadeTransition(
      opacity: turn.bookOpacity,
      child: BookScrubber(turn: turn),
    );
    final previewButton = ButtonComponent(
      label: s.preview,
      onTap: () => turn.setPreview(true),
      shouldSurfaceExecutionStates: false,
    );
    return ListenableBuilder(
      listenable: Listenable.merge([turn.preview, order]),
      builder: (context, _) {
        final preview = turn.zoom;
        final reading = !turn.preview.isDismissed;
        final printing = order.running;
        final job = order.showJob;
        final header = EditorHeader(
          deck: order.deck,
          preview: preview,
          rail: rail,
          onBack: () => Navigator.maybePop(context),
          onHistory: printing ? null : onHistory,
          onTitle: printing ? null : onTitle,
        );
        final bar = OrderBar(order, onOrder, rail: rail);
        Widget working(Widget child) => IgnorePointer(
          ignoring: reading,
          child: Opacity(opacity: 1 - preview, child: child),
        );
        final doc = turn.deck.doc;
        final showYearHint = doc.classic && page == 0 && !reading && !printing;
        Widget hint(String label) => FadeTransition(
          opacity: turn.bookOpacity,
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyles.mini.copyWith(
              color: context.componentColors.textLight,
            ),
          ),
        );
        String yearHint() => s.photobookYearHint(
          used: doc.placed.length,
          total: doc.placed.length + doc.unused.length,
        );
        Widget landscape() {
          final title = EditorTitle(
            order.deck,
            printing ? null : onTitle,
            inline: true,
          );
          final center = Column(
            children: [
              if (preview < 1)
                SizedBox(height: 44 * (1 - preview), child: working(title)),
              Expanded(child: book),
              scrubber,
              if (showYearHint) hint(yearHint()),
            ],
          );
          final right = Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            spacing: Spacing.xs,
            children: [
              if (preview < 1)
                Flexible(
                  child: working(
                    SizedBox(height: 174, child: _tools(context, true)),
                  ),
                )
              else
                const Spacer(),
              if (job || reading) bar else previewButton,
            ],
          );
          return Padding(
            padding: EdgeInsets.fromLTRB(
              Spacing.md,
              Spacing.sm,
              Spacing.md,
              bottom + Spacing.sm,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 44, child: header),
                Expanded(child: center),
                SizedBox(width: bar.buttonWidth, child: right),
              ],
            ),
          );
        }

        Widget portrait() {
          final label = printing
              ? s.photobookPausedHint
              : reading
              ? s.photobookPreviewHint
              : showYearHint
              ? yearHint()
              : s.photobookTurnHint;
          final tools = Padding(
            padding: EdgeInsets.fromLTRB(
              Spacing.lg,
              0,
              Spacing.lg,
              Spacing.lg + (job ? 0 : bottom),
            ),
            child: SizedBox(
              height: 60,
              child: preview == 1
                  ? null
                  : working(
                      Row(
                        spacing: Spacing.sm,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: _tools(context, false)),
                          SizedBox(width: 112, child: previewButton),
                        ],
                      ),
                    ),
            ),
          );
          return CustomMultiChildLayout(
            delegate: _BookLayout(turn, job),
            children: [
              LayoutId(id: _Part.book, child: book),
              LayoutId(
                id: _Part.hint,
                child: doc.classic && !reading
                    ? Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        padding: const EdgeInsets.fromLTRB(
                          Spacing.lg,
                          Spacing.md,
                          Spacing.lg,
                          0,
                        ),
                        child: hint(label),
                      )
                    : hint(label),
              ),
              LayoutId(id: _Part.tools, child: tools),
              if (job || reading)
                LayoutId(
                  id: _Part.order,
                  child: Opacity(opacity: job ? 1 : preview, child: bar),
                ),
              LayoutId(id: _Part.header, child: header),
              LayoutId(id: _Part.controls, child: scrubber),
            ],
          );
        }

        return PopScope(
          canPop: !printing && !reading,
          onPopInvokedWithResult: (popped, _) {
            if (popped || editing) return;
            if (reading && turn.magnification.scale > 1) {
              turn.settleZoom();
            } else if (reading) {
              unawaited(turn.setPreview(false));
            } else if (printing) {
              onLeave();
            }
          },
          child: rail ? landscape() : portrait(),
        );
      },
    );
  }
}

enum _Part { header, book, controls, hint, tools, order }

class _BookLayout extends MultiChildLayoutDelegate {
  _BookLayout(this.turn, this.job) : super(relayout: turn);

  final TurnController turn;
  final bool job;

  @override
  void performLayout(Size size) {
    final row = BoxConstraints.tightFor(width: size.width);
    final header = layoutChild(_Part.header, row);
    final order = hasChild(_Part.order)
        ? layoutChild(_Part.order, row).height
        : 0.0;
    final tools = layoutChild(_Part.tools, row).height;
    final controls = layoutChild(_Part.controls, row);
    final space = size.height - header.height - tools - (job ? order : 0);
    final hint = layoutChild(
      _Part.hint,
      space < 280 ? row.copyWith(maxHeight: 0) : row,
    );
    final available = math.max(0.0, space - controls.height - hint.height);
    final normal = math.min(size.width * .86, available);
    final stage = Size(size.width, normal);
    final page = turn.normalWidth(stage, turn.coverShift);
    final cover = turn.normalWidth(stage, 1);
    final gap = math.min(Spacing.lg, normal - cover);
    final top = header.height + (available - cover - gap) / 2;

    final room = size.height - order - controls.height - hint.height;
    final inset = header.height;
    const previewGap = Spacing.xxl;
    final full = math.max(
      0.0,
      math.min(
        size.width - 2 * Spacing.sm,
        room - inset - Spacing.sm - previewGap,
      ),
    );
    final previewTop = math.max(inset, (room - full - previewGap) / 2);
    final t = turn.zoom;
    final margin = math.min(previewGap, previewTop - inset);
    final y = lerpDouble(top - (normal - page) / 2, previewTop - margin, t)!;
    final height = lerpDouble(normal, full + 2 * margin, t)!;
    final controlsTop = lerpDouble(
      top + cover + gap,
      previewTop + full + previewGap,
      t,
    )!;
    layoutChild(
      _Part.book,
      BoxConstraints.tightFor(width: size.width, height: height),
    );
    positionChild(_Part.book, Offset(0, y));
    positionChild(_Part.controls, Offset(0, controlsTop));
    positionChild(_Part.hint, Offset(0, controlsTop + controls.height));
    positionChild(_Part.header, Offset.zero);
    positionChild(
      _Part.tools,
      Offset(0, size.height - tools - (job ? order : 0)),
    );
    if (hasChild(_Part.order)) {
      positionChild(_Part.order, Offset(0, size.height - order));
    }
  }

  @override
  bool shouldRelayout(_BookLayout old) => old.turn != turn || old.job != job;
}
