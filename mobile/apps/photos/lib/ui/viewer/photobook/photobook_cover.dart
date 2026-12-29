import "package:ente_components/ente_components.dart";
import "package:flutter/widgets.dart";
import "package:photos/models/file/file.dart";
import "package:photos/ui/viewer/photobook/page_image.dart";

const photobookCoverRadius = BorderRadius.horizontal(
  left: Radius.circular(2),
  right: Radius.circular(Radii.xs),
);

class PhotobookCover extends StatelessWidget {
  const PhotobookCover({super.key, required this.cover});

  final EnteFile cover;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;

    return AspectRatio(
      aspectRatio: 1,
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          const Positioned(
            top: 3,
            right: -3,
            bottom: 3,
            width: 5,
            child: DecoratedBox(decoration: _pageBlock),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.strokeFaint,
              borderRadius: photobookCoverRadius,
              boxShadow: _shadow,
            ),
          ),
          ClipRRect(
            borderRadius: photobookCoverRadius,
            child: Stack(
              fit: StackFit.expand,
              children: [
                photoThumbnail(cover),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: 0.075,
                    heightFactor: 1,
                    child: DecoratedBox(decoration: _hinge),
                  ),
                ),
                const DecoratedBox(decoration: _sheen),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

const _shadow = [
  BoxShadow(color: Color(0x33000000), blurRadius: 13, offset: Offset(0, 8)),
  BoxShadow(color: Color(0x2E000000), blurRadius: 2, offset: Offset(0, 1)),
];

const _paper = Color(0xFFF1EDE4);
const _paperEdge = Color(0xFFC9C2B3);

const _pageBlock = BoxDecoration(
  borderRadius: BorderRadius.horizontal(right: Radius.circular(2)),
  gradient: LinearGradient(
    colors: [_paper, _paper, _paperEdge, _paperEdge],
    stops: [0, 0.8, 0.8, 1],
  ),
);

const _hinge = BoxDecoration(
  gradient: LinearGradient(
    colors: [
      Color(0x47000000),
      Color(0x00000000),
      Color(0x2EFFFFFF),
      Color(0x24000000),
      Color(0x00000000),
    ],
    stops: [0, 0.3, 0.48, 0.66, 1],
  ),
);

const _sheen = BoxDecoration(
  gradient: LinearGradient(
    begin: Alignment(-1.2, -0.56),
    end: Alignment(1.2, 0.56),
    colors: [Color(0x29FFFFFF), Color(0x00FFFFFF)],
    stops: [0, 0.36],
  ),
);
