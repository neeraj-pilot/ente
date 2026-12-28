import "dart:async";
import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/page_image.dart";

class AllPages extends StatefulWidget {
  const AllPages({
    required this.deck,
    required this.initialSpread,
    required this.edit,
    super.key,
  });

  final Deck deck;
  final int initialSpread;
  final Future<bool> Function(int, Json) edit;

  @override
  State<AllPages> createState() => _AllPagesState();
}

class _AllPagesState extends State<AllPages> {
  Document get doc => widget.deck.doc;
  late int current = widget.initialSpread;
  late final scroll = ScrollController(
    initialScrollOffset: math.max(0, (current - 2) * 132),
  );
  bool busy = false;
  List<int>? pendingOrder;

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  Future<void> _edit(int spread, Json change) async {
    if (busy) return;
    busy = true;
    final ok = await widget.edit(doc.pageAt(spread), change);
    if (!mounted) return;
    setState(() {
      if (ok) current = doc.spread(doc.focus);
      pendingOrder = null;
      busy = false;
    });
  }

  Widget _insert(int spread) {
    if (!doc.canInsert(doc.pageAt(spread))) {
      return const SizedBox(height: Spacing.sm);
    }
    return Row(
      children: [
        const Expanded(child: Divider()),
        IconButton(
          tooltip: context.strings.photobookAddSpread,
          onPressed: () => _edit(spread, {"op": "insertSpread"}),
          icon: const HugeIcon(icon: HugeIcons.strokeRoundedAdd01, size: 19),
          constraints: const BoxConstraints.tightFor(width: 44, height: 44),
        ),
        const Expanded(child: Divider()),
      ],
    );
  }

  Widget _row(int spread, {int? index}) {
    final card = SpreadRow(
      deck: widget.deck,
      spread: spread,
      current: current,
      preview: index == null ? null : pendingOrder?[index] ?? spread,
      onRemove: () => _edit(spread, {"op": "removeSpread"}),
    );
    if (index == null) return card;
    return ReorderableDelayedDragStartListener(index: index, child: card);
  }

  @override
  Widget build(BuildContext context) => ReorderableListView.builder(
    scrollController: scroll,
    buildDefaultDragHandles: false,
    itemCount: doc.last - 3,
    header: Column(
      children: [
        if (doc.pages.length == 24)
          Padding(
            padding: const EdgeInsets.only(bottom: Spacing.md),
            child: Text(
              context.strings.photobookMinimumPages,
              style: TextStyles.mini.copyWith(
                color: context.componentColors.textLight,
              ),
            ),
          ),
        _row(0),
        const SizedBox(height: Spacing.sm),
        _row(1),
        _insert(1),
      ],
    ),
    footer: Column(
      children: [
        _row(doc.last - 1),
        const SizedBox(height: Spacing.sm),
        _row(doc.last),
      ],
    ),
    onReorderItem: (from, to) {
      if (!busy && from != to) {
        final order = List.generate(doc.last - 3, (i) => i + 2);
        order.insert(to, order.removeAt(from));
        setState(() => pendingOrder = order);
        unawaited(_edit(from + 2, {"op": "moveSpread", "to": (to + 1) * 2}));
      }
    },
    itemBuilder: (_, index) => Column(
      key: ValueKey(pendingOrder?[index] ?? index + 2),
      children: [
        _row(index + 2, index: index),
        _insert(index + 2),
      ],
    ),
  );
}

class SpreadRow extends StatelessWidget {
  const SpreadRow({
    required this.deck,
    required this.spread,
    required this.current,
    required this.onRemove,
    this.preview,
    super.key,
  });

  final Deck deck;
  final int spread, current;
  final int? preview;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final doc = deck.doc;
    final colors = context.componentColors;
    final s = context.strings;
    final page = doc.pageAt(spread);
    final removable = doc.canRemove(page);
    final label = doc.spreadLabel(spread, s);
    final source = preview ?? spread;
    return Material(
      color: colors.fillLight,
      shape: RoundedRectangleBorder(
        borderRadius: Radii.buttonBorder,
        side: current == source
            ? BorderSide(color: colors.green, width: 2)
            : BorderSide.none,
      ),
      child: SizedBox(
        height: 88,
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                borderRadius: Radii.buttonBorder,
                onTap: () => Navigator.pop(context, page),
                child: Row(
                  children: [
                    const SizedBox(width: Spacing.sm),
                    for (final i in [source * 2 - 1, source * 2])
                      if (i >= 0 && i < doc.faces.length)
                        SizedBox.square(
                          dimension: math.min(
                            doc.classic ? 50 : 68,
                            MediaQuery.sizeOf(context).width * .155,
                          ),
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              color: Colors.white,
                              boxShadow: Shadows.soft,
                            ),
                            child: doc.faces[i] == null
                                ? null
                                : GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () =>
                                        Navigator.pop(context, doc.faces[i]),
                                    child: PageImage(deck, doc.faces[i]!),
                                  ),
                          ),
                        ),
                    const SizedBox(width: Spacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            label,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyles.bodyBold.copyWith(
                              color: colors.textBase,
                            ),
                          ),
                          if (doc.monthAt(page)?.date(page, s) case final date?)
                            Text(
                              date,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyles.mini.copyWith(
                                color: colors.textLight,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (doc.paired(page)) ...[
              IconButton(
                tooltip: s.photobookRemoveSpread,
                onPressed: removable ? onRemove : null,
                icon: HugeIcon(
                  icon: HugeIcons.strokeRoundedMinusSignCircle,
                  size: 19,
                  color: removable
                      ? colors.textLight
                      : colors.textLight.withValues(alpha: .22),
                ),
              ),
              if (preview != null)
                Semantics(
                  label: s.photobookMoveSpread,
                  child: HugeIcon(
                    icon: HugeIcons.strokeRoundedDragDropVertical,
                    size: 20,
                    color: colors.textLight,
                  ),
                ),
            ],
            const SizedBox(width: Spacing.sm),
          ],
        ),
      ),
    );
  }
}
