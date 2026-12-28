import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";

class CaptionDock extends StatelessWidget {
  const CaptionDock({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.componentColors.fillLight,
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: LayoutBuilder(
        builder: (_, box) {
          final header =
              MediaQuery.orientationOf(context) == Orientation.landscape
              ? 0.0
              : 44.0;
          const bar = 52.0;
          final scale = math.min(1.0, box.maxHeight / (header + bar));
          return FittedBox(
            fit: BoxFit.scaleDown,
            child: ConstrainedBox(
              constraints: BoxConstraints.tightFor(
                width: scale > 0 ? box.maxWidth / scale : box.maxWidth,
              ).copyWith(maxHeight: math.max(bar, box.maxHeight - header)),
              child: child,
            ),
          );
        },
      ),
    ),
  );
}

class CaptionBar extends StatefulWidget {
  const CaptionBar({
    required this.text,
    required this.focus,
    required this.doc,
    required this.page,
    required this.field,
    required this.title,
    required this.onDiscard,
    required this.onDone,
    super.key,
  });

  final TextEditingController text;
  final FocusNode focus;
  final Document doc;
  final int page;
  final String? field;
  final bool title;
  final VoidCallback onDiscard, onDone;

  @override
  State<CaptionBar> createState() => _CaptionBarState();
}

