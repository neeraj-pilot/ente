import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/constants.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/service_locator.dart" show localSettings;
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/book_order.dart";
import "package:photos/ui/viewer/photobook/book_view.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/editor_controls.dart";
import "package:photos/ui/viewer/photobook/editor_sheet.dart";
import "package:photos/ui/viewer/photobook/page_edit.dart";
import "package:photos/ui/viewer/photobook/page_sound.dart";
import "package:photos/ui/viewer/photobook/photo_tray.dart";
import "package:photos/ui/viewer/photobook/print_book.dart";
import "package:photos/ui/viewer/photobook/print_session.dart";
import "package:photos/ui/viewer/photobook/turn.dart";

const inAppPhotobook = bool.fromEnvironment("photobook-editor");

Future<void> openPhotobookEditor(
  BuildContext context,
  BookSource source,
  List<EnteFile> files,
) async {
  final photos = <int, EnteFile>{
    for (final file in files)
      if (file.fileType == FileType.image ||
          file.fileType == FileType.livePhoto)
        ?file.uploadedFileID: file,
  };
  if (photos.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.strings.photobookNeedPhotos)),
    );
    return;
  }
  await Navigator.of(
    context,
  ).push<void>(MaterialPageRoute(builder: (_) => _Editor(source, photos)));
}

