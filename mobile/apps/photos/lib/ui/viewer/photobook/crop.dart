import 'dart:ui' as ui;

import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photos/ui/viewer/photobook/deck.dart';
import 'package:photos/ui/viewer/photobook/motion.dart';
import 'package:photos/ui/viewer/photobook/page_renderer.dart';

class InlineCrop extends StatefulWidget {
  const InlineCrop({
    required this.loadImage,
    required this.slot,
    required this.frame,
    required this.edge,
    required this.onDone,
    required this.landscape,
    super.key,
  });
  final Future<ui.Image?> Function() loadImage;
  final Json slot;
  final Rect frame;
  final double edge;
  final bool landscape;
  final Future<void> Function(Json) onDone;
  @override
  State<InlineCrop> createState() => _CropState();
}

class _CropState extends State<InlineCrop> with SingleTickerProviderStateMixin {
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
        widget.frame.size.aspectRatio;
  }

  void _tick(Duration _) {
    final t = timing.sample(
      SchedulerBinding.instance.currentSystemFrameTimeStamp,
    );
    if (timing.idle) ticker.stop();
    final scale = (latest.$1 + (latest.$1 - previous.$1) * t).clamp(1.0, 4.0);
    final shift = constrainCrop(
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
    final s = context.strings;
    final spread = widget.frame.width == 200;
    final frame = spread
        ? Rect.fromLTWH(0, 0, widget.edge, widget.edge / 2)
        : scaledFrame(widget.frame, widget.edge);
    final canvas = SizedBox(
      width: widget.edge,
      height: spread ? frame.height : widget.edge,
      child: Stack(
        children: [
          const Positioned.fill(child: ColoredBox(color: Colors.black26)),
          Positioned.fromRect(
            rect: frame,
            child: photo == null
                ? Center(
                    child: loading
                        ? const CircularProgressIndicator()
                        : ColoredBox(
                            color: Colors.white,
                            child: Text(
                              s.photobookPhotoError,
                              style: TextStyles.mini.copyWith(
                                color: textBaseLight,
                              ),
                            ),
                          ),
                  )
                : _frame(photo, frame.size),
          ),
        ],
      ),
    );
    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: Spacing.md),
        Text(
          s.photobookCropHint,
          textAlign: TextAlign.center,
          style: TextStyles.mini.copyWith(
            color: context.componentColors.textLight,
          ),
        ),
        const SizedBox(height: Spacing.sm),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
          child: Row(
            children: [
              Expanded(
                child: ButtonComponent(
                  label: s.reset,
                  variant: ButtonComponentVariant.secondary,
                  onTap: () => setState(() {
                    ticker.stop();
                    zoom = 1;
                    offset = Offset.zero;
                  }),
                ),
              ),
              const SizedBox(width: Spacing.md),
              Expanded(
                child: ButtonComponent(
                  label: s.done,
                  isDisabled: photo == null,
                  shouldSurfaceExecutionStates: false,
                  onTap: () => widget.onDone({
                    'zoom': zoom,
                    'x': offset.dx,
                    'y': offset.dy,
                  }),
                ),
              ),
            ],
          ),
        ),
      ],
    );
    if (widget.landscape) {
      return SizedBox(
        height: widget.edge,
        child: Row(
          children: [
            canvas,
            Expanded(child: controls),
          ],
        ),
      );
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [canvas, controls]);
  }

  Widget _frame(ui.Image photo, Size size) {
    final w = size.width, h = size.height;
    Offset relative(Offset v) => Offset(v.dx / w - .5, v.dy / h - .5);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onScaleStart: (details) {
        timing.start(details.sourceTimeStamp);
        previous = latest = (zoom, offset);
        initial = zoom;
        origin = (relative(details.localFocalPoint) - offset) / zoom;
      },
      onScaleUpdate: (details) {
        timing.move(details.sourceTimeStamp);
        final scale = (initial * details.scale).clamp(1.0, 4.0);
        final shift = relative(details.localFocalPoint) - origin * scale;
        previous = latest;
        latest = (scale, constrainCrop(shift, scale, ratio));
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
                child: RawImage(image: photo, filterQuality: FilterQuality.low),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