class _CaptionBarState extends State<CaptionBar> {
  bool rejectedEmoji = false;
  late final titleFormatter = TitleFormatter((rejected) {
    if (rejectedEmoji != rejected) setState(() => rejectedEmoji = rejected);
  });

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    final center = !title && widget.field == "center";
    final s = context.strings;
    final colors = context.componentColors;
    return Material(
      color: colors.fillLight,
      elevation: 2,
      shadowColor: const Color(0x33000000),
      child: SafeArea(
        top: false,
        bottom: MediaQuery.viewInsetsOf(context).bottom == 0,
        child: ValueListenableBuilder(
          valueListenable: widget.text,
          builder: (context, value, row) {
            final key = widget.field;
            String? warning;
            if (rejectedEmoji) {
              warning = s.photobookTitleEmoji;
            } else if (key != null &&
                measureCaption(
                  widget.doc,
                  widget.page,
                  key,
                  value.text,
                ).shrunk) {
              warning = title ? s.photobookLongTitle : s.photobookLongCaption;
            }
            return LayoutBuilder(
              builder: (_, box) {
                final compact = box.maxHeight < (warning == null ? 64 : 88);
                return Padding(
                  padding: EdgeInsets.fromLTRB(
                    Spacing.sm,
                    compact ? 0 : 4,
                    Spacing.sm,
                    compact && warning != null ? 0 : 12,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Flexible(child: row!),
                      if (warning != null)
                        Padding(
                          padding: EdgeInsets.only(
                            left: 44 + Spacing.sm,
                            top: compact ? 0 : Spacing.sm,
                          ),
                          child: Text(
                            warning,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyles.mini.copyWith(
                              color: colors.textLight,
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            );
          },
          child: Row(
            children: [
              IconButtonComponent(
                icon: const HugeIcon(icon: HugeIcons.strokeRoundedCancel01),
                size: 44,
                iconSize: 20,
                tooltip: s.discardChanges,
                shouldSurfaceExecutionStates: false,
                onTap: widget.onDiscard,
              ),
              const SizedBox(width: Spacing.sm),
              Expanded(
                child: TextField(
                  controller: widget.text,
                  focusNode: widget.focus,
                  autofocus: true,
                  textCapitalization: title
                      ? TextCapitalization.words
                      : TextCapitalization.none,
                  inputFormatters: title ? [titleFormatter] : null,
                  minLines: 1,
                  maxLines: center ? 3 : 1,
                  keyboardType: center
                      ? TextInputType.multiline
                      : TextInputType.text,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => widget.onDone(),
                  onTapOutside: (_) {},
                  style: TextStyles.body.copyWith(color: colors.textBase),
                  decoration: InputDecoration.collapsed(
                    hintText: title
                        ? s.photobookTitleHint
                        : center
                        ? s.photobookAddText
                        : s.photobookAddCaption,
                    hintStyle: TextStyles.body.copyWith(
                      color: colors.textLight,
                    ),
                  ),
                ),
              ),
              TextButton(
                onPressed: widget.onDone,
                child: Text(
                  s.done,
                  style: TextStyles.bodyBold.copyWith(color: colors.green),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class TitleFormatter extends TextInputFormatter {
  TitleFormatter(this.onEmoji);

  final ValueChanged<bool> onEmoji;
  static final _emoji = RegExp(
    r"(?![0-9#*])\p{Emoji}|[0-9#*]\uFE0F?\u20E3",
    unicode: true,
  );

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    var result = newValue;
    var offset = 0;
    var length = 0;
    var skipped = 0;
    var rejected = false;
    // The spine counts Unicode scalars, but edits must keep graphemes intact.
    for (final character in newValue.text.characters) {
      if (_emoji.hasMatch(character)) {
        rejected = true;
        skipped += character.length;
        continue;
      }
      length += character.runes.length;
      if (length > 150) break;
      if (skipped > 0) {
        result = result.replaced(
          TextRange(start: offset, end: offset + skipped),
          "",
        );
        skipped = 0;
      }
      offset += character.length;
    }
    onEmoji(rejected);
    if (offset == result.text.length) return result;
    if (length > 150 &&
        oldValue.selection.isCollapsed &&
        oldValue.text.runes.length == 150) {
      return oldValue;
    }
    return result.replaced(
      TextRange(start: offset, end: result.text.length),
      "",
    );
  }
}

({Rect line, bool shrunk}) measureCaption(
  Document doc,
  int page,
  String field,
  String text,
) => drawBookText(
  null,
  text.trim(),
  captionBounds(doc, field, captionFrames(doc, page)),
  center: field == "center",
  title: doc.isHeading(page, field),
);

List<Rect> captionFrames(Document doc, int page) {
  if ((doc.pages[page]["layout"] == "1-full" || doc.opener(page)) &&
      doc.slots(page).isNotEmpty) {
    final key = page == 0 || doc.opener(page) ? "1-padded" : "1-moderate";
    final layout = doc.layouts.firstWhere((v) => v["key"] == key);
    return [frameRect((layout["frames"] as List).single as Json)];
  }
  return doc.frames(page);
}

class CaptionPreview extends StatelessWidget {
  const CaptionPreview({
    required this.deck,
    required this.doc,
    required this.page,
    required this.field,
    required this.text,
    super.key,
  });

  final Deck deck;
  final Document doc;
  final int page;
  final String? field;
  final TextEditingController text;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final frames = field == null
          ? doc.frames(page)
          : captionFrames(doc, page);
      final edge = box.maxWidth;
      return Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: pagePaper),
          if (frames.isNotEmpty)
            ValueListenableBuilder(
              valueListenable: deck.tile(page),
              builder: (_, image, _) {
                final inset =
                    frames.length == 1 && deck.pages[page]?.fullBleed == true
                    ? frames.first.left * edge / 100
                    : 0.0;
                return Padding(
                  padding: EdgeInsets.all(inset),
                  child: RawImage(image: image, fit: BoxFit.cover),
                );
              },
            ),
          RepaintBoundary(
            child: CustomPaint(
              painter: CaptionInk(
                doc,
                page,
                frames,
                field,
                text,
                context.componentColors.green.withValues(alpha: .13),
              ),
            ),
          ),
          if (page == doc.pages.length - 1)
            Positioned.fromRect(
              rect: frameRect(doc.data["branding"] as Json, edge / 100),
              child: SvgPicture.asset(
                bookLogo,
                fit: BoxFit.fill,
                colorFilter: const ColorFilter.mode(
                  Colors.black,
                  BlendMode.srcIn,
                ),
              ),
            ),
        ],
      );
    },
  );
}

class CaptionInk extends CustomPainter {
  CaptionInk(
    this.doc,
    this.page,
    this.frames,
    this.field,
    this.text,
    this.highlight,
  ) : super(repaint: text);
  final Document doc;
  final int page;
  final List<Rect> frames;
  final String? field;
  final TextEditingController text;
  final Color highlight;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 100);
    for (final key in doc.captionFields(page)) {
      final frame = captionBounds(doc, key, frames);
      if (frame.isEmpty) continue;
      // The cached photo tile can still contain the previous caption.
      if (frames.isNotEmpty) {
        final margin = captionMargin(key, frames);
        canvas.drawRect(
          Rect.fromLTWH(0, key == "top" ? 0 : 100 - margin, 100, margin),
          Paint()..color = pagePaper,
        );
      }
      drawBookText(
        canvas,
        key == field ? text.text.trim() : doc.pages[page][key] as String,
        frame,
        center: key == "center",
        title: doc.isHeading(page, key),
        highlight: key == field ? highlight : null,
      );
    }
  }

  @override
  bool shouldRepaint(CaptionInk old) =>
      old.doc != doc ||
      old.page != page ||
      old.field != field ||
      old.text != text ||
      old.highlight != highlight;
}