class _Editor extends StatefulWidget {
  const _Editor(this.source, this.photos);
  final BookSource source;
  final Map<int, EnteFile> photos;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> with TickerProviderStateMixin {
  late final deck = AlbumDeck(widget.source, widget.photos);
  final sound = PageSound(localSettings);
  late final turn = TurnController(
    deck,
    this,
    _select,
    _openPage,
    onTurn: sound.play,
  );
  late final zoom = AnimationController(
    vsync: this,
    animationBehavior: AnimationBehavior.preserve,
  );
  late final progress = zoom.drive(CurveTween(curve: Curves.easeInOutCubic));
  late final backdrop = progress.drive(
    CurveTween(curve: const Interval(0, .5)),
  );
  bool ready = false, busy = false, editing = false;
  int page = 0;
  int? initialSlot;
  bool editingTitle = false;
  BookOrder? order;
  bool get printing => order?.running ?? false;
  Document get doc => deck.doc;

  @override
  void initState() {
    super.initState();
    unawaited(PrintSession.clearStalePdfs());
    unawaited(_apply(deck.open));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    deck.unavailableLabel = context.strings.photobookPhotoError;
  }

  @override
  void dispose() {
    zoom.dispose();
    order?.dispose();
    turn.dispose();
    unawaited(sound.dispose());
    deck.dispose();
    super.dispose();
  }

  void _select(int index) {
    setState(() => page = index);
    if (editing) deck.enlarge(page);
    turn.jump(doc.spread(page));
  }

  void _openPage(int index, {int? slot}) {
    if (busy || editing || printing) return;
    initialSlot = slot;
    final reduced = MediaQuery.disableAnimationsOf(context);
    zoom.duration = Duration(milliseconds: reduced ? 140 : 300);
    _select(index);
    editing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && editing) {
        unawaited(
          zoom.forward().then((_) {
            if (!mounted) return;
            turn.resetZoom();
            deck.enlarge(page);
          }),
        );
      }
    });
  }

  Future<void> _closePage() async {
    if (zoom.isAnimating || busy) return;
    await zoom.reverse();
    if (!mounted) return;
    deck.enlarge(null);
    setState(() => editing = false);
    if (editingTitle) {
      await turn.closeTitle();
      if (mounted) setState(() => editingTitle = false);
    }
  }

  String _error(Object error) {
    final s = context.strings;
    return switch (error is PlatformException ? error.code : null) {
      "draft" => s.photobookDraftError,
      "Title" => s.photobookTitleError,
      "Required" => s.photobookRequiredError,
      "Spread" => s.photobookSpreadError,
      "Page" => s.photobookPageError,
      "Photo" => s.photobookPhotoError,
      "Layout" => s.photobookLayoutError,
      "Cover" => s.photobookCoverError,
      "Limit" => s.photobookLimitError,
      "History" => s.photobookHistoryError,
      _ => ready ? s.photobookUpdateError : s.photobookOpenError,
    };
  }

  Future<bool> _apply(Future<Document> Function() action) async {
    if (busy || printing) return false;
    setState(() => busy = true);
    try {
      final next = await action();
      if (!mounted) return false;
      order?.dispose();
      deck.accept(next);
      order = BookOrder(deck, localSettings);
      ready = true;
      _select(next.focus);
      return true;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(_error(error))));
      }
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> _editAt(int index, Json change) =>
      _apply(() => deck.edit(index, change));

  Future<bool> _edit(Json change) => _editAt(page, change);

  Future<void> _photos([int? replace]) async {
    final s = context.strings;
    final action = await showEditorSheet<VoidCallback>(
      context: context,
      builder: (ctx) => EditorSheet(
        title: replace == null ? s.photos : s.photobookChooseReplacement,
        listHeight: replace != null || doc.classic ? .72 : .6,
        content: PhotoTray(
          doc: doc,
          trip: widget.source.trip,
          files: widget.photos,
          page: editing || doc.classic ? page : null,
          replace: replace,
          onPage: (i) => Navigator.pop<VoidCallback>(ctx, () => _select(i)),
          onEdit: (change) =>
              Navigator.pop<VoidCallback>(ctx, () => _edit(change)),
          thumbnail: (id) => widget.photos[id] == null
              ? const Icon(Icons.broken_image_outlined)
              : ThumbnailWidget(
                  widget.photos[id]!,
                  rawThumbnail: true,
                  thumbnailSize: thumbnailLargeSize,
                  useRequestedThumbnailSizeForLocalCache: true,
                  useCachedThumbnailAsPlaceholder: true,
                ),
        ),
      ),
    );
    if (mounted) action?.call();
  }

  Future<bool> _history(bool redo) =>
      _apply(() => deck.history(page, redo: redo));

  Future<void> _title() async {
    if (busy || editing || editingTitle || printing) return;
    setState(() => editingTitle = true);
    await turn.openTitle(page);
    if (mounted) _openPage(0);
  }

  Future<void> _print({bool export = false}) async {
    final job = order!;
    if (export) {
      unawaited(job.exportPdf());
    } else {
      job.show();
    }
    final target = await showPrintBook(context, job);
    if (mounted && target != null) {
      deck.preview(doc.spread(target.page), () {
        if (mounted) _openPage(target.page, slot: target.slot);
      });
    }
  }

  Future<void> _leave() async {
    if (await confirmStop(context, order!) && mounted) {
      Navigator.pop(context);
    }
  }

  Future<void> _confirm(String message, String action, Json change) async {
    final s = context.strings;
    final ok = await showBottomSheetComponent<bool>(
      context: context,
      builder: (ctx) => BottomSheetComponent(
        title: action,
        closeTooltip: s.close,
        message: message,
        actions: [
          ButtonComponent(
            label: action,
            variant: change["op"] == "startOver"
                ? ButtonComponentVariant.critical
                : ButtonComponentVariant.primary,
            onTap: () => Navigator.pop(ctx, true),
          ),
          ButtonComponent(
            label: s.cancel,
            variant: ButtonComponentVariant.secondary,
            onTap: () => Navigator.pop(ctx),
          ),
        ],
      ),
    );
    if (ok == true && mounted) await _edit(change);
  }

  Future<void> _menu() async {
    if (busy) return;
    final s = context.strings;
    final captions = editing ? const <String, String>{} : deck.captions;
    final actions = <String, VoidCallback>{
      if (!editing) s.title: _title,
      if (captions.isNotEmpty)
        s.photobookPhotoCaptions: () => _confirm(
          s.photobookFillCaptions,
          s.photobookPhotoCaptions,
          {"op": "photoCaptions", "captions": captions},
        ),
      if (!editing) s.photobookExportPdf: () => _print(export: true),
      if (!editing)
        s.photobookRebuild: () => _confirm(
          s.photobookRebuildPrompt,
          s.photobookRebuild,
          {"op": "regroup"},
        ),
      if (!editing)
        s.photobookStartOver: () => _confirm(
          s.photobookStartOverPrompt,
          s.photobookStartOver,
          {"op": "startOver"},
        ),
      if (editing && doc.canInsert(page))
        s.photobookAddSpread: () => _edit({"op": "insertSpread"}),
      if (editing && doc.canRemove(page))
        s.photobookRemoveSpread: () => _edit({"op": "removeSpread"}),
    };
    final action = await showEditorSheet<VoidCallback>(
      context: context,
      builder: (ctx) => EditorSheet(
        title: editing ? doc.label(page, s) : s.photobookBook,
        content: MenuGroupComponent(
          items: [
            if (!editing) PageSoundSwitch(localSettings),
            for (final entry in actions.entries)
              MenuComponent(
                title: entry.key,
                onTap: () => Navigator.pop(ctx, entry.value),
                titleColor: entry.key == s.photobookRemoveSpread
                    ? ctx.componentColors.warning
                    : null,
              ),
          ],
        ),
      ),
    );
    if (mounted) action?.call();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        backgroundColor: context.componentColors.backgroundBase,
        body: SafeArea(
          bottom: false,
          child: ready
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    BookBackdrop(
                      opacity: MediaQuery.disableAnimationsOf(context)
                          ? progress
                          : backdrop,
                      child: ExcludeSemantics(
                        excluding: editing || editingTitle,
                        child: IgnorePointer(
                          ignoring: editing || editingTitle,
                          child: BookView(
                            order: order!,
                            onOrder: busy ? null : _print,
                            onHistory: busy ? null : _history,
                            onTitle: _title,
                            turn: turn,
                            page: page,
                            photos: _photos,
                            edit: _editAt,
                            onLeave: _leave,
                            more: _menu,
                            editing: editing,
                          ),
                        ),
                      ),
                    ),
                    if (editing)
                      AnimatedBuilder(
                        animation: progress,
                        builder: (_, child) => IgnorePointer(
                          ignoring: progress.value != 1,
                          child: child,
                        ),
                        child: PageEdit(
                          deck: deck,
                          doc: doc,
                          page: page,
                          initialSlot: initialSlot,
                          editingTitle: editingTitle,
                          progress: progress,
                          bookPosition: () => turn.pagePosition(page),
                          onClose: _closePage,
                          onPage: _select,
                          edit: _editAt,
                          photos: _photos,
                          history: busy ? null : _history,
                          menu: _menu,
                        ),
                      ),
                  ],
                )
              : Center(
                  child: busy
                      ? const CircularProgressIndicator()
                      : ButtonComponent(
                          label: context.strings.retry,
                          onTap: () => _apply(deck.open),
                        ),
                ),
        ),
      ),
    );
  }
}
