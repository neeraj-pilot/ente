import "package:ente_components/ente_components.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/constants.dart";
import "package:photos/models/file/file.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/ui/viewer/photobook/deck.dart";

class PageImage extends StatelessWidget {
  const PageImage(
    this.deck,
    this.page, {
    this.filterQuality = FilterQuality.medium,
    super.key,
  });
  final Deck deck;
  final int page;
  final FilterQuality filterQuality;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: deck.tile(page),
    builder: (_, image, _) =>
        RawImage(image: image, fit: BoxFit.cover, filterQuality: filterQuality),
  );
}

Widget pageThumbnail(Deck deck, int? page, double size) => Container(
  width: size,
  height: size,
  decoration: const BoxDecoration(color: Colors.white, boxShadow: Shadows.soft),
  child: page == null ? null : PageImage(deck, page),
);

Widget photoThumbnail(EnteFile? file) => file == null
    ? const Icon(Icons.broken_image_outlined)
    : ThumbnailWidget(
        file,
        rawThumbnail: true,
        thumbnailSize: thumbnailLargeSize,
        useRequestedThumbnailSizeForLocalCache: true,
        useCachedThumbnailAsPlaceholder: true,
      );
