import "dart:async";
import "dart:ui" as ui;

import "package:flutter_test/flutter_test.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";

const _red = ui.Color(0xffff0000);
const _blue = ui.Color(0xff0000ff);

Future<ui.Image> _panorama() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawColor(_red, ui.BlendMode.src)
    ..drawRect(
      const ui.Rect.fromLTWH(100, 0, 100, 100),
      ui.Paint()..color = _blue,
    );
  final picture = recorder.endRecording();
  final image = await picture.toImage(200, 100);
  picture.dispose();
  return image;
}

Future<ui.Color> _pixel(ui.Image image, int x, int y) async {
  final pixels = (await image.toByteData())!;
  final rgba = pixels.getUint32((image.width * y + x) * 4);
  return ui.Color((rgba >> 8) | ((rgba & 255) << 24));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("a spread renders the two halves of the same crop", () async {
    final book = Document({
      "safe": 3,
      "variants": [
        {"key": "1-full", "frames": <Json>[]},
      ],
      "book": {
        "photos": [
          {"id": "77"},
        ],
        "pages": [
          for (int i = 0; i < 6; i++)
            {
              "top": "",
              "bottom": "",
              "spread": true,
              "layout": "1-full",
              "slots": [
                {
                  "photo": 0,
                  "rotation": 0,
                  "crop": {"zoom": 1, "x": 0, "y": 0},
                },
              ],
            },
        ],
      },
    });
    await expectLater(
      renderBookPage(book, 2, 100, (_, _) async => null, forPrint: true),
      throwsA(isA<MissingOriginal>().having((e) => e.page, "page", 2)),
    );
    for (final (page, color) in [(2, _red), (3, _blue)]) {
      final image = await renderBookPage(book, page, 100, (_, target) {
        expect(target, const ui.Size(200, 100));
        return _panorama();
      });
      expect(await _pixel(image, 50, 50), color);
      image.dispose();
    }
  });

  test(
    "an edit during rendering discards the stale image and retries",
    () async {
      final deck = _TestDeck();
      addTearDown(deck.dispose);
      Document cover(String text) => Document({
        "book": {
          "pages": [
            {"top": text},
          ],
        },
        "focus": 0,
        "faces": [0],
      });
      deck.accept(cover("First"));
      deck.accept(cover("Revised"));
      deck.first.complete(await _panorama());
      await pumpEventQueue();
      expect(deck.requests, ["First", "Revised"]);
      expect(deck.pages, isEmpty);
    },
  );
}

class _TestDeck extends Deck {
  final first = Completer<ui.Image?>();
  final requests = <String>[];

  @override
  Future<ui.Image?> render(int page, int size) async {
    requests.add(doc.pages[page]["top"] as String);
    if (!first.isCompleted) return first.future;
    return null;
  }
}
