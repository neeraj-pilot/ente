import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/all_pages.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/editor_sheet.dart";
import "package:photos/ui/viewer/photobook/page_image.dart";

class MonthPages extends StatefulWidget {
  const MonthPages({
    required this.deck,
    required this.initialSpread,
    required this.edit,
    required this.undo,
    super.key,
  });

  final Deck deck;
  final int initialSpread;
  final Future<bool> Function(int, Json) edit;
  final Future<bool> Function() undo;

  @override
  State<MonthPages> createState() => _MonthPagesState();
}

class _MonthPagesState extends State<MonthPages> {
  Document get doc => widget.deck.doc;
  late int current = widget.initialSpread;
  late int? open = doc.monthAt(doc.pageAt(current))?.number;
  final header = GlobalKey();
  Timer? timer;
  String? message;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (header.currentContext case final target?) {
        unawaited(Scrollable.ensureVisible(target));
      }
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  void _dismiss() {
    timer?.cancel();
    message = null;
  }

  Future<void> _apply(Future<bool> Function() action, {bool? grow}) async {
    if (busy) return;
    setState(() {
      busy = true;
      _dismiss();
    });
    final ok = await action();
    if (!mounted) return;
    setState(() {
      busy = false;
      if (!ok) return;
      current = doc.spread(doc.focus);
      if (!doc.monthPages.containsKey(open)) open = null;
      if (grow == null) return;
      final s = context.strings;
      final month = doc.monthAt(doc.focus)!;
      message = grow
          ? s.photobookMonthGrew(date: month.date(doc.focus, s)!)
          : s.photobookMonthShrank(month: month.name);
      timer = Timer(const Duration(seconds: 4), () => setState(_dismiss));
    });
  }

  Widget _resize(BookMonth month, {required bool grow}) {
    final s = context.strings;
    final enabled = grow
        ? doc.canInsert(month.start) && month.unused > 0
        : month.canShrink;
    return IconButton(
      tooltip: grow
          ? s.photobookGrowMonth(month: month.name)
          : s.photobookShrinkMonth(month: month.name),
      onPressed: enabled && !busy
          ? () => _apply(
              () => widget.edit(month.start, {
                "op": "resizeMonth",
                "change": grow ? "grow" : "shrink",
              }),
              grow: grow,
            )
          : null,
      icon: HugeIcon(
        icon: grow
            ? HugeIcons.strokeRoundedAdd01
            : HugeIcons.strokeRoundedMinusSign,
        size: 18,
        color: enabled
            ? context.componentColors.textBase
            : context.componentColors.textLightest,
      ),
    );
  }

  Widget _thumbnail(int page, double size) => SizedBox.square(
    dimension: size,
    child: DecoratedBox(
      decoration: const BoxDecoration(
        color: Colors.white,
        boxShadow: Shadows.soft,
      ),
      child: PageImage(widget.deck, page),
    ),
  );

  Widget _fixed(int first, String label) {
    final s = context.strings;
    final colors = context.componentColors;
    return Material(
      color: colors.fillLight,
      borderRadius: Radii.buttonBorder,
      child: InkWell(
        borderRadius: Radii.buttonBorder,
        onTap: () => Navigator.pop(context, first),
        child: Padding(
          padding: const EdgeInsets.all(Spacing.md),
          child: Row(
            children: [
              for (final page in [first, first + 1]) ...[
                Semantics(
                  label: doc.label(page, s),
                  button: true,
                  child: InkWell(
                    onTap: () => Navigator.pop(context, page),
                    child: _thumbnail(page, 44),
                  ),
                ),
                const SizedBox(width: Spacing.sm),
              ],
              Expanded(
                child: Text(
                  label,
                  style: TextStyles.bodyBold.copyWith(color: colors.textBase),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _month(BookMonth month) {
    final colors = context.componentColors;
    final s = context.strings;
    final expanded = open == month.number;
    final count = Text(
      s.photobookMonthPages(count: month.count),
      style: TextStyles.bodyBold.copyWith(
        color: expanded ? colors.textBase : colors.textLight,
      ),
    );
    final name = Text(
      month.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyles.h2.copyWith(color: colors.textBase),
    );
    void toggle() {
      if (busy) return;
      setState(() {
        _dismiss();
        open = expanded ? null : month.number;
      });
      if (!expanded) _reveal();
    }

    if (!expanded) {
      return Material(
        color: colors.fillLight,
        borderRadius: Radii.buttonBorder,
        child: InkWell(
          onTap: toggle,
          borderRadius: Radii.buttonBorder,
          child: Padding(
            padding: const EdgeInsets.all(Spacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: name),
                    count,
                    const SizedBox(width: Spacing.sm),
                    HugeIcon(
                      icon: HugeIcons.strokeRoundedArrowDown01,
                      size: 18,
                      color: colors.textLight,
                    ),
                  ],
                ),
                const SizedBox(height: Spacing.sm),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    children: [
                      for (var i = month.start; i < month.end; i += 2) ...[
                        if (i != month.start) const SizedBox(width: Spacing.sm),
                        _thumbnail(i, 25),
                        _thumbnail(i + 1, 25),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Column(
      children: [
        Row(
          key: header,
          children: [
            Expanded(
              child: InkWell(
                onTap: toggle,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    name,
                    Text(
                      s.photobookMonthPhotos(
                        used: month.total - month.unused,
                        total: month.total,
                      ),
                      style: TextStyles.mini.copyWith(color: colors.textLight),
                    ),
                  ],
                ),
              ),
            ),
            _resize(month, grow: false),
            count,
            _resize(month, grow: true),
          ],
        ),
        for (var i = month.start; i < month.end; i += 2) ...[
          const SizedBox(height: Spacing.sm),
          SpreadRow(
            deck: widget.deck,
            spread: doc.spread(i),
            current: current,
            onRemove: () =>
                _apply(() => widget.edit(i + 1, {"op": "removeSpread"})),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    return EditorSheet(
      title: s.photobookAllPages,
      subtitle: s.photobookPageTotal(count: doc.pages.length),
      listHeight: .86,
      content: Column(
        children: [
          Expanded(
            child: AbsorbPointer(
              absorbing: busy,
              child: SingleChildScrollView(
                child: Column(
                  spacing: Spacing.md,
                  children: [
                    _fixed(0, s.photobookFirstPair),
                    for (final month in doc.months) _month(month),
                    _fixed(doc.pages.length - 2, s.photobookLastPair),
                  ],
                ),
              ),
            ),
          ),
          if (message case final text?)
            Padding(
              padding: const EdgeInsets.only(top: Spacing.sm),
              child: Material(
                color: const Color(0xff222222),
                shape: const StadiumBorder(),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            text,
                            style: TextStyles.body.copyWith(
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => _apply(widget.undo),
                        child: Text(
                          s.undo,
                          style: TextStyles.bodyBold.copyWith(
                            color: const Color(0xff67dc9c),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
