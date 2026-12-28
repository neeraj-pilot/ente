import "dart:async";
import "dart:ui" as ui;

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/src/rust/api/photobook_api.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/book_order.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/editor_sheet.dart";
import "package:photos/ui/viewer/photobook/page_image.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";
import "package:photos/ui/viewer/photobook/print_book.dart";
import "package:photos/ui/viewer/photobook/print_session.dart";
import "package:shared_preferences/shared_preferences.dart";

import "../../component_fonts.dart";

class _Deck extends Fake implements AlbumDeck {
  @override
  bool reading = false;
  @override
  final doc = Document({
    "book": {"title": "Lisbon", "pages": List<Json>.filled(48, {})},
    "print_check": <String, dynamic>{
      "empty": <int>[],
      "soft": [],
      "missing": [],
    },
  });

  final cover = ValueNotifier<ui.Image?>(null);
  @override
  ValueNotifier<ui.Image?> tile(int page) => cover;
}

class _Session extends Fake implements PrintSession {
  final delivery = Completer<bool>();
  final generated = Completer<void>();
  final upload = <Future<int> Function()>[];
  final wake = <bool>[];
  final opened = <Uri>[];
  String? destination;
  int checkouts = 0, generations = 0, shares = 0;
  bool stopped = false, closed = false, canOpen = true;
  bool expired = false;
  @override
  bool hasPdf = false;
  Completer<bool>? sharing;

  @override
  Future<bool> checkDelivery(String country) {
    destination = country;
    return delivery.future;
  }

  @override
  Future<void> generate(ValueChanged<int> onPage) {
    generations++;
    onPage(12);
    return generated.future.then((_) {
      hasPdf = true;
    });
  }

  @override
  void keepAwake(bool enable) => wake.add(enable);

  @override
  Future<int> uploadNext() =>
      upload.isEmpty ? Future.value(100) : upload.removeAt(0)();

  @override
  Future<Uri> checkout() async {
    checkouts++;
    if (expired) throw PrintError.expired;
    return Uri.parse("https://example.invalid/payment");
  }

  @override
  Future<bool> open(Uri url) async {
    opened.add(url);
    return canOpen;
  }

  @override
  Future<bool> share(Rect origin) async {
    shares++;
    return sharing?.future ?? true;
  }

  @override
  void checkActive() {
    if (stopped) throw PrintError.cancelled;
  }

  @override
  void stop() => stopped = true;

  @override
  Future<void> close() async => closed = true;
}

class _Order extends BookOrder {
  _Order(LocalSettings settings) : super(_Deck(), settings);

  late _Session session;

  @override
  _Session createSession() => session = _Session();

  @override
  String get amount => country == "DE" ? "€99" : r"$99";
}

Future<void> _show(
  WidgetTester tester,
  _Order order, {
  ValueChanged<PrintTarget>? jump,
  Size size = const Size(390, 844),
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      theme: ComponentTheme.lightTheme(),
      home: Scaffold(
        bottomNavigationBar: Builder(
          builder: (context) => OrderBar(order, () async {
            order.show();
            final target = await showPrintBook(context, order);
            if (target != null) jump?.call(target);
          }),
        ),
      ),
    ),
  );
  await tester.tap(find.text("Order"));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

