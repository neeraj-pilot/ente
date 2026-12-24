import "dart:math" as math;
import "dart:typed_data";
import "dart:ui" as ui;

import "package:flutter_svg/flutter_svg.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/deck.dart";

Future<ui.Image> decodePreview(
  ui.ImmutableBuffer bytes,
  int edge, {
  Size? fill,
}) async {
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = await ui.ImageDescriptor.encoded(bytes);
    final width = descriptor.width;
    final height = descriptor.height;
    final scale = math.min(1.0, edge / math.max(width, height));
    final target = fill == null
        ? scale
        : math.min(scale, math.max(fill.width / width, fill.height / height));
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (width * target).round()),
      targetHeight: math.max(1, (height * target).round()),
    );
    return (await codec.getNextFrame()).image;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    bytes.dispose();
  }
}

double _number(Json json, String key) => (json[key] as num).toDouble();

void _photo(
  Canvas canvas,
  Rect frame,
  Json slot,
  ui.Image? image,
  bool forPrint,
) {
  if (image == null) {
    canvas.drawRect(frame, Paint()..color = const Color(0xffe7e6df));
    _text(canvas, "Photo unavailable", frame, 1.8);
    return;
  }
  final crop = slot["crop"] as Json;
  final degrees = slot["rotation"] as int;
  final swapped = degrees % 180 != 0;
  final scale =
      math.max(
        frame.width / (swapped ? image.height : image.width),
        frame.height / (swapped ? image.width : image.height),
      ) *
      _number(crop, "zoom");
  canvas
    ..save()
    ..clipRect(frame)
    ..translate(
      frame.center.dx + _number(crop, "x") * frame.width,
      frame.center.dy + _number(crop, "y") * frame.height,
    )
    ..rotate(degrees * math.pi / 180)
    ..scale(scale)
    ..drawImage(
      image,
      Offset(-image.width / 2, -image.height / 2),
      Paint()
        ..filterQuality = forPrint ? FilterQuality.medium : FilterQuality.low,
    )
    ..restore();
}

void _text(
  Canvas canvas,
  String text,
  Rect frame,
  double fontSize, {
  bool center = false,
  bool title = false,
}) {
  if (text.trim().isEmpty || frame.isEmpty) return;
  final heading = center || title;
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontSize: fontSize * 10,
        height: center ? 1.2 : 1.4,
        fontFamily: heading ? "Outfit" : "Inter",
        package: heading ? "ente_components" : null,
        color: heading ? const Color(0xff2a2a2a) : const Color(0xff555555),
        fontWeight: heading ? FontWeight.w600 : FontWeight.w300,
      ),
    ),
    textDirection: TextDirection.ltr,
    textAlign: TextAlign.center,
  )..layout(maxWidth: center ? frame.width * 10 : double.infinity);
  final scale = math.min(
    .1,
    math.min(frame.width / painter.width, frame.height / painter.height),
  );
  canvas
    ..save()
    ..translate(frame.center.dx, frame.center.dy)
    ..scale(scale);
  painter.paint(canvas, Offset(-painter.width / 2, -painter.height / 2));
  canvas.restore();
  painter.dispose();
}

Future<void> renderPrintPages({
  required int count,
  required Future<Uint8List> Function(int index) render,
  required Future<void> Function(int index, Uint8List rgba) encode,
}) async {
  Future<void>? encoding;
  for (var i = 0; i < count; i++) {
    late final Uint8List pixels;
    Future<void> prepare() async {
      pixels = await render(i);
    }

    await Future.wait([?encoding, prepare()]);
    encoding = encode(i, pixels);
  }
  await encoding;
}

Future<ui.Image> renderBookPage(
  Document doc,
  int index,
  int size,
  Future<ui.Image?> Function(int, Size) load, {
  bool forPrint = false,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawColor(
      forPrint ? Colors.white : const Color(0xfffffefb),
      BlendMode.src,
    )
    ..scale(size / 100);
  try {
    await _drawPage(canvas, doc, index, size, load, forPrint);
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(size, size);
    } finally {
      picture.dispose();
    }
  } finally {
    if (recorder.isRecording) recorder.endRecording().dispose();
  }
}

Future<void> _drawPage(
  Canvas canvas,
  Document doc,
  int index,
  int size,
  Future<ui.Image?> Function(int, Size) load,
  bool forPrint,
) async {
  final page = doc.pages[index];
  final slots = doc.slots(index);
  final safe = _number(doc.data, "safe");
  if (slots.isEmpty) {
    _text(
      canvas,
      page["center"] as String,
      Rect.fromLTRB(18, safe, 82, 100 - safe),
      3.2,
      center: true,
    );
  } else {
    final frames = doc.frames(index);
    double top = 100, bottom = 100;
    for (int i = 0; i < slots.length; i++) {
      final slot = slots[i];
      final id = doc.photoId(slot);
      final frame = frames[i];
      top = math.min(top, frame.top);
      bottom = math.min(bottom, 100 - frame.bottom);
      final rotated = (slot["rotation"] as int) % 180 != 0;
      final target =
          (rotated ? frame.size.flipped : frame.size) *
          (size * _number(slot["crop"] as Json, "zoom") / 100);
      final image = await load(id, target);
      if (forPrint && image == null) throw MissingOriginal(index);
      try {
        _photo(canvas, frame, slot, image, forPrint);
      } finally {
        image?.dispose();
      }
    }
    final heading = index == 0;
    for (final (key, margin) in [("top", top), ("bottom", bottom)]) {
      final bounds = Rect.fromLTWH(
        safe,
        key == "top" ? safe : 100 - margin + safe,
        100 - 2 * safe,
        margin - 2 * safe,
      );
      _text(
        canvas,
        page[key] as String,
        bounds,
        heading ? 3.2 : 1.6,
        title: heading,
      );
    }
  }
  if (index == doc.pages.length - 1) {
    final logo = await vg.loadPicture(
      const SvgAssetLoader("packages/ente_components/assets/ente_wordmark.svg"),
      null,
    );
    final frame = frameRect(doc.data["branding"] as Json);
    canvas
      ..translate(frame.left, frame.top)
      ..scale(frame.width / logo.size.width, frame.height / logo.size.height)
      ..saveLayer(
        Offset.zero & logo.size,
        Paint()
          ..colorFilter = const ColorFilter.mode(Colors.black, BlendMode.srcIn),
      )
      ..drawPicture(logo.picture)
      ..restore();
    logo.picture.dispose();
  }
}

class MissingOriginal implements Exception {
  const MissingOriginal(this.page);

  final int page;
}
