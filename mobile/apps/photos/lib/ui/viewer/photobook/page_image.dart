import "package:material_ui/material_ui.dart";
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
