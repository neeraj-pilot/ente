import "dart:async";
import "dart:convert";
import "dart:io";
import "dart:ui" as ui;

import "package:flutter/services.dart";
import "package:flutter_rust_bridge/flutter_rust_bridge.dart" show Int64List;
import "package:material_ui/material_ui.dart";
import "package:photos/core/configuration.dart";
import "package:photos/models/file/file.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/services/favorites_service.dart";
import "package:photos/src/rust/api/memories_api.dart" show TripBook;
import "package:photos/src/rust/api/photobook_api.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";

class BookSource {
  const BookSource({
    required this.title,
    required this.draftKey,
    required this.coverID,
    this.trip,
    this.year,
  });
  final String title;
  final String draftKey;
  final int? coverID;
  final TripBook? trip;
  final ({int number, List<String> names})? year;
}

enum BookStatus { saved, saving, saveFailed, missing, previews }

class AlbumDeck extends Deck {
  AlbumDeck(this.source, this.files);
  final BookSource source;
  String? unavailableLabel;
  final Map<int, EnteFile> files;
  final _editor = PhotobookEditor.create();
  late final buyerCountry = photobookBuyerCountry();
  final _user = Configuration.instance.getUserID()!;
  final _drafts = Configuration.instance.photobookDrafts;
  final _originals = <int, File>{};
  final _unavailable = <int>{};
  final _previewAspects = <int, double>{};
  Timer? _prefetch;
  bool _loading = false;
  final status = ValueNotifier(BookStatus.saved);
  int _saving = 0;
  bool _missing = false;
  bool _saveFailed = false;

  Map<String, String> get captions => {
    for (final id in doc.placed.keys)
      if (files[id]?.caption case final String caption)
        if (caption.trim().isNotEmpty) id.toString(): caption,
  };

  Future<Document> open() async {
    String? draft;
    try {
      draft = await _drafts.read(_user, source.draftKey);
      PhotobookFile photo(int id, EnteFile file) => PhotobookFile(
        id: id,
        fileType: file.fileType.index,
        name: file.displayName,
        createdAtMicros:
            file.pubMagicMetadata?.editedTime ?? file.creationTime ?? 0,
        width: file.width,
        height: file.height,
      );
      if (source.year case final year?) {
        final favorites = FavoritesService.instance;
        await favorites.ready;
        final yearFiles = <PhotobookYearFile>[];
        for (final MapEntry(key: id, value: file) in files.entries) {
          final date = file.galleryDateTime;
          yearFiles.add(
            PhotobookYearFile(
              file: photo(id, file),
              month: date.month,
              day: date.day,
              favorite: favorites.isFavoriteCache(file),
            ),
          );
        }
        return Document.parse(
          await _editor.openYear(
            files: yearFiles,
            year: year.number,
            monthNames: year.names,
            coverId: source.coverID,
            draft: draft,
          ),
        );
      }
      return Document.parse(
        await _editor.open(
          files: [
            for (final MapEntry(key: id, value: file) in files.entries)
              photo(id, file),
          ],
          coverId: source.coverID,
          title: source.title,
          draft: draft,
          mightBelong: source.trip?.mightBelong ?? Int64List.fromList(const []),
        ),
      );
    } on PlatformException {
      if (draft == null) rethrow;
      throw PlatformException(code: "draft");
    } on FileSystemException {
      throw PlatformException(code: "draft");
    }
  }

  @override
  void accept(Document next) {
    _missing = next.placed.keys.any((id) => !files.containsKey(id));
    super.accept(next);
    _updateStatus();
  }

  Future<Document> edit(int page, Json change) {
    if (change case {"op": "rotate", "slot": final int slot}) {
      final id = doc.photoId(doc.slots(page)[slot]);
      change = {...change, "aspect": _previewAspects[id]};
    }
    return _save(
      _editor.edit(page: BigInt.from(page), change: jsonEncode(change)),
      discard: change["op"] == "startOver",
    );
  }

  Future<Document> history(int page, {required bool redo}) =>
      _save(_editor.history(page: BigInt.from(page), redo: redo));

  Future<Document> _save(Future<String> reply, {bool discard = false}) async {
    final next = Document.parse(await reply);
    unawaited(_persist(next, discard));
    return next;
  }

  Future<void> _persist(Document next, bool discard) async {
    _saving++;
    _updateStatus();
    try {
      if (discard) {
        await _drafts.discard(_user, source.draftKey);
      } else {
        final draft = {"book": next.book, "focus": next.focus};
        await _drafts.save(_user, source.draftKey, jsonEncode(draft));
      }
      _saveFailed = false;
    } catch (_) {
      _saveFailed = true;
    }
    _saving--;
    _updateStatus();
  }

  void _updateStatus() {
    if (isClosed) return;
    status.value = _saving > 0
        ? BookStatus.saving
        : _saveFailed
        ? BookStatus.saveFailed
        : _missing
        ? BookStatus.missing
        : _unavailable.isNotEmpty
        ? BookStatus.previews
        : BookStatus.saved;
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
    Future<ui.Image> decode(ui.ImmutableBuffer bytes) async {
      final image = await decodePreview(bytes, edge);
      if (edge > 144 || !_previewAspects.containsKey(id)) {
        _previewAspects[id] = image.width / image.height;
      }
      return image;
    }

    final file = original ? await _original(id) : _originals[id];
    if (file != null && edge > 144) {
      try {
        return await decode(await ui.ImmutableBuffer.fromFilePath(file.path));
      } catch (_) {
        _originals.remove(id);
        _unavailable.add(id);
        _updateStatus();
      }
    }
    try {
      final bytes = await getThumbnail(photo);
      if (bytes == null || isClosed) return null;
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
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
  Future<ui.Image?> render(int page, int size) => renderBookPage(
    doc,
    page,
    size,
    (id, _) => _preview(id, size),
    unavailable: unavailableLabel,
  );

  Future<ui.Image?> layoutImage(int id) => _preview(id, 144);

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
