import "package:ente_components/ente_components.dart";
import "package:flutter/widgets.dart";

const _columns = 3;
const _columnGap = 17.0;

class PhotobookSliverGrid extends StatelessWidget {
  const PhotobookSliverGrid({super.key, required this.tiles});

  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) {
    return SliverList.separated(
      itemCount: (tiles.length / _columns).ceil(),
      separatorBuilder: (_, _) => const SizedBox(height: Spacing.xl),
      itemBuilder: (_, row) {
        final first = row * _columns;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: _columnGap,
          children: [
            for (var index = first; index < first + _columns; index++)
              Expanded(
                child: index < tiles.length ? tiles[index] : const SizedBox(),
              ),
          ],
        );
      },
    );
  }
}
