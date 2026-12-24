import "dart:async";
import "dart:ffi" show Pointer, Uint8, Uint8Pointer;
import "dart:io";
import "dart:typed_data";
import "dart:ui" as ui;

import "package:material_ui/material_ui.dart";
import "package:photos/core/configuration.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/wake_lock_service.dart";
import "package:photos/src/rust/api/photobook_api.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";
import "package:photos/utils/share_util.dart" show shareButtonRect;
import "package:share_plus/share_plus.dart";
import "package:url_launcher/url_launcher.dart";

const _countries = {
  "AU": "Australia",
  "AT": "Austria",
  "BE": "Belgium",
  "CA": "Canada",
  "CZ": "Czechia",
  "DK": "Denmark",
  "FI": "Finland",
  "FR": "France",
  "DE": "Germany",
  "HK": "Hong Kong",
  "IE": "Ireland",
  "IL": "Israel",
  "IT": "Italy",
  "JP": "Japan",
  "MY": "Malaysia",
  "NL": "Netherlands",
  "NZ": "New Zealand",
  "NO": "Norway",
  "PL": "Poland",
  "PT": "Portugal",
  "SG": "Singapore",
  "ES": "Spain",
  "SE": "Sweden",
  "CH": "Switzerland",
  "GB": "United Kingdom",
  "US": "United States",
};

class PrintBook extends StatefulWidget {
  const PrintBook({required this.deck, required this.order, super.key});

  final AlbumDeck deck;
  final bool order;

  @override
  State<PrintBook> createState() => _PrintBookState();
}

class _PrintBookState extends State<PrintBook> {
  final _user = Configuration.instance.getUserID();
  late final _book = widget.deck.doc;
  late final _blanks = [
    for (var i = 1; i < _book.pages.length - 1; i++)
      if (_book.slots(i).isEmpty &&
          (_book.pages[i]["center"] as String).trim().isEmpty)
        i,
  ];
  late final _cover = widget.deck.tile(0);
  late String? _country =
      _countries.containsKey(ui.PlatformDispatcher.instance.locale.countryCode)
      ? ui.PlatformDispatcher.instance.locale.countryCode
      : null;
  Directory? _folder;
  File get _pdf => File("${_folder!.path}/photobook.pdf");
  PhotobookPrint? _job;
  PhotobookInterrupt? _interrupt;
  bool _uploadStarted = false;
  bool _available = false;
  bool _ready = false;
  bool _uploaded = false;
  Uri? _checkout;
  String? _error;
  String? _status;
  double? _progress;
  bool _cancelled = false;
  bool get _busy => _status != null;

  void _stop() {
    _cancelled = true;
    _interrupt?.stop();
  }

  @override
  void dispose() {
    _stop();
    if (!_busy) unawaited(_cleanUp());
    super.dispose();
  }

  Future<void> _cleanUp() async {
    final job = _job;
    _job = null;
    _interrupt?.dispose();
    _interrupt = null;
    try {
      await job?.cancel();
    } finally {
      job?.dispose();
      if (_folder case final folder?) {
        try {
          await folder.delete(recursive: true);
        } on FileSystemException {
          // Photos also clears its temporary directory at startup and logout.
        }
        _folder = null;
      }
    }
  }

  void _checkActive() {
    if (_cancelled || !mounted || Configuration.instance.getUserID() != _user) {
      throw const _Stopped();
    }
  }

  void _update(String message, [double? progress]) {
    _checkActive();
    setState(() {
      _status = message;
      _progress = progress;
    });
  }

