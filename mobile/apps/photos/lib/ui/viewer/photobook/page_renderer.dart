import "dart:math" as math;
import "dart:typed_data";
import "dart:ui" as ui;

import "package:flutter_svg/flutter_svg.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/deck.dart";

const pagePaper = Color(0xfffffefb);
const bookLogo = "packages/ente_components/assets/ente_wordmark.svg";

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

Offset constrainCrop(Offset offset, double zoom, double ratio) {
  final x = (zoom * math.max(1, ratio) - 1) / 2;
  final y = (zoom * math.max(1, 1 / ratio) - 1) / 2;
  return Offset(offset.dx.clamp(-x, x), offset.dy.clamp(-y, y));
}

enum PhotoRender { page, layout, print }

void drawBookPhoto(
  Canvas canvas,
  Rect frame,
  Json slot,
  ui.Image? image,
  PhotoRender target, {
  String? unavailable,
}) {
  if (image == null) {
    canvas.drawRect(frame, Paint()..color = const Color(0xffe7e6df));
    if (unavailable != null) {
      drawBookText(canvas, unavailable, frame, fontSize: 1.8);
    }
    return;
  }
  final crop = slot["crop"] as Json;
  final degrees = slot["rotation"] as int;
  final swapped = degrees % 180 != 0;
  final width = swapped ? image.height : image.width;
  final height = swapped ? image.width : image.height;
  final zoom = _number(crop, "zoom");
  final scale = math.max(frame.width / width, frame.height / height) * zoom;
  var offset = Offset(_number(crop, "x"), _number(crop, "y"));
  if (target == PhotoRender.layout) {
    offset = constrainCrop(
      offset,
      zoom,
      width / height / frame.size.aspectRatio,
    );
  }
  canvas
    ..save()
    ..clipRect(frame)
    ..translate(
      frame.center.dx + offset.dx * frame.width,
      frame.center.dy + offset.dy * frame.height,
    )
    ..rotate(degrees * math.pi / 180)
    ..scale(scale)
    ..drawImage(
      image,
      Offset(-image.width / 2, -image.height / 2),
      Paint()
        ..filterQuality = target == PhotoRender.print
            ? FilterQuality.medium
            : FilterQuality.low,
    )
    ..restore();
}

TextStyle _bookTextStyle(
  double size, {
  bool center = false,
  bool title = false,
}) {
  final heading = center || title;
  return TextStyle(
    fontSize: size,
    height: center ? 1.2 : 1.4,
    fontFamily: heading ? "Outfit" : "Inter",
    package: heading ? "ente_components" : null,
    color: heading ? const Color(0xff2a2a2a) : const Color(0xff555555),
    fontWeight: heading ? FontWeight.w600 : FontWeight.w300,
  );
}

double captionMargin(String field, List<Rect> frames) => field == "center"
    ? 100
    : frames
          .map((f) => field == "top" ? f.top : 100 - f.bottom)
          .reduce(math.min);

Rect captionBounds(Document doc, String field, List<Rect> frames) {
  final safe = _number(doc.data, "safe");
  final margin = captionMargin(field, frames);
  if (field == "center") return Rect.fromLTRB(18, safe, 82, 100 - safe);
  return Rect.fromLTWH(
    safe,
    field == "top" ? safe : 100 - margin + safe,
    100 - 2 * safe,
    margin - 2 * safe,
  );
}

({Rect line, bool shrunk}) drawBookText(
  Canvas? canvas,
  String text,
  Rect frame, {
  double? fontSize,
  bool center = false,
  bool title = false,
  Color? highlight,
}) {
  final size = fontSize ?? (center || title ? 3.2 : 1.6);
  final empty = text.trim().isEmpty;
  if (frame.isEmpty || (empty && highlight == null && canvas != null)) {
    return (line: Rect.zero, shrunk: false);
  }
  final painter = TextPainter(
    text: TextSpan(
      text: empty ? "" : text,
      style: _bookTextStyle(size * 10, center: center, title: title),
    ),
    textDirection: TextDirection.ltr,
    textAlign: TextAlign.center,
  )..layout(maxWidth: center ? frame.width * 10 : double.infinity);
  final heightScale = math.min(.1, frame.height / painter.height);
  final scale = math.min(heightScale, frame.width / painter.width);
  final line = Rect.fromCenter(
    center: frame.center,
    width: frame.width,
    height: math.max(size * 1.4, painter.height * scale),
  );
  if (canvas != null) {
    if (highlight != null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(line.inflate(.6), const Radius.circular(.8)),
        Paint()..color = highlight,
      );
    }
    canvas
      ..save()
      ..translate(frame.center.dx, frame.center.dy)
      ..scale(scale);
    painter.paint(canvas, Offset(-painter.width / 2, -painter.height / 2));
    canvas.restore();
  }
  painter.dispose();
  return (line: line, shrunk: !empty && scale < (center ? .1 : heightScale));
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
  String? unavailable,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawColor(forPrint ? Colors.white : pagePaper, BlendMode.src)
    ..scale(size / 100);
  try {
    await _drawPage(canvas, doc, index, size, load, forPrint, unavailable);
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
  String? unavailable,
) async {
  final page = doc.pages[index];
  final slots = doc.slots(index);
  final frames = doc.frames(index);
  for (int i = 0; i < slots.length; i++) {
    final slot = slots[i];
    final id = doc.photoId(slot);
    final frame = frames[i];
    final rotated = (slot["rotation"] as int) % 180 != 0;
    final target =
        (rotated ? frame.size.flipped : frame.size) *
        (size * _number(slot["crop"] as Json, "zoom") / 100);
    final image = await load(id, target);
    if (forPrint && image == null) throw MissingOriginal(index, i);
    try {
      drawBookPhoto(
        canvas,
        frame,
        slot,
        image,
        forPrint ? PhotoRender.print : PhotoRender.page,
        unavailable: unavailable,
      );
    } finally {
      image?.dispose();
    }
  }
  for (final field in doc.captionFields(index)) {
    drawBookText(
      canvas,
      page[field] as String,
      captionBounds(doc, field, frames),
      center: field == "center",
      title: doc.isHeading(index, field),
    );
  }
  if (index == doc.pages.length - 1) {
    final logo = await vg.loadPicture(const SvgAssetLoader(bookLogo), null);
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
  const MissingOriginal(this.page, this.slot);

  final int page, slot;
}
