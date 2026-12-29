import "package:ente_components/ente_components.dart";
import "package:flutter/widgets.dart";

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
