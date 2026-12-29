import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:intl/intl.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/models/file/file.dart";
import "package:photos/src/rust/api/memories_api.dart" show TripBook;
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/page_image.dart";
import "package:photos/ui/viewer/photobook/tray_photos.dart";

class PhotoTray extends StatefulWidget {
  const PhotoTray({
    required this.doc,
    required this.trip,
    required this.files,
    required this.page,
    required this.replace,
    required this.onPage,
    required this.onEdit,
    super.key,
  });

  final Document doc;
  final TripBook? trip;
  final Map<int, EnteFile> files;
  final int? page, replace;
  final ValueChanged<int> onPage;
  final ValueChanged<Json> onEdit;

  @override
  State<PhotoTray> createState() => _PhotoTrayState();
}

class _PhotoTrayState extends State<PhotoTray> {
  final selected = <int>{};
  bool placed = false;
  int? filter;
  late final groups = widget.trip == null
      ? <Set<int>>[]
      : [
          widget.trip!.yours.inner.toSet(),
          widget.trip!.withYou.inner.toSet(),
          widget.trip!.mightBelong.inner.toSet(),
        ];

  final activeMonth = GlobalKey();
  late final unusedMonths = TrayMonths(widget.doc.unused, widget.files);
  late final placedMonths = TrayMonths(widget.doc.placed.keys, widget.files);
  TrayMonths get calendar => placed ? placedMonths : unusedMonths;
  late final original = widget.replace == null
      ? null
      : widget.doc.ids(widget.page!).elementAt(widget.replace!);
  late final suggestions = original == null
      ? null
      : replacementRows(widget.doc, widget.files, original!);

  @override
  void initState() {
    super.initState();
    if (widget.doc.classic) {
      final month =
          widget.files[original]?.galleryDateTime.month ??
          widget.doc.monthAt(widget.page!)?.number;
      placed =
          unusedMonths.counts.isEmpty ||
          (month != null &&
              !unusedMonths.counts.containsKey(month) &&
              placedMonths.counts.containsKey(month));
      _chooseMonth(month);
    }
  }

