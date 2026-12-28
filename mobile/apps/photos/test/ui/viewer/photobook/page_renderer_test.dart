import "dart:async";
import "dart:typed_data";
import "dart:ui" as ui;

import "package:flutter_test/flutter_test.dart";
import "package:photos/ui/viewer/photobook/caption.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";

import "../../component_fonts.dart";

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

  test("printing stays one page ahead and waits for the last write", () async {
    final writes = List.generate(3, (_) => Completer<void>());
    final rendered = <int>[];
    var finished = false;
    final done = renderPrintPages(
      count: writes.length,
      render: (i) async {
        rendered.add(i);
        return Uint8List(4);
      },
      encode: (i, _) => writes[i].future,
    ).whenComplete(() => finished = true);
    await pumpEventQueue();
    expect(rendered, [0, 1]);
    writes[0].complete();
    writes[1].complete();
    await pumpEventQueue();
    expect(finished, isFalse);
    writes.last.complete();
    await done;
  });

  for (final failed in ["render", "encode"]) {
    test("$failed failure waits for the other print operation", () async {
      final render = Completer<Uint8List>();
      final encode = Completer<void>();
      final error = StateError(failed);
      var finished = false;
      final done = renderPrintPages(
        count: 2,
        render: (i) => i == 0 ? Future.value(Uint8List(4)) : render.future,
        encode: (_, _) => encode.future,
      ).whenComplete(() => finished = true);
      final check = expectLater(done, throwsA(same(error)));
      await pumpEventQueue();
      final failRender = failed == "render";
      (failRender ? render : encode).completeError(error);
      await pumpEventQueue();
      expect(finished, isFalse);
      if (failRender) {
        encode.complete();
      } else {
        render.complete(Uint8List(4));
      }
      await check;
    });
  }

  test("a layout preview fits an existing pan to its new frame", () async {
    final photo = await _panorama();
    final recorder = ui.PictureRecorder();
    drawBookPhoto(
      ui.Canvas(recorder),
      const ui.Rect.fromLTWH(0, 0, 200, 100),
      {
        "rotation": 0,
        "crop": {"zoom": 1, "x": .5, "y": 0},
      },
      photo,
      PhotoRender.layout,
    );
    final picture = recorder.endRecording();
    final preview = await picture.toImage(200, 100);
    picture.dispose();
    photo.dispose();
    addTearDown(preview.dispose);
    expect(await _pixel(preview, 10, 50), _red);
    expect(await _pixel(preview, 190, 50), _blue);
  });

  test("month names print in one line at cover size", () async {
    await loadComponentFont("Outfit", ["SemiBold"]);
    final book = Document({
      "safe": 1000 / 210,
      "variants": [
        {
          "key": "1-padded",
          "frames": [
            {"x": 14, "y": 14, "width": 72, "height": 72},
          ],
        },
      ],
      "book": {
        "photos": [
          {"id": "77"},
        ],
        "pages": [
          for (var i = 0; i < 5; i++)
            {
              if (i == 2) "month": 9,
              "top": "",
              "bottom": "",
              "layout": "1-padded",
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
    Future<ui.Rect> ink(int page, String text, {bool print = true}) async {
      book.pages[page]["top"] = text;
      final image = await renderBookPage(
        book,
        page,
        1000,
        (_, _) => _panorama(),
        forPrint: print,
      );
      final bytes = (await image.toByteData())!;
      image.dispose();
      var left = 1000, top = 140, right = 0, bottom = 0;
      for (var y = 0; y < 139; y++) {
        for (var x = 0; x < 1000; x++) {
          if (bytes.getUint8((y * 1000 + x) * 4) >= 160) continue;
          if (x < left) left = x;
          if (x > right) right = x;
          if (y < top) top = y;
          if (y > bottom) bottom = y;
        }
      }
      return ui.Rect.fromLTRB(
        left.toDouble(),
        top.toDouble(),
        right.toDouble(),
        bottom.toDouble(),
      );
    }

    for (final name in [
      "septiembre",
      "septembre",
      "marraskuu",
      "październik",
    ]) {
      final cover = await ink(0, name);
      final opener = await ink(2, name);
      expect(opener, cover);
      expect(opener.height, inInclusiveRange(18, 35));
      expect(opener.left, greaterThan(47));
      expect(opener.right, lessThan(953));
      expect(
        measureCaption(book, 2, "top", name),
        measureCaption(book, 0, "top", name),
      );
      expect(measureCaption(book, 2, "top", name).shrunk, isFalse);
    }
    final preview = await ink(2, "September", print: false);
    expect(preview, await ink(0, "September"));
    expect(
      preview.height,
      greaterThan((await ink(3, "September")).height * 1.5),
    );
  });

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
            {"top": text, "slots": <Json>[]},
          ],
        },
        "focus": 0,
        "faces": [0],
      });
      deck.accept(cover("First"));
      deck.accept(cover("Revised"));
      deck.first.complete(await _panorama());
      await pumpEventQueue();
      expect(deck.requests, [
        ("First", 768),
        ("Revised", 768),
        ("Revised", 144),
      ]);
      expect(deck.pages, isEmpty);
    },
  );
}

class _TestDeck extends Deck {
  final first = Completer<ui.Image?>();
  final requests = <(String, int)>[];

  @override
  Future<ui.Image?> render(int page, int size) async {
    requests.add((doc.pages[page]["top"] as String, size));
    if (!first.isCompleted) return first.future;
    return null;
  }
}
