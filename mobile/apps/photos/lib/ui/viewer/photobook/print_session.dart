import "dart:async";
import "dart:ffi" show Pointer, Uint8, Uint8Pointer;
import "dart:io";
import "dart:typed_data";
import "dart:ui" as ui;

import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:path/path.dart" as path;
import "package:photos/core/configuration.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/wake_lock_service.dart";
import "package:photos/src/rust/api/photobook_api.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";
import "package:share_plus/share_plus.dart";
import "package:url_launcher/url_launcher.dart";

class PrintSession {
  PrintSession(this.deck) : _book = deck.doc;
  final AlbumDeck deck;
  final _user = Configuration.instance.getUserID();
  final Document _book;
  static const _prefix = "book-";
  static final _active = <String>{};
  static Directory get _temp =>
      Directory(Configuration.instance.getTempDirectory());
  static File _file(Directory folder) =>
      File(path.join(folder.path, "photobook.pdf"));
  Directory? _folder;
  File get _pdf => _file(_folder!);
  bool get hasPdf => _folder != null && _pdf.existsSync();
  late final _job = _open();
  PhotobookInterrupt? _interrupt;
  bool _cancelled = false;

  static Future<void> clearStalePdfs() async {
    try {
      await for (final folder in _temp.list(followLinks: false)) {
        if (folder is Directory &&
            path.basename(folder.path).startsWith(_prefix)) {
          await _delete(folder, stale: true);
        }
      }
    } on FileSystemException catch (error) {
      Logger("PrintSession").warning("Could not list old PDFs", error);
    }
  }

  static Future<void> _delete(Directory folder, {bool stale = false}) async {
    try {
      final pdf = _file(folder);
      final exists = await pdf.exists();
      if (stale && (!exists || _active.contains(folder.path))) return;
      if (exists) await pdf.delete();
      await folder.delete();
    } on FileSystemException catch (error) {
      Logger("PrintSession").warning("Could not clear print files", error);
    }
  }

  Future<PhotobookPrint> _open() async {
    final folder = _folder = await _temp.createTemp(_prefix);
    _active.add(folder.path);
    checkActive();
    final job = await deck.printJob(_pdf.path);
    _interrupt = job.interrupt();
    return job;
  }

  void stop() {
    _cancelled = true;
    _interrupt?.stop();
  }

  void checkActive() {
    if (_cancelled || Configuration.instance.getUserID() != _user) {
      throw PrintError.cancelled;
    }
  }

  void keepAwake(bool enable) => wakeLockService.updateWakeLock(
    enable: enable,
    wakeLockFor: WakeLockFor.photobook,
  );

  Future<void> close() async {
    stop();
    PhotobookPrint? job;
    try {
      job = await _job;
      await job.cancel();
    } on PrintError {
      // Opening the job may itself have failed.
    } on FileSystemException {
      return;
    } finally {
      _interrupt?.dispose();
      job?.dispose();
      if (_folder case final folder?) {
        await _delete(folder);
        _active.remove(folder.path);
      }
    }
  }

  Future<bool> checkDelivery(String country) async {
    final job = await _job;
    checkActive();
    return job.checkDelivery(country: country);
  }

  Future<void> generate(ValueChanged<int> onPage) async {
    final job = await _job;
    checkActive();
    final edge = await job.startPdf();
    await renderPrintPages(
      count: _book.pages.length,
      render: (i) {
        checkActive();
        onPage(i + 1);
        return _renderPage(i, edge);
      },
      encode: (i, rgba) => _addPage(job, i, rgba),
    );
    checkActive();
  }

  Future<Uint8List> _renderPage(int index, int edge) async {
    final image = await renderBookPage(_book, index, edge, (id, target) {
      checkActive();
      return deck.printImage(id, target);
    }, forPrint: true);
    try {
      checkActive();
      final bytes = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      if (bytes == null) throw PrintError.encoding;
      return Uint8List.sublistView(bytes);
    } finally {
      image.dispose();
    }
  }

  Future<void> _addPage(PhotobookPrint job, int index, Uint8List rgba) async {
    checkActive();
    final (page, address) = allocatePhotobookPage(length: rgba.length);
    try {
      // The address is valid only until addPage takes ownership of the buffer.
      Pointer<Uint8>.fromAddress(
        address,
      ).asTypedList(rgba.length).setAll(0, rgba);
      await job.addPage(index: index, page: page);
    } finally {
      page.dispose();
    }
  }

  Future<int> uploadNext() async => (await _job).uploadNext();
  Future<Uri> checkout() async => Uri.parse(await (await _job).checkout());

  Future<bool> open(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  Future<bool> share(Rect origin) async {
    final result = await SharePlus.instance.share(
      ShareParams(
        files: [XFile(_pdf.path, mimeType: "application/pdf")],
        sharePositionOrigin: origin,
      ),
    );
    return result.status != ShareResultStatus.unavailable;
  }
}
