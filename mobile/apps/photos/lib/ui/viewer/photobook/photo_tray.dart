import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/src/rust/api/memories_api.dart" show TripBook;
import "package:photos/ui/viewer/photobook/deck.dart";

class PhotoTray extends StatefulWidget {
  const PhotoTray({
    required this.doc,
    required this.trip,
    required this.page,
    required this.replace,
    required this.thumbnail,
    required this.onPage,
    required this.onEdit,
    super.key,
  });

  final Document doc;
  final TripBook? trip;
  final int? page, replace;
  final Widget Function(int) thumbnail;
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

  void _tap(int id) {
    if (widget.replace case final slot?) {
      if (widget.doc.ids(widget.page!).elementAt(slot) == id) return;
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
              padding: const EdgeInsetsDirectional.only(end: Spacing.sm),
              child: FilterChipComponent(
                label: label,
                labelStyle: secondary ? TextStyles.mini : TextStyles.bodyBold,
                padding: EdgeInsets.symmetric(
                  horizontal: secondary ? Spacing.sm : Spacing.md,
                  vertical: Spacing.sm,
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
              widget.thumbnail(id),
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

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final doc = widget.doc;
    final ids = placed ? doc.placed.keys : doc.unused;
    final list = filter == null
        ? ids.toList()
        : ids.where(groups[filter!].contains).toList();
    final room = widget.page == null ? 0 : doc.room(widget.page!);
    String count(String label, int n) =>
        s.photobookFilterCount(label: label, count: n);
    final chips = <int, String>{};
    for (final (i, group) in groups.indexed) {
      final n = ids.where(group.contains).length;
      if (n > 0) {
        chips[i] = count(
          [s.photobookYours, s.photobookWithYou, s.photobookMightBelong][i],
          n,
        );
      }
    }
    void add(String op) => widget.onEdit({
      "op": op,
      "photos": selected.map((i) => i.toString()).toList(),
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _chips(
          {
            0: count(s.photobookUnused, doc.unused.length),
            1: count(s.photobookPlaced, doc.placed.length),
          },
          placed ? 1 : 0,
          (i) {
            placed = i == 1;
            filter = null;
          },
        ),
        if (chips.isNotEmpty) ...[
          const SizedBox(height: Spacing.sm),
          _chips(
            chips,
            filter,
            (i) => filter = filter == i ? null : i,
            secondary: true,
          ),
          if (filter == 2)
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
        Expanded(
          child: list.isEmpty
              ? Center(child: Text(s.photobookEmptyTray))
              : GridView.builder(
                  padding: EdgeInsets.zero,
                  itemCount: list.length,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 4,
                    crossAxisSpacing: 4,
                    mainAxisSpacing: 4,
                  ),
                  itemBuilder: (_, i) => _tile(list[i]),
                ),
        ),
        if (!placed && selected.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
            child: Text(
              s.photobookSelected(count: selected.length),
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
                  isDisabled: !doc.canInsert,
                  onTap: () => add("addPages"),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