  Future<Uint8List> _renderPage(int index, int edge) async {
    final count = _book.pages.length;
    _update("Creating page ${index + 1} of $count", index / count);
    final image = await renderBookPage(_book, index, edge, (id, target) {
      _checkActive();
      return widget.deck.printImage(id, target);
    }, forPrint: true);
    try {
      _checkActive();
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
    _checkActive();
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

  Future<void> _generate(PhotobookPrint job) async {
    _update("Preparing print PDF…");
    final edge = await job.startPdf();
    try {
      await renderPrintPages(
        count: _book.pages.length,
        render: (i) => _renderPage(i, edge),
        encode: (i, rgba) => _addPage(job, i, rgba),
      );
    } on MissingOriginal catch (error) {
      _error =
          "Couldn’t load an original on ${_book.label(error.page).toLowerCase()}. Check your connection or remove the photo in the editor.";
      return;
    }
    _checkActive();
    _ready = true;
  }

  Future<void> _order(PhotobookPrint job) async {
    if (!_uploaded) _update("Uploading book…", 0);
    while (!_uploaded) {
      _checkActive();
      _uploadStarted = true;
      final percent = await job.uploadNext();
      _uploaded = percent == 100;
      _update("Uploading book · $percent%", percent / 100);
    }
    _update("Opening checkout…");
    _checkout ??= Uri.parse(await job.checkout());
    _checkActive();
    if (!mounted ||
        ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    if (!await launchUrl(_checkout!, mode: LaunchMode.externalApplication)) {
      _error = "Couldn’t open your browser. Try again.";
    }
  }

  Future<void> _share() async {
    _update("Sharing PDF…");
    final result = await SharePlus.instance.share(
      ShareParams(
        files: [XFile(_pdf.path, mimeType: "application/pdf")],
        sharePositionOrigin: shareButtonRect(context, null),
      ),
    );
    if (result.status == ShareResultStatus.unavailable) {
      _error = "Sharing is unavailable on this device.";
    }
  }

  Future<void> _run() async {
    if (_busy) return;
    _error = null;
    _cancelled = false;
    final checking = widget.order && !_available;
    final keepAwake = !checking && !_uploaded && (widget.order || !_ready);
    if (keepAwake) {
      wakeLockService.updateWakeLock(
        enable: true,
        wakeLockFor: WakeLockFor.photobook,
      );
    }
    try {
      _update(checking ? "Checking delivery…" : "Preparing book…");
      _folder ??= await Directory(
        Configuration.instance.getTempDirectory(),
      ).createTemp("book-");
      _checkActive();
      final job = _job ??= await widget.deck.printJob(_pdf.path);
      _checkActive();
      _interrupt ??= job.interrupt();
      if (checking) {
        _available = await job.checkDelivery(country: _country!);
        if (!_available) {
          _error =
              "Standard delivery isn’t available here. Choose another country.";
        }
      } else if (widget.order) {
        if (!_ready) await _generate(job);
        if (_ready) await _order(job);
      } else if (_ready) {
        await _share();
      } else {
        await _generate(job);
      }
    } on _Stopped {
      _cancelled = true;
    } on PrintError catch (error) {
      if (error == PrintError.expired) _uploaded = false;
      if (!_uploaded && error != PrintError.network) _uploadStarted = false;
      _error = switch (error) {
        PrintError.cancelled => null,
        PrintError.invalidBook => "Place at least one photo in the book.",
        PrintError.invalidTitle =>
          "Check your spine title and remove any emoji.",
        PrintError.network =>
          "Can’t reach the order service. Check your connection and retry.",
        PrintError.busy =>
          "Checkout is still being prepared. Try again shortly.",
        PrintError.expired => "Your upload expired. Upload again to continue.",
        PrintError.storage => "Check the free space on your device and retry.",
        PrintError.encoding => "Couldn’t process this page for print.",
        PrintError.tooLarge => "This PDF exceeds the 2 GiB order limit.",
        PrintError.rejected =>
          "The order service couldn’t accept this book. Try again.",
      };
    } on FileSystemException {
      _error = "Check the free space on your device and retry.";
    } catch (_) {
      _error = "Couldn’t finish that step. Try again.";
    } finally {
      if (keepAwake) {
        wakeLockService.updateWakeLock(
          enable: false,
          wakeLockFor: WakeLockFor.photobook,
        );
      }
      if (!mounted || (_cancelled && !_uploaded) || (!checking && !_ready)) {
        await _cleanUp();
        _ready = _available = _uploadStarted = _uploaded = false;
        _checkout = null;
      }
      if (mounted) {
        setState(() {
          if (_cancelled) _error = null;
          _status = null;
          _progress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final order = widget.order;
    final price = _book.data["price"];
    final action = switch (order) {
      false when !_ready => "Create PDF",
      false => "Share PDF",
      true when !_available => "Check delivery",
      true when _checkout != null => "Reopen checkout",
      true when _uploaded => "Continue to checkout",
      true when _uploadStarted => "Resume upload",
      true => "Upload & continue to checkout",
    };
    return PopScope<void>(
      canPop: !_busy,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _busy) setState(_stop);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(order ? "Order book" : "Export PDF")),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
            children: [
              Center(
                child: Container(
                  width: 156,
                  height: 156,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    boxShadow: [
                      BoxShadow(
                        color: Color(0x26000000),
                        blurRadius: 14,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                  child: ValueListenableBuilder(
                    valueListenable: _cover,
                    builder: (_, image, _) => RawImage(image: image),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              Text(
                "Layflat · 21 × 21 cm",
                style: theme.textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                "${_book.pages.length} pages including covers · 190 gsm gloss",
                textAlign: TextAlign.center,
              ),
              if (_blanks.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  _blanks.length == 1
                      ? "Page ${_blanks.first} will print blank."
                      : "${_blanks.length} interior pages will print blank.",
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ],
              if (order) ...[
                const SizedBox(height: 8),
                Text(
                  "USD $price or EUR $price, based on your region",
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                Text("Spine title", style: theme.textTheme.labelLarge),
                Text(_book.title.isEmpty ? "Blank spine" : _book.title),
                const SizedBox(height: 20),
                DropdownButtonFormField<String>(
                  initialValue: _country,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: "Delivery country or region",
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final country in _countries.entries)
                      DropdownMenuItem(
                        value: country.key,
                        child: Text(country.value),
                      ),
                  ],
                  onChanged: _busy || _uploadStarted
                      ? null
                      : (value) => setState(() {
                          _country = value;
                          _available = false;
                          _error = null;
                        }),
                ),
                const SizedBox(height: 16),
                if (_available)
                  Text(
                    "Free standard shipping is available.",
                    style: TextStyle(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                const SizedBox(height: 8),
                Text(
                  _checkout != null
                      ? "Finish payment in your browser. Check your email for order confirmation."
                      : _available
                      ? "Continuing uploads the print PDF and spine title to Ente. Enter your address and pay on Shopify. Prodigi prints your book after payment."
                      : "We’ll check shipping using your country and book format. Your photos stay on this device during this check.",
                ),
              ] else ...[
                const SizedBox(height: 24),
                Text(
                  _ready
                      ? "Your print PDF is ready. Share a copy before leaving this screen."
                      : "Creates a 300 dpi CMYK PDF from your original photos. The spine title is sent separately when you order.",
                ),
              ],
              const SizedBox(height: 24),
              if (_error case final message?) ...[
                Text(message, style: TextStyle(color: theme.colorScheme.error)),
                const SizedBox(height: 12),
              ],
              if (_busy) ...[
                LinearProgressIndicator(value: _progress),
                const SizedBox(height: 12),
                Text(
                  _cancelled ? "Stopping…" : _status!,
                  textAlign: TextAlign.center,
                ),
                if (order || !_ready)
                  TextButton(
                    onPressed: _cancelled ? null : () => setState(_stop),
                    child: const Text("Cancel"),
                  ),
              ] else
                FilledButton(
                  onPressed: order && _country == null ? null : _run,
                  child: Text(action, textAlign: TextAlign.center),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Stopped implements Exception {
  const _Stopped();
}