ButtonComponentVariant _buttonVariant(WidgetTester tester, String label) =>
    tester
        .widget<ButtonComponent>(
          find.ancestor(
            of: find.text(label),
            matching: find.byType(ButtonComponent),
          ),
        )
        .variant;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(
    () => loadComponentFont("Inter", ["Regular", "Medium", "SemiBold", "Bold"]),
  );
  late _Order order;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final settings = LocalSettings(await SharedPreferences.getInstance());
    await settings.setPhotobookCountry("DE");
    order = _Order(settings);
    addTearDown(order.dispose);
  });

  for (final width in [320.0, 390.0]) {
    testWidgets(
      "the spine line fits without changing the review height at $width dp",
      (tester) async {
        await _show(tester, order);
        tester.view.physicalSize = Size(width, 844);
        order.session.delivery.complete(true);
        await tester.pumpAndSettle();
        final summary = find.text("48 pages · Layflat · 21 × 21 cm · gloss");
        final line = find.text("On the spine: Lisbon");
        expect(line, findsOneWidget);
        expect(
          tester.getTopLeft(line).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(summary).dy),
        );
        final heading = find.text("Order your book");
        final top = tester.getTopLeft(heading);
        for (final title in ["", "Lisbon ${"West " * 22}2026"]) {
          await tester.tap(find.byTooltip("Close"));
          await tester.pumpAndSettle();
          order.book.book["title"] = title;
          await tester.tap(find.text("Order"));
          await tester.pump();
          order.session.delivery.complete(true);
          await tester.pumpAndSettle();
          expect(tester.getTopLeft(heading), top);
          if (title.isEmpty) {
            expect(find.text("Untitled book"), findsOneWidget);
            expect(find.text("Nothing on the spine"), findsOneWidget);
          } else {
            final card = find
                .ancestor(of: find.text(title), matching: find.byType(Material))
                .first;
            final cover = find.descendant(
              of: card,
              matching: find.byType(PageImage),
            );
            final left =
                tester.getTopLeft(cover).dx - tester.getTopLeft(card).dx;
            final right =
                tester.getTopRight(card).dx -
                tester.getTopRight(find.text(title)).dx;
            expect(left, 16);
            expect(right, closeTo(left, .1));
            final text = tester.widget<Text>(
              find.textContaining("On the spine:"),
            );
            expect(text.data, startsWith("On the spine: Lisbon"));
            expect(text.data, contains("…"));
            expect(text.data, endsWith("2026"));
            expect(text.semanticsLabel, "On the spine: $title");
          }
        }
      },
    );
  }
  testWidgets(
    "a late delivery result cannot overwrite the new country, retry checks it again",
    (tester) async {
      await _show(tester, order);
      final first = order.session;
      expect(first.destination, "DE");
      expect(find.text("Checking delivery…"), findsNWidgets(2));
      await tester.tap(find.text("Germany"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final items = tester.widgetList<MenuComponent>(
        find.byType(MenuComponent),
      );
      expect(
        items.where((item) => item.trailing != null).single.title,
        "Germany",
      );
      final names = items.map((item) => item.title).toList();
      expect(names, orderedEquals([...names]..sort()));
      final title = find.text("Choose a delivery country").last;
      final close = find.byTooltip("Close").last;
      final heading = tester.getCenter(title);
      final button = tester.getCenter(close);
      final start = tester.getTopLeft(find.text(names.first));
      await tester.ensureVisible(
        find.widgetWithText(MenuComponent, "United States"),
      );
      await tester.pump();
      expect(tester.getTopLeft(find.text(names.first)).dy, lessThan(start.dy));
      expect(tester.getCenter(title), heading);
      expect(tester.getCenter(close), button);
      await tester.tap(find.text("United States"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(first.closed, isTrue);
      expect(order.session.destination, "US");
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final next = _Order(LocalSettings(prefs));
      expect(next.country, "US");
      next.dispose();
      first.delivery.complete(true);
      await tester.pump();
      expect(order.delivery, Delivery.checking);
      final top = tester.getTopLeft(find.text("Order your book")).dy;
      order.session.delivery.completeError(PrintError.network);
      await tester.pumpAndSettle();
      expect(find.text("Couldn’t check delivery. Try again."), findsOneWidget);
      expect(tester.getTopLeft(find.text("Order your book")).dy, top);
      expect(
        tester.getTopLeft(find.text("Retry")).dx,
        tester.getTopLeft(find.text("Couldn’t check delivery.")).dx,
      );
      expect(find.text(r"$99"), findsOneWidget);
      await tester.tap(find.text("Retry"));
      await tester.pump();
      expect(order.session.destination, "US");
      order.session.delivery.complete(false);
      await tester.pumpAndSettle();
      expect(find.text("We don’t deliver there yet"), findsNWidgets(2));
      expect(tester.getTopLeft(find.text("Order your book")).dy, top);
      await tester.tap(find.text("Continue to payment"));
      expect(order.session.generations, 0);
    },
  );

  testWidgets("print problems target the first affected page and photo", (
    tester,
  ) async {
    order.checks.addAll({
      "empty": [3, 9],
      "soft": [
        [5, 2],
        [7, 1],
        [12, 0],
      ],
      "missing": [
        [17, 1],
      ],
    });
    final targets = <PrintTarget>[];
    await _show(tester, order, jump: targets.add);
    for (final label in [
      "2 empty pages",
      "3 photos may print soft",
      "1 original is missing",
    ]) {
      order.session.delivery.complete(true);
      await tester.pumpAndSettle();
      expect(find.text("A photo’s original is missing."), findsOneWidget);
      await tester.tap(find.text("Continue to payment"));
      expect(order.running, isFalse);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      if (targets.length < 3) {
        await tester.tap(find.text("Order"));
        await tester.pump();
      }
    }
    expect(targets, [
      (page: 3, slot: null),
      (page: 5, slot: 2),
      (page: 17, slot: 1),
    ]);
  });

  testWidgets(
    "closing and reopening the sheet keeps one job and resumes the upload",
    (tester) async {
      await _show(tester, order);
      final session = order.session;
      final copy = find.text("Share the PDF");
      session.delivery.complete(true);
      await tester.pumpAndSettle();
      expect(copy, findsNothing);
      expect(find.text("The book is ready to print"), findsOneWidget);
      expect(
        find.text("No empty pages, and every photo is sharp enough."),
        findsOneWidget,
      );
      expect(find.text("Only this book is sent for printing."), findsOneWidget);
      expect(find.text("We deliver to Germany"), findsOneWidget);
      await tester.tap(find.text("Continue to payment"));
      await tester.pumpAndSettle();
      expect(find.text("Getting page 12 of 48 ready"), findsOneWidget);
      await tester.tapAt(const Offset(90, 70));
      await tester.pumpAndSettle();
      expect(find.byType(PrintBook), findsNothing);
      expect(session.stopped, isFalse);
      expect(find.text("12 / 48"), findsOneWidget);
      await tester.tap(find.text("12 / 48"));
      await tester.pumpAndSettle();
      expect(find.text("Getting page 12 of 48 ready"), findsOneWidget);
      final part = Completer<int>();
      session.upload.addAll([() async => 40, () => part.future]);
      session.generated.complete();
      await tester.pumpAndSettle();
      expect(find.text("Uploading, 40%"), findsOneWidget);
      expect(copy, findsNothing);
      part.completeError(PrintError.network);
      await tester.pumpAndSettle();
      expect(find.text("Order"), findsOneWidget);
      session.sharing = Completer<bool>();
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(copy, findsNothing);
      expect(order.stage, PrintStage.sharing);
      session.sharing!.complete(false);
      await tester.pumpAndSettle();
      expect(session.shares, 1);
      expect(find.textContaining("Couldn’t share the PDF"), findsOneWidget);
      session.sharing = null;
      expect(order.percent, 40);
      expect(order.resumable, isTrue);
      await tester.tap(find.text("Resume upload"));
      await tester.pumpAndSettle();
      expect(session.generations, 1);
      expect(session.opened, hasLength(1));
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(session.shares, 2);
      expect(session.generations, 1);
      expect(order.stage, PrintStage.opened);
      await tester.tap(find.text("Open it again"));
      await tester.pumpAndSettle();
      expect(session.checkouts, 1);
      expect(session.opened.last, session.opened.first);
      expect(session.opened, hasLength(2));
      session.hasPdf = false;
      await tester.tap(find.text("Open it again"));
      await tester.pumpAndSettle();
      expect(copy, findsNothing);
      await tester.tap(find.text("Done"));
      await tester.pumpAndSettle();
      expect(session.closed, isTrue);
      expect(order.stage, PrintStage.review);
    },
  );

  testWidgets(
    "a background checkout waits for resume and retries the same URL",
    (tester) async {
      order.show();
      final session = order.session..canOpen = false;
      session.delivery.complete(true);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      final running = order.run();
      session.generated.complete();
      await tester.pump();
      expect(order.stage, PrintStage.opening);
      expect(session.opened, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await running;
      expect(order.stage, PrintStage.failed);
      expect(order.pdfFailed, isFalse);
      session.canOpen = true;
      await order.retry();
      expect(order.stage, PrintStage.opened);
      expect(session.opened, hasLength(2));
      expect(session.checkouts, 1);
    },
  );

  testWidgets("cancelling while waiting for foreground prevents launching", (
    tester,
  ) async {
    order.show();
    final session = order.session;
    session.delivery.complete(true);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final running = order.run();
    session.generated.complete();
    await tester.pump();
    order.cancel();
    await running;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(session.opened, isEmpty);
    expect(session.closed, isTrue);
    expect(session.wake, [true, false]);
    expect(order.stage, PrintStage.review);
  });

  testWidgets(
    "landscape pins payment and export actions while the details scroll",
    (tester) async {
      order.checks["empty"] = [2];
      await _show(tester, order, size: const Size(800, 320));
      final session = order.session;
      session.delivery.complete(true);
      await tester.pumpAndSettle();
      final total = find.text("Total, delivery included");
      final pay = find.text("Continue to payment");
      final scroll = find.byType(SingleChildScrollView);
      final price = tester.getRect(total);
      final action = tester.getRect(pay.hitTestable());
      expect(price.bottom, lessThan(action.top));
      final summary = find.text("Lisbon");
      final start = tester.getTopLeft(summary);
      await tester.drag(scroll, const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(summary).dy, lessThan(start.dy));
      expect(tester.getRect(total), price);
      expect(tester.getRect(pay), action);
      await tester.tap(find.text("Share a PDF instead"));
      await tester.pumpAndSettle();
      final cancel = find.text("Cancel");
      final bottom = tester.getCenter(cancel.hitTestable()).dy;
      expect(find.ancestor(of: cancel, matching: scroll), findsNothing);
      await tester.drag(scroll, const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(tester.getCenter(cancel).dy, bottom);
      session.generated.complete();
      await tester.pumpAndSettle();
      final share = find.text("Share PDF");
      expect(tester.getCenter(share.hitTestable()).dy, bottom);
      expect(session.shares, 0);
      await tester.tap(share);
      await tester.pumpAndSettle();
      expect(session.shares, 1);
      expect(session.generations, 1);
    },
  );

  testWidgets("Export PDF stays above the safe edge in both orientations", (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        theme: ComponentTheme.lightTheme(),
        home: const Scaffold(),
      ),
    );
    final context = tester.element(find.byType(Scaffold));
    final export = order.exportPdf();
    for (final wide in [true, false]) {
      tester.view.physicalSize = wide
          ? const Size(832, 384)
          : const Size(384, 832);
      final padding = FakeViewPadding(
        top: 24,
        right: wide ? 48 : 0,
        bottom: 16,
      );
      tester.view.viewPadding = padding;
      tester.view.padding = padding;
      await tester.pumpAndSettle();
      final sheet = showPrintBook(context, order);
      await tester.pumpAndSettle();
      final panel = tester.getRect(find.byType(EditorSheet));
      if (wide) {
        expect(panel, const Rect.fromLTWH(412, 0, 420, 384));
      } else {
        expect(panel.bottom, 832);
        expect(panel.width, 384);
        expect(panel.top, greaterThan(24));
      }
      final cancel = find.ancestor(
        of: find.text("Cancel"),
        matching: find.byType(ButtonComponent),
      );
      expect(cancel.hitTestable(), findsOneWidget);
      final rect = tester.getRect(cancel);
      expect(rect.height, greaterThanOrEqualTo(44));
      expect(rect.right, lessThanOrEqualTo(panel.right - padding.right));
      expect(rect.bottom, lessThan(panel.bottom - padding.bottom));
      await tester.tap(find.byTooltip("Close"));
      await tester.pumpAndSettle();
      await sheet;
    }
    order.session.generated.complete();
    await export;
    expect(order.session.shares, 0);
    expect(order.hasUnseenResult, isTrue);
  });

  testWidgets("PDF sharing interrupts the delivery check and never uploads", (
    tester,
  ) async {
    await _show(tester, order);
    final checking = order.session;
    await tester.tap(find.text("Share a PDF instead"));
    await tester.pumpAndSettle();
    expect(checking.closed, isTrue);
    final session = order.session;
    session.generated.complete();
    await tester.pumpAndSettle();
    expect(session.shares, 0);
    expect(order.stage, PrintStage.pdfReady);
    expect(find.text("Your PDF is ready to share."), findsOneWidget);
    expect(find.text("Done"), findsNothing);
    expect(_buttonVariant(tester, "Share PDF"), ButtonComponentVariant.primary);
    expect(find.text("Share the PDF"), findsNothing);
    expect(session.checkouts, 0);
    expect(session.destination, isNull);
    session.sharing = Completer<bool>()..complete(false);
    await tester.tap(find.text("Share PDF"));
    await tester.pumpAndSettle();
    expect(session.shares, 1);
    expect(find.textContaining("Couldn’t share the PDF"), findsOneWidget);
    session.sharing = null;
    await tester.tap(find.text("Share PDF"));
    await tester.pumpAndSettle();
    expect(session.shares, 2);
    expect(find.textContaining("Couldn’t share the PDF"), findsNothing);
    expect(session.generations, 1);
    await tester.tap(find.byTooltip("Close"));
    await tester.pumpAndSettle();
    expect(session.closed, isTrue);
    expect(order.stage, PrintStage.review);
    await tester.tap(find.text("Order"));
    await tester.pump();
    order.session.delivery.complete(true);
    await tester.pumpAndSettle();
    expect(find.text("Order your book"), findsOneWidget);
    expect(find.text("Continue to payment"), findsOneWidget);
  });

  testWidgets("Order can open payment while its sheet is over Preview", (
    tester,
  ) async {
    order.deck.reading = true;
    await _show(tester, order);
    final session = order.session;
    session.delivery.complete(true);
    await tester.pumpAndSettle();
    await tester.tap(find.text("Continue to payment"));
    session.generated.complete();
    await tester.pumpAndSettle();
    expect(order.stage, PrintStage.opened);
    expect(session.opened, hasLength(1));
    await tester.tap(find.text("Done"));
    await tester.pumpAndSettle();
    expect(order.sheetOpen, isFalse);
    expect(order.deck.reading, isTrue);
  });

  for (final failed in [false, true]) {
    testWidgets(
      "Preview keeps the ${failed ? 'failed' : 'ready'} PDF in its sheet",
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final running = order.exportPdf();
        final session = order.session;
        order.deck.reading = true;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: StringsLocalizations.localizationsDelegates,
            theme: ComponentTheme.lightTheme(),
            home: Scaffold(
              bottomNavigationBar: Builder(
                builder: (context) =>
                    OrderBar(order, () => showPrintBook(context, order)),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text("12 / 48"), findsOneWidget);
        if (failed) {
          session.generated.completeError(PrintError.storage);
        } else {
          session.generated.complete();
        }
        await running;
        await tester.pumpAndSettle();
        expect(session.shares, 0);
        expect(find.byType(PrintBook), findsNothing);
        final label = find.text(failed ? "PDF failed" : "PDF ready");
        expect(label, findsOneWidget);
        await tester.tap(label);
        await tester.pumpAndSettle();
        expect(order.deck.reading, isTrue);
        expect(find.byType(PrintBook), findsOneWidget);
        expect(find.text("Order"), findsOneWidget);
        expect(label, findsNothing);
        expect(session.shares, 0);
        if (failed) {
          expect(find.textContaining("Check the free space"), findsOneWidget);
          expect(
            _buttonVariant(tester, "Retry"),
            ButtonComponentVariant.primary,
          );
        } else {
          expect(find.text("Your PDF is ready to share."), findsOneWidget);
          await tester.tap(find.text("Share PDF"));
          await tester.pumpAndSettle();
          expect(session.shares, 1);
          expect(session.generations, 1);
        }
      },
    );
  }

  for (final (result, label) in [
    (PrintStage.pdfReady, "PDF ready"),
    (PrintStage.paymentReady, "Payment ready"),
    (PrintStage.failed, "PDF failed"),
  ]) {
    testWidgets("closing Preview keeps $label until the sheet shows it", (
      tester,
    ) async {
      await _show(tester, order);
      if (result == PrintStage.paymentReady) {
        order.session.delivery.complete(true);
        await tester.pumpAndSettle();
        await tester.tap(find.text("Continue to payment"));
      } else {
        await tester.tap(find.text("Share a PDF instead"));
      }
      await tester.pumpAndSettle();
      final session = order.session;
      await tester.tap(find.byTooltip("Close"));
      await tester.pumpAndSettle();
      order.deck.reading = true;
      if (result == PrintStage.failed) {
        session.generated.completeError(PrintError.storage);
      } else {
        session.generated.complete();
      }
      await tester.pumpAndSettle();
      expect(order.stage, result);
      expect(session.opened, isEmpty);
      expect(session.shares, 0);
      order.deck.reading = false;
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(order.stage, result);
      expect(find.byType(PrintBook), findsOneWidget);
      expect(find.text("Order"), findsOneWidget);
      expect(session.opened, isEmpty);
      expect(session.shares, 0);
      if (result == PrintStage.paymentReady) {
        await tester.tap(find.text("Open payment page"));
        await tester.pumpAndSettle();
        expect(session.opened, hasLength(1));
        expect(session.checkouts, 1);
      } else if (result == PrintStage.pdfReady) {
        await tester.tap(find.text("Share PDF"));
        await tester.pumpAndSettle();
        expect(session.shares, 1);
      } else {
        expect(find.textContaining("Check the free space"), findsOneWidget);
      }
      expect(session.generations, 1);
      await tester.tapAt(const Offset(90, 70));
      await tester.pumpAndSettle();
      expect(find.byType(PrintBook), findsNothing);
      expect(find.text("Order"), findsOneWidget);
    });
  }

  testWidgets("a closed export waits on the bar until Share PDF is tapped", (
    tester,
  ) async {
    await _show(tester, order);
    await tester.tap(find.text("Share a PDF instead"));
    await tester.pumpAndSettle();
    final export = order.session;
    await tester.tap(find.byTooltip("Close"));
    await tester.pumpAndSettle();
    expect(export.closed, isFalse);
    export.generated.complete();
    await tester.pumpAndSettle();
    expect(export.shares, 0);
    expect(order.hasUnseenResult, isTrue);
    await tester.tap(find.text("PDF ready"));
    await tester.pumpAndSettle();
    expect(export.shares, 0);
    expect(order.hasUnseenResult, isFalse);
    await tester.tap(find.text("Share PDF"));
    await tester.pumpAndSettle();
    expect(export.shares, 1);
    expect(export.generations, 1);
    await tester.tapAt(const Offset(90, 70));
    await tester.pumpAndSettle();
    expect(export.closed, isTrue);
    await tester.tap(find.text("Order"));
    await tester.pump();
    order.session.delivery.complete(true);
    await tester.pumpAndSettle();
    expect(find.text("Order your book"), findsOneWidget);
  });

  testWidgets("closing while sharing releases the PDF once sharing returns", (
    tester,
  ) async {
    await _show(tester, order);
    await tester.tap(find.text("Share a PDF instead"));
    final session = order.session;
    session.generated.complete();
    await tester.pumpAndSettle();
    session.sharing = Completer<bool>();
    await tester.tap(find.text("Share PDF"));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip("Close"));
    await tester.pumpAndSettle();
    expect(session.closed, isFalse);
    session.sharing!.complete(true);
    await tester.pumpAndSettle();
    expect(session.closed, isTrue);
    expect(order.stage, PrintStage.review);
  });

  testWidgets("choosing a destination explains why payment is disabled", (
    tester,
  ) async {
    order.country = null;
    await _show(tester, order);
    expect(find.text("Choose where to deliver your book."), findsOneWidget);
    expect(find.text("Only this book is sent for printing."), findsNothing);
  });

  for (final result in [
    PrintStage.pdfReady,
    PrintStage.opened,
    PrintStage.failed,
    PrintStage.review,
  ]) {
    testWidgets("leave prompt closes when preparation reaches ${result.name}", (
      tester,
    ) async {
      await _show(tester, order);
      if (result == PrintStage.opened) {
        order.session.delivery.complete(true);
        await tester.pumpAndSettle();
        await tester.tap(find.text("Continue to payment"));
      } else {
        await tester.tap(find.text("Share a PDF instead"));
      }
      await tester.pumpAndSettle();
      final session = order.session;
      await tester.tap(find.byTooltip("Close"));
      await tester.pumpAndSettle();
      final leave = confirmStop(tester.element(find.byType(OrderBar)), order);
      await tester.pumpAndSettle();
      expect(find.text("Stop preparing your book?"), findsOneWidget);
      if (result == PrintStage.review) {
        await tester.tap(find.text("Stop and leave"));
        await tester.pump();
        expect(session.stopped, isTrue);
      }
      if (result == PrintStage.failed) {
        session.generated.completeError(PrintError.storage);
      } else {
        session.generated.complete();
      }
      await tester.pump();
      expect(session.shares, 0);
      expect(session.opened, isEmpty);
      await tester.pumpAndSettle();
      expect(await leave, result == PrintStage.review);
      expect(find.text("Stop preparing your book?"), findsNothing);
      expect(order.stage, result);
      expect(session.shares, 0);
      expect(session.opened.length, result == PrintStage.opened ? 1 : 0);
    });
  }

  testWidgets("an expired checkout reuploads the same PDF", (tester) async {
    await _show(tester, order);
    final session = order.session..expired = true;
    session.delivery.complete(true);
    await tester.pumpAndSettle();
    await tester.tap(find.text("Continue to payment"));
    session.generated.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining("upload expired"), findsOneWidget);
    expect(order.pdfFailed, isFalse);
    expect(order.percent, 0);
    session.expired = false;
    final remaining = Completer<int>();
    session.upload.add(() => remaining.future);
    await tester.tap(find.text("Retry"));
    await tester.pumpAndSettle();
    expect(find.text("Uploading, 0%"), findsOneWidget);
    remaining.complete(100);
    await tester.pumpAndSettle();
    expect(session.generations, 1);
    expect(session.checkouts, 2);
    expect(order.stage, PrintStage.opened);
  });

  testWidgets("cancel stops preparation and releases the job before reuse", (
    tester,
  ) async {
    await _show(tester, order);
    final first = order.session;
    first.delivery.complete(true);
    await tester.pumpAndSettle();
    await tester.tap(find.text("Continue to payment"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Cancel"));
    expect(first.stopped, isTrue);
    first.generated.complete();
    await tester.pumpAndSettle();
    expect(first.closed, isTrue);
    expect(first.checkouts, 0);
    expect(first.wake, [true, false]);
    await tester.tap(find.text("Order"));
    await tester.pump();
    expect(order.session, isNot(same(first)));
    order.session.delivery.complete(true);
    await tester.pumpAndSettle();
    expect(find.text("Continue to payment"), findsOneWidget);
  });

  testWidgets("an unavailable original during generation links to its slot", (
    tester,
  ) async {
    final targets = <PrintTarget>[];
    await _show(tester, order, jump: targets.add);
    order.session.delivery.complete(true);
    await tester.pumpAndSettle();
    await tester.tap(find.text("Continue to payment"));
    order.session.generated.completeError(const MissingOriginal(7, 2));
    await tester.pumpAndSettle();
    expect(
      _buttonVariant(tester, "Go to Page 7"),
      ButtonComponentVariant.primary,
    );
    expect(_buttonVariant(tester, "Retry"), ButtonComponentVariant.secondary);
    await tester.tap(find.text("Go to Page 7"));
    await tester.pumpAndSettle();
    expect(targets, [(page: 7, slot: 2)]);
    expect(order.session.closed, isTrue);
  });
}
