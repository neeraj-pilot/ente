import "dart:async";
import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/caption.dart";
import "package:photos/ui/viewer/photobook/crop.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/editor_controls.dart";
import "package:photos/ui/viewer/photobook/page_image.dart";
import "package:photos/ui/viewer/photobook/page_layouts.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";
import "package:photos/ui/viewer/photobook/photo_move.dart";
import "package:photos/ui/viewer/photobook/turn.dart";

class PageEdit extends StatefulWidget {
  const PageEdit({
    required this.deck,
    required this.doc,
    required this.page,
    this.initialSlot,
    this.editingTitle = false,
    required this.progress,
    required this.bookPosition,
    required this.onClose,
    required this.onPage,
    required this.edit,
    required this.photos,
    required this.history,
    required this.menu,
    super.key,
  });

  final AlbumDeck deck;
  final Document doc;
  final int page;
  final int? initialSlot;
  final bool editingTitle;
  final Animation<double> progress;
  final ({Rect page, Rect? clip}) Function() bookPosition;
  final VoidCallback onClose, menu;
  final ValueChanged<int> onPage;
  final ValueChanged<bool>? history;
  final Future<bool> Function(int, Json) edit;
  final ValueChanged<int?> photos;

  @override
  State<PageEdit> createState() => _PageEditState();
}

class _PageEditState extends State<PageEdit> with WidgetsBindingObserver {
  late final pager = PageController(initialPage: widget.page);
  final focus = FocusNode();
  final scroll = ScrollController(keepScrollOffset: false);
  final square = GlobalKey();
  final controlSnapshots = SnapshotController();
  final text = TextEditingController();
  int? selected;
  bool cropping = false;
  bool moving = false;
  String? caption;
  bool keyboardVisible = false;
  bool keyboardDismissed = false;
  bool saving = false;
  bool closing = false;
  int get page => widget.page;
  Document get doc => widget.doc;
  bool get composing => cropping || caption != null || widget.editingTitle;
  String? get previewField => widget.editingTitle ? doc.titleField : caption;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    selected = widget.initialSlot;
    widget.progress.addStatusListener(_onZoom);
    if (widget.editingTitle && widget.progress.value == 1) {
      _startCaption("title");
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    keyboardVisible = View.of(context).viewInsets.bottom > 0;
  }

  @override
  void didChangeMetrics() {
    final visible = View.of(context).viewInsets.bottom > 0;
    if (keyboardVisible == visible) return;
    keyboardVisible = visible;
    if (visible || caption == null) return;
    if (closing) {
      setState(_endCaption);
    } else {
      setState(() => keyboardDismissed = true);
      unawaited(_saveCaption());
    }
  }

  void _onZoom(AnimationStatus status) {
    controlSnapshots.allowSnapshotting = status.isAnimating;
    if (status == AnimationStatus.completed && widget.editingTitle) {
      _startCaption("title");
    }
  }

