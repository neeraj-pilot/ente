import "package:ente_components/ente_components.dart";
import "package:flutter/widgets.dart";
import "package:photos/ui/viewer/photobook/photobook_accent.dart";

class PhotobookShelf extends StatelessWidget {
  const PhotobookShelf({
    super.key,
    required this.title,
    required this.trailing,
    required this.tiles,
  });

  final String title;
  final Widget trailing;
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PhotobookSectionHeader(title: title, trailing: trailing),
        LayoutBuilder(
          builder: (_, box) {
            final tileWidth =
                (box.maxWidth - Spacing.lg - 3 * Spacing.md) / (3 + 1 / 3);
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: Spacing.md,
                children: [
                  for (final tile in tiles)
                    SizedBox(width: tileWidth, child: tile),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

class PhotobookSectionHeader extends StatelessWidget {
  const PhotobookSectionHeader({super.key, required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  // The row is 44 high so that "See all" is easy to hit, which already leaves 10
  // above and below the 24 high title.
  static const _minHeight = 44.0;
  static const _padding = EdgeInsets.fromLTRB(Spacing.lg, 0, Spacing.lg, 2);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: _padding,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: _minHeight),
        child: Row(
          spacing: Spacing.md,
          children: [
            Text(
              title,
              style: TextStyles.h2.copyWith(
                color: context.componentColors.textBase,
              ),
            ),
            Expanded(
              child: Align(alignment: Alignment.centerRight, child: trailing),
            ),
          ],
        ),
      ),
    );
  }
}

class PhotobookSeeAllButton extends StatelessWidget {
  const PhotobookSeeAllButton({
    super.key,
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            Spacing.lg,
            Spacing.md,
            0,
            Spacing.md,
          ),
          child: Text(
            label,
            style: TextStyles.body.copyWith(
              color: photobookAccentText(context),
            ),
          ),
        ),
      ),
    );
  }
}

class PhotobookFindingTrips extends StatelessWidget {
  const PhotobookFindingTrips({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: Spacing.sm,
      children: [
        const LoadingComponent(size: LoadingComponentSize.small),
        Flexible(
          child: Text(
            label,
            style: TextStyles.mini.copyWith(
              color: context.componentColors.textLight,
            ),
          ),
        ),
      ],
    );
  }
}
