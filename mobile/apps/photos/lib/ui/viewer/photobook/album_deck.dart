import "dart:async";
import "dart:convert";
import "dart:io";
import "dart:ui" as ui;

import "package:flutter/services.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/configuration.dart";
import "package:photos/models/collection/collection.dart";
import "package:photos/models/file/file.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/src/rust/api/photobook_api.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";

class AlbumDeck extends Deck {
  AlbumDeck(this.album, this.files);
  final Collection album;
  final Map<int, EnteFile> files;
  final _editor = PhotobookEditor.create();
  final _user = Configuration.instance.getUserID()!;
  final _drafts = Configuration.instance.photobookDrafts;
  final _originals = <int, File>{};
  final _unavailable = <int>{};
  Timer? _prefetch;
  bool _loading = false;
  final status = ValueNotifier<String?>(null);
  bool _missing = false;
  bool _saveFailed = false;

  Map<String, String> get captions => {
    for (final photo in doc.photos)
      if (files[int.parse(photo["id"] as String)]?.caption
          case final String caption)
        if (caption.trim().isNotEmpty) photo["id"] as String: caption,
  };

  Future<Document> open() async {
    try {
      final draft = await _drafts.read(_user, album.id);
      if (draft != null) {
        final next = Document.parse(await _editor.restore(draft: draft));
        _missing = next.photos.any(
          (p) => !files.containsKey(int.parse(p["id"] as String)),
        );
        _updateStatus();
        return next;
      }
    } catch (_) {
      throw PlatformException(
        code: "draft",
        message:
            "Couldn’t read your saved book. The draft is still on this device.",
      );
    }
    return Document.parse(
      await _editor.start(
        files: [
          for (final MapEntry(key: id, value: file) in files.entries)
            PhotobookFile(
              id: id,
              fileType: file.fileType.index,
              name: file.displayName,
              createdAtMicros:
                  file.pubMagicMetadata?.editedTime ?? file.creationTime ?? 0,
              width: file.width,
              height: file.height,
            ),
        ],
        coverId: album.pubMagicMetadata.coverID,
        title: album.decryptedName ?? album.name ?? "",
      ),
    );
  }

  Future<Document> edit(int page, Json change) =>
      _save(_editor.edit(page: BigInt.from(page), change: jsonEncode(change)));

  Future<Document> history(int page, {required bool redo}) =>
      _save(_editor.history(page: BigInt.from(page), redo: redo));

  Future<Document> _save(Future<String> reply) async {
    final next = Document.parse(await reply);
    try {
      final draft = {"book": next.book, "focus": next.focus};
      await _drafts.save(_user, album.id, jsonEncode(draft));
      _saveFailed = false;
    } catch (_) {
      _saveFailed = true;
    }
    _updateStatus();
    return next;
  }

  void _updateStatus() {
    if (isClosed) return;
    status.value = _saveFailed
        ? "Changes couldn’t be saved on this device."
        : _missing
        ? "Some photos are no longer in this album."
        : _unavailable.isNotEmpty
        ? "Showing previews for unavailable originals."
        : null;
  }

  @override
  void focus(int spread, {bool force = false}) {
    if (!force && spread == center) return;
    super.focus(spread, force: force);
    if (_unavailable.isNotEmpty) {
      _unavailable.retainAll(_visible);
      _updateStatus();
    }
    _prefetch?.cancel();
    _prefetch = Timer(const Duration(milliseconds: 320), _upgrade);
  }

  Iterable<int> get _visible => doc.visible(center).expand(doc.ids);

  Future<void> _upgrade() async {
    if (_loading || isClosed) return;
    _loading = true;
    try {
      while (!isClosed) {
        final id = _visible
            .where(
              (i) =>
                  !_originals.containsKey(i) &&
                  !_unavailable.contains(i) &&
                  files.containsKey(i),
            )
            .firstOrNull;
        if (id == null) break;
        final source = await _original(id);
        if (isClosed) return;
        if (source == null) {
          _unavailable.add(id);
          _updateStatus();
        } else {
          refresh(id);
        }
      }
    } finally {
      _loading = false;
    }
  }

  Future<File?> _original(int id) async {
    final photo = files[id];
    if (photo == null || isClosed) return null;
    try {
      final cached = _originals[id];
      if (cached != null && await cached.exists()) return cached;
      final file = await getFileForEditing(photo);
      if (file != null) _originals[id] = file;
      return file;
    } catch (_) {
      return null;
    }
  }

  Future<ui.Image?> _preview(int id, int edge, {bool original = false}) async {
    final photo = files[id];
    if (photo == null || isClosed) return null;
    final file = original ? await _original(id) : _originals[id];
    if (file != null && edge > 144) {
      try {
        return await decodePreview(
          await ui.ImmutableBuffer.fromFilePath(file.path),
          edge,
        );
      } catch (_) {
        _originals.remove(id);
        _unavailable.add(id);
        _updateStatus();
      }
    }
    try {
      final bytes = await getThumbnail(photo);
      if (bytes == null || isClosed) return null;
      return await decodePreview(
        await ui.ImmutableBuffer.fromUint8List(bytes),
        edge,
      );
    } catch (_) {
      return null;
    }
  }

  Future<PhotobookPrint> printJob(String path) => _editor.printJob(path: path);

  Future<ui.Image?> printImage(int id, Size target) async {
    final path = await _original(id);
    if (path == null) return null;
    try {
      return await decodePreview(
        await ui.ImmutableBuffer.fromFilePath(path.path),
        8192,
        fill: target,
      );
    } catch (_) {
      _originals.remove(id);
      return null;
    }
  }

  @override
  Future<ui.Image?> render(int page, int size) =>
      renderBookPage(doc, page, size, (id, _) => _preview(id, size));

  Future<ui.Image?> cropImage(Json slot) =>
      _preview(doc.photoId(slot), 1600, original: true);

  @override
  void dispose() {
    status.dispose();
    _prefetch?.cancel();
    _editor.dispose();
    super.dispose();
  }
}
