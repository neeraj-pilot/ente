import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photos/ui/viewer/photobook/deck.dart';
import 'package:photos/ui/viewer/photobook/motion.dart';

Offset _constrain(Offset offset, double zoom, double ratio) {
  final x = (zoom * math.max(1, ratio) - 1) / 2;
  final y = (zoom * math.max(1, 1 / ratio) - 1) / 2;
  return Offset(offset.dx.clamp(-x, x), offset.dy.clamp(-y, y));
}

class CropScreen extends StatefulWidget {
  const CropScreen({
    required this.loadImage,
    required this.slot,
    required this.aspect,
    super.key,
  });
  final Future<ui.Image?> Function() loadImage;
  final Json slot;
  final double aspect;
  @override
  State<CropScreen> createState() => _CropState();
}

class _CropState extends State<CropScreen> with SingleTickerProviderStateMixin {
  ui.Image? image;
  late final turns = (widget.slot['rotation'] as int) ~/ 90;
  late final crop = widget.slot['crop'] as Json;
  late double zoom = (crop['zoom'] as num).toDouble();
  late Offset offset = Offset(
    (crop['x'] as num).toDouble(),
    (crop['y'] as num).toDouble(),
  );
  bool loading = true;
  double initial = 1;
  Offset origin = Offset.zero;
  final timing = DragTiming();
  late final ticker = createTicker(_tick);
  late (double, Offset) previous, latest;
  double get ratio {
    final photo = image!;
    return (turns.isOdd
            ? photo.height / photo.width
            : photo.width / photo.height) /
        widget.aspect;
  }

  void _tick(Duration _) {
    final t = timing.sample(
      SchedulerBinding.instance.currentSystemFrameTimeStamp,
    );
    if (timing.idle) ticker.stop();
    final scale = (latest.$1 + (latest.$1 - previous.$1) * t).clamp(1.0, 4.0);
    final shift = _constrain(
      latest.$2 + (latest.$2 - previous.$2) * t,
      scale,
      ratio,
    );
    if (zoom == scale && offset == shift) return;
    setState(() {
      zoom = scale;
      offset = shift;
    });
  }

  @override
  void initState() {
    super.initState();
    widget.loadImage().then((photo) {
      if (!mounted) {
        photo?.dispose();
        return;
      }
      setState(() {
        image = photo;
        loading = false;
      });
    });
  }

  @override
  void dispose() {
    ticker.dispose();
    image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final photo = image;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Crop and zoom'),
        actions: [
          TextButton(
            onPressed: photo == null
                ? null
                : () => Navigator.pop(context, {
                    'zoom': zoom,
                    'x': offset.dx,
                    'y': offset.dy,
                  }),
            child: const Text('Done'),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: photo == null
                    ? (loading
                          ? const CircularProgressIndicator()
                          : const Text('Waiting for this photo'))
                    : AspectRatio(
                        aspectRatio: widget.aspect,
                        child: LayoutBuilder(
                          builder: (context, box) {
                            final w = box.maxWidth, h = box.maxHeight;
                            Offset relative(Offset v) =>
                                Offset(v.dx / w - .5, v.dy / h - .5);
                            return GestureDetector(
                              onScaleStart: (details) {
                                timing.start(details.sourceTimeStamp);
                                previous = latest = (zoom, offset);
                                initial = zoom;
                                origin =
                                    (relative(details.localFocalPoint) -
                                        offset) /
                                    zoom;
                              },
                              onScaleUpdate: (details) {
                                timing.move(details.sourceTimeStamp);
                                final scale = (initial * details.scale).clamp(
                                  1.0,
                                  4.0,
                                );
                                final shift =
                                    relative(details.localFocalPoint) -
                                    origin * scale;
                                previous = latest;
                                latest = (
                                  scale,
                                  _constrain(shift, scale, ratio),
                                );
                                if (!ticker.isActive) ticker.start();
                              },
                              onScaleEnd: (_) {
                                ticker.stop();
                                setState(() {
                                  zoom = latest.$1;
                                  offset = latest.$2;
                                });
                              },
                              child: ClipRect(
                                child: Transform.translate(
                                  offset: Offset(offset.dx * w, offset.dy * h),
                                  child: Transform.scale(
                                    scale: zoom,
                                    child: FittedBox(
                                      fit: BoxFit.cover,
                                      child: RotatedBox(
                                        quarterTurns: turns,
                                        child: RawImage(
                                          image: photo,
                                          filterQuality: FilterQuality.low,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
              ),
            ),
            Text(
              '${zoom.toStringAsFixed(2)}×  ·  Pinch to zoom and drag to position',
            ),
            TextButton(
              onPressed: () => setState(() {
                zoom = 1;
                offset = Offset.zero;
              }),
              child: const Text('Reset'),
            ),
          ],
        ),
      ),
    );
  }
}
