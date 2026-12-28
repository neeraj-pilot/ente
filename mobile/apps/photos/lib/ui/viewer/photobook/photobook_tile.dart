import "package:ente_components/ente_components.dart";
import "package:flutter/widgets.dart";
import "package:photos/ui/viewer/photobook/photobook_cover.dart";
import "package:photos/ui/viewer/photobook/photobook_models.dart";

const _coverPadding = EdgeInsets.only(right: Spacing.xs, bottom: Spacing.md);
const _lineGap = 2.0;

class PhotobookTile extends StatelessWidget {
  const PhotobookTile({super.key, required this.book, required this.onTap});

  final Photobook book;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;

    return MergeSemantics(
      child: Semantics(
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: _coverPadding,
                child: PhotobookCover(cover: book.cover),
              ),
              Text(
                book.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.body.copyWith(color: colors.textBase),
              ),
              const SizedBox(height: _lineGap),
              Text(
                book.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.mini.copyWith(color: colors.textLight),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// As tall as a [PhotobookTile], so nothing moves when the real tiles arrive.
class PhotobookTilePlaceholder extends StatelessWidget {
  const PhotobookTilePlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    final color = context.componentColors.strokeFaint;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: _coverPadding,
          child: AspectRatio(
            aspectRatio: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: color,
                borderRadius: photobookCoverRadius,
              ),
            ),
          ),
        ),
        _bar(color, line: TextStyles.body, width: 72, height: 12),
        const SizedBox(height: _lineGap),
        _bar(color, line: TextStyles.mini, width: 92, height: 10),
      ],
    );
  }

  Widget _bar(
    Color color, {
    required TextStyle line,
    required double width,
    required double height,
  }) {
    return Stack(
      alignment: Alignment.centerLeft,
      children: [
        Text(" ", style: line),
        Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(height / 2),
          ),
        ),
      ],
    );
  }
}