  @override
  void didUpdateWidget(PageEdit oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page != page ||
        (selected != null &&
            doc.slots(page).length != oldWidget.doc.slots(page).length)) {
      selected = null;
      cropping = false;
      caption = null;
      closing = false;
    }
    if (oldWidget.page != page &&
        pager.hasClients &&
        pager.page?.round() != page) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) pager.jumpToPage(page);
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.progress.removeStatusListener(_onZoom);
    controlSnapshots.dispose();
    pager.dispose();
    scroll.dispose();
    focus.dispose();
    text.dispose();
    super.dispose();
  }

  void _back() {
    if (moving || closing || saving) return;
    if (caption != null) {
      unawaited(_saveCaption());
    } else if (cropping) {
      setState(() => cropping = false);
    } else {
      widget.onClose();
    }
  }

  Future<void> _saveCrop(Json crop) async {
    if (saving) return;
    setState(() => saving = true);
    final ok = await widget.edit(page, {
      "op": "crop",
      "slot": selected,
      "crop": crop,
    });
    if (ok && mounted) await widget.deck.waitForFocusedPage();
    if (!mounted) return;
    setState(() {
      saving = false;
      if (ok) cropping = false;
    });
  }

  void _caption(String key) {
    if (key == caption || closing || saving) return;
    if (caption != null) {
      unawaited(_saveCaption(next: key));
    } else {
      _startCaption(key);
    }
  }

  void _startCaption(String key) {
    if (scroll.hasClients) scroll.jumpTo(0);
    final initial = widget.editingTitle
        ? doc.title
        : doc.pages[page][key] as String;
    text.value = TextEditingValue(
      text: initial,
      selection: TextSelection.collapsed(offset: initial.length),
    );
    setState(() {
      caption = key;
      keyboardDismissed = false;
      selected = null;
    });
  }

  void _endCaption() {
    caption = null;
    closing = false;
    keyboardDismissed = false;
    if (widget.editingTitle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onClose();
      });
    }
  }

  void _closeCaption() {
    if (closing || saving || caption == null) return;
    focus.unfocus();
    setState(() {
      closing = keyboardVisible;
      if (!closing) _endCaption();
    });
  }

  Future<void> _saveCaption({String? next}) async {
    final key = caption;
    if (key == null || saving || closing) return;
    final sheet = doc.pages[page];
    final value = text.text.trim();
    final original = widget.editingTitle ? doc.title : sheet[key] as String;
    if (original.trim() != value) {
      saving = true;
      final ok = await widget.edit(
        page,
        widget.editingTitle
            ? {"op": "title", "title": value}
            : {
                "op": "captions",
                for (final field in ["top", "bottom", "center"])
                  field: key == field ? value : sheet[field],
              },
      );
      saving = false;
      if (!mounted || key != caption) return;
      if (!ok) {
        setState(() => keyboardDismissed = false);
        return;
      }
    }
    if (next != null && focus.hasFocus && !keyboardDismissed) {
      _startCaption(next);
    } else {
      _closeCaption();
    }
  }

  late final foldOpacity = widget.progress
      .drive(CurveTween(curve: const Interval(0, 1 / 3)))
      .drive(Tween(begin: 1.0, end: 0.0));

  late final controls = widget.progress.drive(
    CurveTween(curve: const Interval(.5, 1)),
  );

  Animation<double> get opacity =>
      MediaQuery.disableAnimationsOf(context) ? widget.progress : controls;

  Widget _fade(Widget child) => FadeTransition(
    opacity: opacity,
    child: SnapshotWidget(controller: controlSnapshots, child: child),
  );

  Widget _targets() => widget.editingTitle
      ? const SizedBox.shrink()
      : PageTargets(
          doc: doc,
          page: page,
          selected: selected,
          onSelect: (index) => setState(() => selected = index),
          onCaption: _caption,
          caption: caption,
        );

  Widget _preview() => CaptionPreview(
    deck: widget.deck,
    doc: doc,
    page: page,
    field: closing || caption == null ? null : previewField,
    text: text,
  );

  Widget _zoom(Widget child) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final left = doc.faces.indexOf(page).isOdd;
    ({Rect page, Rect? clip})? from;
    Rect? to;
    return AnimatedBuilder(
      animation: widget.progress,
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            left: -32,
            right: -32,
            top: -32,
            bottom: -40,
            child: SnapshotWidget(
              controller: controlSnapshots,
              child: const Padding(
                padding: EdgeInsets.fromLTRB(32, 32, 32, 40),
                child: DecoratedBox(
                  decoration: BoxDecoration(boxShadow: Shadows.soft),
                ),
              ),
            ),
          ),
          RepaintBoundary(
            child: widget.editingTitle
                ? _preview()
                : PageImage(
                    widget.deck,
                    page,
                    filterQuality: FilterQuality.low,
                  ),
          ),
          if (!reduced)
            FadeTransition(
              opacity: foldOpacity,
              child: Align(
                alignment: left ? Alignment.centerRight : Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: foldWidth,
                  heightFactor: 1,
                  child: Transform.flip(
                    flipX: left,
                    child: const DecoratedBox(
                      decoration: BoxDecoration(gradient: pageFold),
                    ),
                  ),
                ),
              ),
            ),
          if (reduced)
            _targets()
          else
            FadeTransition(opacity: controls, child: _targets()),
        ],
      ),
      builder: (_, image) {
        final t = widget.progress.value;
        if (t == 1) {
          from = null;
          to = null;
          return child;
        }
        if (t == 0) return const SizedBox.shrink();
        if (reduced) {
          return FadeTransition(opacity: widget.progress, child: image);
        }
        final box = square.currentContext!.findRenderObject()! as RenderBox;
        final start = from ??= widget.bookPosition();
        final end = to ??= box.localToGlobal(Offset.zero) & box.size;
        final moving = Transform.translate(
          offset: (start.page.center - end.center) * (1 - t),
          child: Transform.scale(
            scale: t + (1 - t) * start.page.width / end.width,
            child: image,
          ),
        );
        if (start.clip case final clip?) {
          final bounds = Rect.lerp(clip, end.inflate(40), t)!;
          return ClipRect(
            clipper: _PageClip(bounds.shift(-end.topLeft)),
            child: moving,
          );
        }
        return moving;
      },
    );
  }

  Widget _page(double edge) => SizedBox.square(
    key: square,
    dimension: edge,
    child: _zoom(
      DecoratedBox(
        decoration: const BoxDecoration(boxShadow: Shadows.soft),
        child: PageView.builder(
          controller: pager,
          physics: composing ? const NeverScrollableScrollPhysics() : null,
          onPageChanged: (index) {
            if (index != page) widget.onPage(index);
          },
          itemCount: doc.pages.length,
          itemBuilder: (_, i) => ColoredBox(
            color: Colors.white,
            child: Stack(
              clipBehavior: Clip.none,
              fit: StackFit.expand,
              children: [
                RepaintBoundary(
                  child: i == page && !doc.isSpread(page)
                      ? _preview()
                      : PageImage(widget.deck, i),
                ),
                if (i == page && !cropping && !moving) _targets(),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _photoBar(int slot, {bool inset = true}) {
    final s = context.strings;
    return EditorBar(
      dark: true,
      inset: inset,
      child: Row(
        children: [
          EditorTool(
            s.crop,
            HugeIcons.strokeRoundedCrop,
            () => setState(() => cropping = true),
            color: Colors.white,
          ),
          EditorTool(
            s.photobookReplace,
            HugeIcons.strokeRoundedReplace,
            () => widget.photos(slot),
            color: Colors.white,
          ),
          EditorTool(
            s.rotate,
            HugeIcons.strokeRoundedRotateClockwise,
            () => widget.edit(page, {"op": "rotate", "slot": slot}),
            color: Colors.white,
          ),
          if (doc.canSpread(page))
            EditorTool(
              doc.isSpread(page) ? s.photobookOnePage : s.photobookBothPages,
              doc.isSpread(page)
                  ? HugeIcons.strokeRoundedArrowShrink
                  : HugeIcons.strokeRoundedArrowLeftRight,
              () => widget.edit(page, {"op": "spread"}),
              color: Colors.white,
            ),
          EditorTool(
            s.remove,
            HugeIcons.strokeRoundedDelete02,
            () => widget.edit(page, {"op": "remove", "slot": slot}),
            color: Color.lerp(
              context.componentColors.warning,
              Colors.white,
              .4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _tools(List<Json> layouts, {bool bottom = true}) {
    final s = context.strings;
    final fields = doc.captionFields(page);
    return EditorBar(
      bottom: bottom,
      inset: false,
      child: Row(
        children: [
          if (doc.room(page) > 0)
            EditorTool(
              s.photobookAddPhoto,
              HugeIcons.strokeRoundedImageAdd01,
              () => widget.photos(null),
            ),
          if (fields.isNotEmpty)
            EditorTool(
              s.photobookCaption,
              HugeIcons.strokeRoundedText,
              () => _caption(fields.first),
            ),
          if (layouts.isNotEmpty)
            EditorTool(s.shuffle, HugeIcons.strokeRoundedShuffle, () {
              final current = layouts.indexWhere(
                (v) => v["key"] == doc.pages[page]["layout"],
              );
              unawaited(
                widget.edit(page, {
                  "op": "layout",
                  "key": layouts[(current + 1) % layouts.length]["key"],
                }),
              );
            }),
          if (doc.canInsert(page) || doc.canRemove(page))
            EditorTool(
              s.photobookPage,
              HugeIcons.strokeRoundedMoreHorizontal,
              widget.menu,
            ),
        ],
      ),
    );
  }

  Widget _layouts(List<Json> layouts, {bool grid = false}) => FadeTransition(
    opacity: opacity,
    child: PageLayouts(
      grid: grid,
      deck: widget.deck,
      doc: doc,
      page: page,
      layouts: layouts,
      onChoose: (key) => widget.edit(page, {"op": "layout", "key": key}),
    ),
  );

  Widget _panel(List<Json> layouts) {
    final editing = !composing && !moving;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 44,
          child: _fade(
            ValueListenableBuilder(
              valueListenable: text,
              builder: (_, value, _) => EditorTitle(
                widget.deck,
                null,
                page: page,
                draft: widget.editingTitle && caption != null && !closing
                    ? value.text.trim()
                    : null,
                moving: moving,
                inline: true,
              ),
            ),
          ),
        ),
        if (editing && selected != null)
          _fade(_photoBar(selected!, inset: false)),
        Expanded(
          child: layouts.isEmpty
              ? const SizedBox.shrink()
              : Offstage(
                  offstage: !editing,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
                    child: _layouts(layouts, grid: true),
                  ),
                ),
        ),
        if (editing) _fade(_tools(layouts, bottom: false)),
      ],
    );
  }

  Widget _content(List<Json> layouts, bool wide) => LayoutBuilder(
    builder: (context, box) {
      final typing = caption != null && !keyboardDismissed;
      final edge = wide && cropping
          ? box.maxHeight
          : typing || wide
          ? box.maxWidth
          : _pageEdge(box.biggest, layouts.isNotEmpty);
      return SingleChildScrollView(
        controller: typing ? scroll : null,
        reverse: typing && previewField != "top",
        clipBehavior: Clip.none,
        padding: typing || wide
            ? EdgeInsets.zero
            : const EdgeInsets.only(top: Spacing.lg),
        child: Column(
          children: [
            Stack(
              alignment: wide ? Alignment.centerLeft : Alignment.topCenter,
              children: [
                Offstage(
                  offstage: cropping && doc.isSpread(page),
                  child: PhotoMove(
                    doc: doc,
                    page: page,
                    image: () => widget.deck.tile(page).value,
                    enabled: !composing,
                    onMoving: (active) => setState(() {
                      moving = active;
                      selected = null;
                    }),
                    onTurn: (target) {
                      if (MediaQuery.disableAnimationsOf(context)) {
                        pager.jumpToPage(target);
                      } else {
                        unawaited(
                          pager.animateToPage(
                            target,
                            duration: const Duration(milliseconds: 240),
                            curve: Curves.easeOut,
                          ),
                        );
                      }
                    },
                    edit: widget.edit,
                    child: _page(edge),
                  ),
                ),
                if (cropping)
                  IgnorePointer(
                    ignoring: saving,
                    child: InlineCrop(
                      landscape: wide,
                      edge: edge,
                      frame: doc.frames(page)[selected!],
                      slot: doc.slots(page)[selected!],
                      loadImage: () =>
                          widget.deck.cropImage(doc.slots(page)[selected!]),
                      onDone: _saveCrop,
                    ),
                  ),
              ],
            ),
            if (!wide && !composing && !moving)
              SizedBox(
                height: 84,
                child: selected == null
                    ? null
                    : Center(child: _fade(_photoBar(selected!))),
              ),
            if (!wide && layouts.isNotEmpty)
              Offstage(offstage: composing || moving, child: _layouts(layouts)),
          ],
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final layouts = doc.layoutsFor(page);
    final wide = MediaQuery.orientationOf(context) == Orientation.landscape;
    final barVisible = caption != null && !keyboardDismissed;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: CustomMultiChildLayout(
        delegate: _EditorLayout(
          doc,
          page,
          layouts.isNotEmpty,
          barVisible ? previewField : null,
          text,
          safeBottom: wide ? MediaQuery.viewPaddingOf(context).bottom : null,
          cropping: cropping,
        ),
        children: [
          LayoutId(
            id: _Part.header,
            child: _fade(
              widget.editingTitle && !wide
                  ? ValueListenableBuilder(
                      valueListenable: text,
                      builder: (_, value, _) => EditorHeader(
                        deck: widget.deck,
                        draftTitle: caption != null && !closing
                            ? value.text.trim()
                            : null,
                        onBack: _closeCaption,
                        onHistory: null,
                      ),
                    )
                  : EditorHeader(
                      deck: widget.deck,
                      page: page,
                      rail: wide,
                      onBack: widget.editingTitle ? _closeCaption : _back,
                      onHistory: composing || moving ? null : widget.history,
                      moving: moving,
                    ),
            ),
          ),
          LayoutId(
            id: _Part.content,
            child: ClipRect(
              clipBehavior: barVisible ? Clip.hardEdge : Clip.none,
              child: _content(layouts, wide),
            ),
          ),
          if (wide && !cropping)
            LayoutId(id: _Part.tools, child: _panel(layouts))
          else if (!wide)
            LayoutId(
              id: _Part.tools,
              child: Visibility(
                maintainState: true,
                maintainAnimation: true,
                maintainSize: true,
                visible: !composing && !moving,
                child: _fade(_tools(layouts)),
              ),
            ),
          if (barVisible)
            LayoutId(
              id: _Part.caption,
              child: CaptionDock(
                child: IgnorePointer(
                  ignoring: saving || closing,
                  child: CaptionBar(
                    text: text,
                    focus: focus,
                    doc: doc,
                    page: page,
                    field: previewField,
                    title: widget.editingTitle,
                    onDiscard: _closeCaption,
                    onDone: _saveCaption,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

double _pageEdge(Size size, bool layouts) => math.min(
  size.width - 32,
  math.max(120.0, size.height - 84 - (layouts ? 98 : 0) - 18),
);

enum _Part { header, content, tools, caption }

class _PageClip extends CustomClipper<Rect> {
  const _PageClip(this.bounds);
  final Rect bounds;

  @override
  Rect getClip(Size size) => bounds;

  @override
  bool shouldReclip(_PageClip old) => bounds != old.bounds;
}

class _EditorLayout extends MultiChildLayoutDelegate {
  _EditorLayout(
    this.doc,
    this.page,
    this.layouts,
    this.caption,
    this.text, {
    required this.safeBottom,
    required this.cropping,
  }) : super(relayout: caption == "center" ? text : null);

  final Document doc;
  final int page;
  final bool layouts;
  final double? safeBottom;
  final bool cropping;
  final String? caption;
  final TextEditingController text;

  @override
  void performLayout(Size size) {
    final row = BoxConstraints.tightFor(width: size.width);
    var barTop = size.height;
    if (hasChild(_Part.caption)) {
      final bar = layoutChild(
        _Part.caption,
        row.copyWith(maxHeight: size.height),
      );
      barTop -= bar.height;
      positionChild(_Part.caption, Offset(0, barTop));
    }
    if (safeBottom case final bottom?) {
      const left = Spacing.md + 44 + Spacing.md;
      final height = size.height - bottom - 2 * Spacing.sm;
      final width = size.width - left - Spacing.md;
      final available = width - Spacing.lg;
      final panel = (available / 2).clamp(5 * 44.0, 280.0);
      final edge = math.min(height, available - panel);
      final top = Spacing.sm + (height - edge) / 2;
      final railHeight = math.min(height, math.max(0.0, barTop - Spacing.sm));
      layoutChild(
        _Part.header,
        BoxConstraints.tightFor(width: 44, height: railHeight),
      );
      positionChild(_Part.header, const Offset(Spacing.md, Spacing.sm));
      if (!cropping) {
        layoutChild(
          _Part.tools,
          BoxConstraints.tightFor(width: available - edge, height: height),
        );
        positionChild(
          _Part.tools,
          Offset(left + edge + Spacing.lg, Spacing.sm),
        );
      }
      var viewport = Rect.fromLTWH(left, top, cropping ? width : edge, edge);
      if (hasChild(_Part.caption) && barTop - top >= 96) {
        viewport = _captionViewport(edge, top, top, barTop).translate(left, 0);
      }
      layoutChild(_Part.content, BoxConstraints.tight(viewport.size));
      positionChild(_Part.content, viewport.topLeft);
      return;
    }
    final header = layoutChild(_Part.header, row.copyWith(maxHeight: barTop));
    final tools = layoutChild(_Part.tools, row);
    positionChild(_Part.tools, Offset(0, size.height - tools.height));
    var content = Size(
      size.width,
      math.max(0, size.height - header.height - tools.height),
    );
    var origin = Offset(0, header.height);
    if (hasChild(_Part.caption)) {
      final edge = _pageEdge(content, layouts);
      final viewport = _captionViewport(
        edge,
        header.height + Spacing.lg,
        header.height,
        barTop,
      );
      content = viewport.size;
      origin = Offset((size.width - edge) / 2, viewport.top);
    }
    layoutChild(_Part.content, BoxConstraints.tight(content));
    positionChild(_Part.header, Offset.zero);
    positionChild(_Part.content, origin);
  }

  Rect _captionViewport(
    double edge,
    double normal,
    double minimum,
    double barTop,
  ) {
    final key = caption;
    final bottom = key == null
        ? 0.0
        : key == "center"
        ? measureCaption(doc, page, key, text.text).line.bottom
        : captionBounds(doc, key, captionFrames(doc, page)).bottom;
    final top = math.min(normal, barTop - Spacing.sm - edge * bottom / 100);
    final start = math.max(minimum, top);
    final height = key == "top"
        ? math.min(edge, barTop - start)
        : edge + top - start;
    return Rect.fromLTWH(0, start, edge, math.max(0.0, height));
  }

  @override
  bool shouldRelayout(_EditorLayout old) =>
      old.doc != doc ||
      old.page != page ||
      old.layouts != layouts ||
      old.caption != caption ||
      old.safeBottom != safeBottom ||
      old.cropping != cropping;
}

class PageTargets extends StatelessWidget {
  const PageTargets({
    required this.doc,
    required this.page,
    required this.selected,
    required this.onSelect,
    required this.onCaption,
    required this.caption,
    super.key,
  });

  final Document doc;
  final int page;
  final int? selected;
  final ValueChanged<int?> onSelect;
  final ValueChanged<String> onCaption;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final frames = caption == null
        ? doc.frames(page)
        : captionFrames(doc, page);
    return LayoutBuilder(
      builder: (context, box) {
        final edge = box.maxWidth;
        Rect rect(int i) =>
            scaledFrame(frames[i], edge).intersect(Offset.zero & box.biggest);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            if (caption == null) ...[
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onSelect(null),
                ),
              ),
              for (var i = 0; i < frames.length; i++)
                Positioned.fromRect(
                  rect: rect(i),
                  child: Semantics(
                    button: true,
                    selected: selected == i,
                    label: s.photobookPhotoNumber(number: i + 1),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => onSelect(selected == i ? null : i),
                    ),
                  ),
                ),
              if (selected case final i?)
                Positioned.fromRect(
                  rect: rect(i),
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: context.componentColors.green,
                          width: 3,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
            for (final field in doc.captionFields(page))
              if (caption != field) _captionArea(context, field, frames, edge),
          ],
        );
      },
    );
  }

  Widget _captionArea(
    BuildContext context,
    String field,
    List<Rect> frames,
    double edge,
  ) {
    final s = context.strings;
    final center = field == "center";
    final top = field == "top";
    final margin = captionMargin(field, frames);
    final wide = MediaQuery.orientationOf(context) == Orientation.landscape;
    final space = edge * margin / 100;
    if (wide && space < 20) return const SizedBox.shrink();
    final height = math.max(wide ? 44.0 : 32.0, space);
    final empty = (doc.pages[page][field] as String).isEmpty;
    final hint = center ? s.photobookAddText : s.photobookAddCaption;
    return Positioned(
      top: top || center ? 0 : null,
      bottom: top ? null : 0,
      height: center ? null : height,
      left: edge * .06,
      right: edge * .06,
      child: Semantics(
        container: true,
        button: true,
        label: empty ? null : doc.pages[page][field] as String,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onCaption(field),
          child: Padding(
            padding: EdgeInsets.only(
              top: wide && !top ? height - space : 0,
              bottom: wide && top ? height - space : 0,
            ),
            child: Center(
              child: empty || margin == 0
                  ? Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: .88),
                        borderRadius: BorderRadius.circular(Radii.sm),
                      ),
                      child: Text(
                        empty ? hint : doc.pages[page][field] as String,
                        style: TextStyles.mini.copyWith(color: textLightLight),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}