  void _chooseMonth(int? month) {
    final counts = calendar.counts;
    filter = counts.containsKey(month) ? month : counts.keys.firstOrNull;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (activeMonth.currentContext case final chip?) {
        Scrollable.of(
          chip,
          axis: Axis.horizontal,
        ).position.ensureVisible(chip.findRenderObject()!, alignment: .5);
      }
    });
  }

  void _switchTab(int tab) {
    placed = tab == 1;
    if (widget.doc.classic) {
      _chooseMonth(filter);
    } else {
      filter = null;
    }
  }

  void _tap(int id) {
    if (widget.replace case final slot?) {
      if (original == id) return;
      widget.onEdit({"op": "replace", "slot": slot, "photo": id.toString()});
    } else if (placed) {
      widget.onPage(widget.doc.placed[id]!);
    } else {
      setState(() {
        if (!selected.add(id)) selected.remove(id);
      });
    }
  }

  Widget _chips(
    Map<int, String> labels,
    int? active,
    ValueChanged<int> choose, {
    bool secondary = false,
  }) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final MapEntry(key: i, value: label) in labels.entries)
            Padding(
              key: secondary && widget.doc.classic && active == i
                  ? activeMonth
                  : null,
              padding: const EdgeInsetsDirectional.only(end: Spacing.sm),
              child: FilterChipComponent(
                label: label,
                labelStyle: secondary ? TextStyles.mini : TextStyles.bodyBold,
                padding: EdgeInsets.symmetric(
                  horizontal: secondary ? Spacing.sm : Spacing.md,
                  vertical: 14,
                ),
                state: active == i
                    ? FilterChipComponentState.selected
                    : FilterChipComponentState.unselected,
                showSelectedTrailing: false,
                onChanged: (_) => setState(() => choose(i)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _tile(int id) {
    final checked = selected.contains(id);
    return Semantics(
      key: ValueKey(id),
      button: true,
      selected: checked,
      child: GestureDetector(
        onTap: () => _tap(id),
        behavior: HitTestBehavior.opaque,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(Radii.sm),
          child: Stack(
            fit: StackFit.expand,
            children: [
              photoThumbnail(widget.files[id]),
              if (!placed && widget.replace == null)
                Positioned(
                  top: 5,
                  right: 5,
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: checked
                          ? context.componentColors.green
                          : Colors.black26,
                      border: checked
                          ? null
                          : Border.all(color: Colors.white, width: 2),
                    ),
                    child: checked
                        ? const HugeIcon(
                            icon: HugeIcons.strokeRoundedTick02,
                            size: 16,
                            color: Colors.white,
                          )
                        : null,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _suggestions(String title, List<int> ids) => Padding(
    padding: const EdgeInsets.only(bottom: Spacing.lg),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyles.bodyBold.copyWith(
                  color: context.componentColors.textBase,
                ),
              ),
            ),
            Text(
              ids.length.toString(),
              style: TextStyles.mini.copyWith(
                color: context.componentColors.textLight,
              ),
            ),
          ],
        ),
        const SizedBox(height: Spacing.sm),
        SizedBox(
          height: 68,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: ids.length,
            separatorBuilder: (_, _) => const SizedBox(width: Spacing.xs),
            itemBuilder: (_, i) => SizedBox(width: 68, child: _tile(ids[i])),
          ),
        ),
      ],
    ),
  );

  Widget _grid(List<int> ids) => SliverGrid.builder(
    itemCount: ids.length,
    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: 4,
      crossAxisSpacing: 4,
      mainAxisSpacing: 4,
    ),
    itemBuilder: (_, i) => _tile(ids[i]),
  );

  Widget _monthGrid(List<TrayDay> days) {
    final heading = DateFormat("EEEE d MMMM", context.strings.localeName);
    final rows = [
      for (final day in days)
        for (var i = 0; i < day.ids.length; i += 4) (day, i),
    ];
    return SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final (day, start) = rows[index];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (start == 0 && day.date != null)
              Padding(
                padding: EdgeInsets.only(
                  top: index == 0 ? 0 : Spacing.sm,
                  bottom: Spacing.sm,
                ),
                child: Text(
                  heading.format(day.date!),
                  style: TextStyles.bodyBold.copyWith(
                    color: context.componentColors.textLight,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(bottom: Spacing.xs),
              child: Row(
                spacing: Spacing.xs,
                children: [
                  for (var i = start; i < start + 4; i++)
                    Expanded(
                      child: AspectRatio(
                        aspectRatio: 1,
                        child: i < day.ids.length ? _tile(day.ids[i]) : null,
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _selection() {
    final s = context.strings;
    final doc = widget.doc;
    final room = doc.classic || widget.page == null
        ? 0
        : doc.room(widget.page!);
    final months = doc.classic
        ? unusedMonths.destinations(selected)
        : <int, int>{};
    final limits = doc.pageLimits(months);
    String description() {
      if (!doc.classic) return s.photobookSelected(count: selected.length);
      final format = DateFormat.LLLL(s.localeName);
      String name(int month) => format.format(DateTime.utc(2000, month));
      if (doc.pages.length == 100) return s.photobookBookFull;
      if (limits.fullMonth case final month?) {
        return doc.monthPages[month] == 8
            ? s.photobookMonthFull(month: name(month))
            : s.photobookMonthSpace(month: name(month));
      }
      if (limits.bookFull) return s.photobookBookSpace;
      final names = months.keys.map(name).toList();
      return s.photobookMonthSelected(
        count: selected.length,
        months: names.length == 1
            ? names.single
            : s.photobookMonthList(
                months: names.take(names.length - 1).join(", "),
                last: names.last,
              ),
      );
    }

    void add(String op) => widget.onEdit({
      "op": op,
      "photos": selected.map((i) => i.toString()).toList(),
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
          child: Text(
            description(),
            style: TextStyles.mini.copyWith(
              color: context.componentColors.textLight,
            ),
          ),
        ),
        Row(
          children: [
            if (room > 0) ...[
              Expanded(
                flex: 12,
                child: ButtonComponent(
                  label: s.photobookAddHere,
                  density: ButtonComponentDensity.compact,
                  variant: ButtonComponentVariant.secondary,
                  isDisabled: selected.length > room,
                  onTap: () => add("add"),
                ),
              ),
              const SizedBox(width: Spacing.sm),
            ],
            Expanded(
              flex: 13,
              child: ButtonComponent(
                label: s.photobookAddPages,
                density: ButtonComponentDensity.compact,
                isDisabled: limits.bookFull || limits.fullMonth != null,
                onTap: () => add("addPages"),
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final doc = widget.doc;
    final ids = placed ? doc.placed.keys : doc.unused;
    String count(String label, int n) =>
        s.photobookFilterCount(label: label, count: n);
    final chips = <int, String>{};
    if (doc.classic) {
      final short = DateFormat.MMM(s.localeName);
      for (final MapEntry(key: month, value: n) in calendar.counts.entries) {
        final label = month == 0
            ? s.photobookUnavailable
            : short.format(DateTime.utc(2000, month));
        chips[month] = count(label, n);
      }
    } else {
      for (final (i, group) in groups.indexed) {
        final n = ids.where(group.contains).length;
        if (n > 0) {
          chips[i] = count(
            [s.photobookYours, s.photobookWithYou, s.photobookMightBelong][i],
            n,
          );
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (suggestions case final rows?) ...[
                      if (rows.nearby.isNotEmpty)
                        _suggestions(s.photobookOtherShots, rows.nearby),
                      if (rows.day.isNotEmpty)
                        _suggestions(s.photobookRestOfDay, rows.day),
                    ],
                    _chips(
                      {
                        0: count(s.photobookUnused, doc.unused.length),
                        1: count(s.photobookPlaced, doc.placed.length),
                      },
                      placed ? 1 : 0,
                      _switchTab,
                    ),
                    if (chips.isNotEmpty) ...[
                      const SizedBox(height: Spacing.sm),
                      _chips(
                        chips,
                        filter,
                        doc.classic
                            ? _chooseMonth
                            : (i) => filter = filter == i ? null : i,
                        secondary: true,
                      ),
                      if (!doc.classic && filter == 2)
                        Padding(
                          padding: const EdgeInsets.only(top: Spacing.sm),
                          child: Text(
                            s.photobookMightBelongHint,
                            style: TextStyles.mini.copyWith(
                              color: context.componentColors.textLight,
                            ),
                          ),
                        ),
                    ],
                    const SizedBox(height: Spacing.md),
                  ],
                ),
              ),
              if (ids.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: Text(s.photobookEmptyTray)),
                )
              else if (doc.classic)
                _monthGrid(calendar.days(filter!))
              else
                _grid(
                  filter == null
                      ? ids.toList()
                      : ids.where(groups[filter!].contains).toList(),
                ),
            ],
          ),
        ),
        if (!placed && selected.isNotEmpty) _selection(),
      ],
    );
  }
}
