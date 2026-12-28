import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";

class PageSoundSwitch extends StatelessWidget {
  const PageSoundSwitch(this.settings, {super.key});

  final LocalSettings settings;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: StatefulBuilder(
      builder: (context, setState) {
        Future<void> toggle() async {
          await settings.setPhotobookPageSound(!settings.photobookPageSound);
          if (context.mounted) setState(() {});
        }

        return MenuComponent(
          title: context.strings.photobookPageSound,
          onTap: toggle,
          trailing: ToggleSwitchComponent.async(
            value: () => settings.photobookPageSound,
            onChanged: toggle,
            showStateIcon: false,
          ),
        );
      },
    ),
  );
}

class EditorHeader extends StatelessWidget {
  const EditorHeader({
    required this.deck,
    required this.onBack,
    required this.onHistory,
    this.onTitle,
    this.draftTitle,
    this.page,
    this.moving = false,
    this.preview = 0,
    this.rail = false,
    super.key,
  });

  final AlbumDeck deck;
  final VoidCallback onBack;
  final ValueChanged<bool>? onHistory;
  final VoidCallback? onTitle;
  final String? draftTitle;
  final int? page;
  final bool moving;
  final double preview;
  final bool rail;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final doc = deck.doc;
    final editing = page != null;
    Widget button(String label, List<List<dynamic>> icon, VoidCallback? tap) =>
        IconButtonComponent(
          icon: HugeIcon(icon: icon),
          size: 44,
          iconSize: 20,
          tooltip: label,
          variant: IconButtonComponentVariant.primary,
          shouldSurfaceExecutionStates: false,
          onTap: tap,
        );
    final close = button(
      editing ? s.back : s.close,
      editing
          ? HugeIcons.strokeRoundedArrowLeft02
          : HugeIcons.strokeRoundedCancel01,
      onBack,
    );
    final history = [
      for (final redo in [false, true])
        button(
          redo ? s.redo : s.undo,
          redo ? HugeIcons.strokeRoundedRedo03 : HugeIcons.strokeRoundedUndo03,
          onHistory != null && doc.data[redo ? "redo" : "undo"] == true
              ? () => onHistory!(redo)
              : null,
        ),
    ];
    if (rail) {
      return LayoutBuilder(
        builder: (_, box) => Column(
          children: [
            if (box.maxHeight >= 44) close,
            const Spacer(),
            if (preview < 1 && box.maxHeight >= 3 * 44 + Spacing.sm)
              Opacity(
                opacity: 1 - preview,
                child: Column(spacing: Spacing.sm, children: history),
              ),
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final padding = ((box.maxHeight - 44) / 2).clamp(0.0, Spacing.sm);
        final width = box.maxWidth - 2 * Spacing.lg;
        final scale = (box.maxHeight / 44).clamp(0.0, 1.0);
        return Padding(
          padding: EdgeInsets.symmetric(
            horizontal: Spacing.lg,
            vertical: padding,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox(
              width: scale > 0 ? width / scale : width,
              child: Row(
                children: [
                  close,
                  Expanded(
                    child: IgnorePointer(
                      ignoring: preview > 0,
                      child: Opacity(
                        opacity: 1 - preview,
                        child: Row(
                          spacing: Spacing.sm,
                          children: [
                            const SizedBox(width: 52),
                            Expanded(
                              child: EditorTitle(
                                deck,
                                onTitle,
                                page: page,
                                draft: draftTitle,
                                moving: moving,
                              ),
                            ),
                            ...history,
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class EditorTitle extends StatelessWidget {
  const EditorTitle(
    this.deck,
    this.onTap, {
    this.page,
    this.draft,
    this.moving = false,
    this.inline = false,
    super.key,
  });

  final AlbumDeck deck;
  final VoidCallback? onTap;
  final int? page;
  final String? draft;
  final bool moving;
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = context.componentColors;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: ValueListenableBuilder(
        valueListenable: deck.status,
        builder: (_, status, _) {
          final value = draft ?? deck.doc.title;
          final title = value.isEmpty ? s.photobookUntitled : value;
          final label = moving
              ? s.photobookMoving
              : switch (status) {
                  BookStatus.saved => page != null ? title : s.photobookSaved,
                  BookStatus.saving => s.photobookSaving,
                  BookStatus.saveFailed => s.photobookSaveError,
                  BookStatus.previews => s.photobookPreviews,
                  BookStatus.missing => s.photobookMissingPhotos,
                };
          final style = TextStyles.mini.copyWith(
            color: status == BookStatus.saveFailed
                ? colors.warning
                : colors.textLight,
          );
          if (inline) {
            return Center(
              child: Text.rich(
                TextSpan(
                  text: page == null ? title : deck.doc.label(page!, s),
                  children: [
                    if (page != null && (moving || status != BookStatus.saved))
                      TextSpan(text: " · $title", style: style),
                    TextSpan(text: " · $label", style: style),
                  ],
                ),
                style: TextStyles.mini.copyWith(
                  color: colors.textBase,
                  fontWeight: FontWeight.bold,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  page == null ? title : deck.doc.label(page!, s),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.bodyBold.copyWith(color: colors.textBase),
                ),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: status == BookStatus.saved ? 1 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class EditorTool extends StatelessWidget {
  const EditorTool(
    this.label,
    this.icon,
    this.onTap, {
    this.color,
    this.count,
    super.key,
  });

  final String label;
  final List<List<dynamic>> icon;
  final VoidCallback? onTap;
  final Color? color;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final ink = onTap == null
        ? context.componentColors.textLighter
        : color ?? context.componentColors.textBase;
    return Expanded(
      child: Semantics(
        button: true,
        enabled: onTap != null,
        child: InkWell(
          borderRadius: Radii.buttonBorder,
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 53),
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Badge(
                  isLabelVisible: (count ?? 0) > 0,
                  alignment: Alignment.topRight,
                  offset: const Offset(16, -6),
                  textColor: Colors.white,
                  textStyle: TextStyles.mini.copyWith(
                    decoration: TextDecoration.none,
                  ),
                  backgroundColor: context.componentColors.greenDark,
                  label: count == null
                      ? null
                      : Text(count! > 99 ? "99+" : "$count"),
                  child: HugeIcon(icon: icon, size: 19, color: ink),
                ),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: TextStyles.mini.copyWith(color: ink),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class EditorBar extends StatelessWidget {
  const EditorBar({
    required this.child,
    this.bottom = false,
    this.dark = false,
    this.inset = true,
    super.key,
  });

  final Widget child;
  final bool bottom;
  final bool dark;
  final bool inset;

  @override
  Widget build(BuildContext context) {
    final radius = bottom
        ? const BorderRadius.vertical(top: Radius.circular(Radii.sheet))
        : Radii.buttonBorder;
    return Container(
      margin: bottom || !inset
          ? null
          : const EdgeInsets.symmetric(horizontal: Spacing.lg),
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: bottom
            ? const [BoxShadow(color: Color(0x10000000), blurRadius: 20)]
            : Shadows.soft,
      ),
      child: Material(
        color: dark ? fillDarkestDark : context.componentColors.fillLight,
        borderRadius: radius,
        child: SafeArea(
          top: false,
          bottom: bottom,
          maintainBottomViewPadding: true,
          child: Padding(
            padding: bottom
                ? const EdgeInsets.symmetric(
                    horizontal: Spacing.lg,
                    vertical: Spacing.md,
                  )
                : const EdgeInsets.symmetric(vertical: 3),
            child: child,
          ),
        ),
      ),
    );
  }
}
