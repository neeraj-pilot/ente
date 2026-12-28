import "dart:async";
import "dart:math" as math;
import "dart:ui" as ui;

import "package:audio_session/audio_session.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart" show SystemChannels;
import "package:flutter_rust_bridge/flutter_rust_bridge.dart" show Int64List;
import "package:flutter_test/flutter_test.dart";
import "package:just_audio/just_audio.dart" show AudioPlayer;
import "package:material_ui/material_ui.dart" hide Texture;
import "package:photos/models/file/file.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/src/rust/api/memories_api.dart" as rust;
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/all_pages.dart";
import "package:photos/ui/viewer/photobook/book_order.dart";
import "package:photos/ui/viewer/photobook/book_scrubber.dart";
import "package:photos/ui/viewer/photobook/book_view.dart";
import "package:photos/ui/viewer/photobook/caption.dart";
import "package:photos/ui/viewer/photobook/crop.dart";
import "package:photos/ui/viewer/photobook/deck.dart";
import "package:photos/ui/viewer/photobook/editor_controls.dart";
import "package:photos/ui/viewer/photobook/editor_sheet.dart";
import "package:photos/ui/viewer/photobook/month_pages.dart";
import "package:photos/ui/viewer/photobook/page_edit.dart";
import "package:photos/ui/viewer/photobook/page_image.dart";
import "package:photos/ui/viewer/photobook/page_layouts.dart";
import "package:photos/ui/viewer/photobook/page_renderer.dart";
import "package:photos/ui/viewer/photobook/page_sound.dart";
import "package:photos/ui/viewer/photobook/photo_move.dart";
import "package:photos/ui/viewer/photobook/photo_tray.dart";
import "package:photos/ui/viewer/photobook/print_book.dart";
import "package:photos/ui/viewer/photobook/tray_photos.dart";
import "package:photos/ui/viewer/photobook/turn.dart";
import "package:shared_preferences/shared_preferences.dart";

import "../../component_fonts.dart";

EnteFile _photo(int month, int day, {int seconds = 0, int offset = 0}) {
  final local = DateTime.utc(2024, month, day, 0, 0, seconds);
  return EnteFile()
    ..localDateTime = local.microsecondsSinceEpoch
    ..creationTime = local
        .subtract(Duration(hours: offset))
        .microsecondsSinceEpoch;
}

rust.TripBook _trip() => rust.TripBook(
  location: const rust.Coordinate(latitude: 1, longitude: 2),
  year: 2026,
  key: "trip",
  firstLocalTime: 1,
  lastLocalTime: 2,
  coverId: 11,
  yours: Int64List.fromList([11, 13]),
  withYou: Int64List.fromList([12]),
  mightBelong: Int64List.fromList([14]),
);

Document _book() {
  Json page(int count, {bool spread = false}) => {
    "layout": spread
        ? "1-full"
        : count == 1
        ? "1-moderate"
        : "pair",
    "slots": [
      for (var i = 0; i < count; i++)
        {
          "photo": i,
          "rotation": 0,
          "crop": {"zoom": 1, "x": 0, "y": 0},
        },
    ],
    "spread": spread,
    "top": "",
    "bottom": "",
    "center": "",
  };
  const frame = {"x": 10, "y": 10, "width": 80, "height": 80};
  return Document({
    "book": {
      "title": "Lisbon",
      "photos": [
        {"id": "11"},
        {"id": "12"},
      ],
      "pages": [
        page(1),
        page(1),
        page(1),
        page(0),
        page(2),
        page(1),
        page(1, spread: true),
        page(1, spread: true),
        for (var i = 8; i < 22; i++) page(0),
        page(1),
        page(0),
      ],
    },
    "faces": [0, null, for (var i = 1; i <= 22; i++) i, null, 23],
    "variants": <Json>[
      {
        "key": "1-moderate",
        "frames": [frame],
        "cover_only": false,
      },
      {
        "key": "1-padded",
        "frames": [
          {"x": 14, "y": 14, "width": 72, "height": 72},
        ],
        "cover_only": true,
      },
      {
        "key": "1-full",
        "frames": [
          {"x": 0, "y": 0, "width": 100, "height": 100},
        ],
        "cover_only": false,
      },
      {
        "key": "pair",
        "frames": [
          {...frame, "width": 38},
          {...frame, "x": 52, "width": 38},
        ],
        "cover_only": false,
      },
    ],
    "focus": 0,
    "unused": ["13", "14"],
    "safe": 3,
    "price": 99,
  });
}

Document _classic({int march = 4, int length = 24, bool april = true}) {
  final doc = _book();
  final last = 10 + march;
  if (length > 24) {
    doc.pages.insertAll(22, List.filled(length - 24, doc.pages[8]));
    doc.data["faces"] = [
      0,
      null,
      for (var i = 1; i < length - 1; i++) i,
      null,
      length - 1,
    ];
  }
  doc.book["year"] = {
    "number": 2024,
    "padding": length - 2 - last - (april ? 2 : 0),
  };
  Json month(int number, String name, int start, int count, int unused) {
    doc.pages[start]["month"] = number;
    return {
      "number": number,
      "name": name,
      "start": start,
      "total": 18,
      "unused": unused,
      "can_shrink": count > 2,
      "days": [
        [1, 3],
        for (var i = 2; i < count; i += 2) [23, 23],
      ],
    };
  }

  doc.data["months"] = [
    month(1, "January", 2, 8, 3),
    month(3, "March", 10, march, 4),
    if (april) month(4, "April", last, 2, 0),
  ];
  return doc;
}

ui.Image _bitmap(int size) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(size, size);
  picture.dispose();
  return image;
}

class _Deck extends Fake implements AlbumDeck {
  @override
  Document doc = _book();
  @override
  final pages = <int, Texture>{};
  @override
  final status = ValueNotifier(BookStatus.saved);
  final _tile = ValueNotifier<ui.Image?>(null);
  @override
  ValueNotifier<ui.Image?> tile(int page) => _tile;
  final refreshed = Completer<void>();
  @override
  Future<void> waitForFocusedPage() => refreshed.future;
  @override
  Future<ui.Image?> cropImage(Json slot) async => _bitmap(200);
  final previews = <int, Completer<ui.Image?>>{};
  @override
  Future<ui.Image?> layoutImage(int id) async {
    final pending = previews[id];
    if (pending != null) return pending.future;
    return _bitmap(20);
  }
}

class _PaperPlayer extends Fake implements AudioPlayer {
  String? loaded;
  AndroidAudioAttributes? attributes;
  int starts = 0;
  final seeks = <Duration?>[];
  bool disposed = false;

  @override
  bool get playing => starts > 0;

  @override
  Future<void> setAndroidAudioAttributes(AndroidAudioAttributes value) async {
    attributes = value;
  }

  @override
  Future<Duration?> setAsset(
    String path, {
    String? package,
    bool preload = true,
    Duration? initialPosition,
    dynamic tag,
  }) async {
    if (preload) loaded = path;
    return null;
  }

  @override
  Future<void> play() async {
    starts++;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async =>
      seeks.add(position);

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _Ringer extends Fake implements AndroidAudioManager {
  AndroidRingerMode mode = AndroidRingerMode.normal;

  @override
  Future<AndroidRingerMode> getRingerMode() async => mode;
}

class _IOSSession extends Fake implements AVAudioSession {
  var current = AVAudioSessionCategory.playback;
  final changes = <Object>[];

  @override
  Future<AVAudioSessionCategory> get category async => current;
  @override
  Future<AVAudioSessionCategoryOptions> get categoryOptions async =>
      AVAudioSessionCategoryOptions.none;
  @override
  Future<AVAudioSessionMode> get mode async => AVAudioSessionMode.defaultMode;
  @override
  Future<AVAudioSessionRouteSharingPolicy?> get routeSharingPolicy async =>
      AVAudioSessionRouteSharingPolicy.defaultPolicy;
  @override
  Future<bool> setActive(
    bool active, {
    AVAudioSessionSetActiveOptions? avOptions,
  }) async {
    changes.add(active);
    return true;
  }

  @override
  Future<void> setCategory(
    AVAudioSessionCategory? category, [
    AVAudioSessionCategoryOptions? options,
    AVAudioSessionMode? mode,
    AVAudioSessionRouteSharingPolicy? policy,
  ]) async {
    changes.add(current = category!);
  }
}

class _Settings extends Fake implements LocalSettings {
  @override
  String? get photobookCountry => "US";
}

class _Order extends BookOrder {
  _Order(_Deck deck) : super(deck, _Settings()) {
    addTearDown(dispose);
  }
  @override
  String get amount => r"US$99";

  void showStage(PrintStage value) {
    stage = value;
    notifyListeners();
  }
}

class _PaintProbe extends CustomPainter {
  _PaintProbe(Listenable animation) : super(repaint: animation);
  int paints = 0;

  @override
  void paint(Canvas canvas, Size size) {
    paints++;
    canvas.drawColor(Colors.white, BlendMode.src);
  }

  @override
  bool shouldRepaint(_PaintProbe oldDelegate) => false;
}

class _RenderQueue extends Deck {
  _RenderQueue({this.sharp = false});
  final bool sharp;
  final calls = <(int, int)>[];
  final first = Completer<ui.Image?>();
  final held = <int, Completer<ui.Image?>>{};
  @override
  Future<ui.Image?> render(int page, int size) async {
    calls.add((page, size));
    if (calls.length == 1) return first.future;
    if (held.remove(page) case final pending?) return pending.future;
    if (size != 144 && !sharp) return null;
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.white, BlendMode.src);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(size, size);
    picture.dispose();
    return image;
  }
}

Widget _app(Widget body, {bool dark = false}) => MaterialApp(
  localizationsDelegates: StringsLocalizations.localizationsDelegates,
  theme: dark ? ComponentTheme.darkTheme() : ComponentTheme.lightTheme(),
  home: Scaffold(resizeToAvoidBottomInset: false, body: body),
);

Future<void> _showEditor(
  WidgetTester tester,
  void Function(int, Json) onEdit, {
  Animation<double> progress = const AlwaysStoppedAnimation(1),
  bool dark = false,
  int initialPage = 4,
  bool editingTitle = false,
  _Deck? fixture,
  VoidCallback? onClose,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  final deck = fixture ?? _Deck();

  var page = initialPage;
  await tester.pumpWidget(
    _app(
      SafeArea(
        bottom: false,
        child: StatefulBuilder(
          builder: (context, setState) => PageEdit(
            deck: deck,
            doc: deck.doc,
            page: page,
            editingTitle: editingTitle,
            progress: progress,
            bookPosition: () =>
                (page: const Rect.fromLTWH(12, 200, 170, 170), clip: null),
            onClose: onClose ?? () {},
            onPage: (i) => setState(() => page = i),
            photos: (_) {},
            edit: (from, change) async {
              onEdit(from, change);
              if (change["op"] == "title") {
                setState(() {
                  deck.doc.book["title"] = change["title"];
                  if (deck.doc.titleField case final key?) {
                    deck.doc.pages.first[key] = change["title"];
                  }
                });
              } else if (change["op"] == "captions") {
                setState(() {
                  for (final field in ["top", "bottom", "center"]) {
                    deck.doc.pages[from][field] = change[field];
                  }
                });
              }
              return true;
            },
            history: (_) {},
            menu: () {},
          ),
        ),
      ),
      dark: dark,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pinchOut(
  WidgetTester tester,
  Offset focus, {
  int steps = 1,
}) async {
  final left = await tester.startGesture(focus - const Offset(25, 0));
  final right = await tester.startGesture(focus + const Offset(25, 0));
  for (var i = 1; i <= steps; i++) {
    final radius = Offset(25 + 75 * i / steps, 0);
    await left.moveTo(focus - radius);
    await right.moveTo(focus + radius);
  }
  await left.up();
  await right.up();
}

void main() {
  testWidgets("page sound starts on committed turns and restarts in Preview", (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = LocalSettings(prefs);
    final player = _PaperPlayer();
    final sound = PageSound.withPlayer(settings, player);
    await sound.loaded;
    expect(player.loaded, "assets/page_turn.wav");
    expect(settings.photobookPageSound, isTrue);
    final deck = _RenderQueue()..doc = _book();
    deck.first.complete(null);
    late final TurnController turn;
    turn = TurnController(
      deck,
      tester,
      (page) => turn.jump(deck.doc.spread(page)),
      (_) {},
      onTurn: sound.play,
    );
    addTearDown(() {
      turn.dispose();
      deck.dispose();
    });
    turn.ticker.muted = true;
    turn.jump(2);
    await tester.pumpWidget(
      _app(
        Column(
          children: [
            Expanded(child: OpenBook(turn)),
            BookScrubber(turn: turn),
            PageSoundSwitch(settings),
          ],
        ),
      ),
    );
    final stage = tester.getRect(find.byType(OpenBook));
    final start = stage.centerRight - const Offset(40, 0);
    final distance = turn.edge(stage.size);
    final swipe = await tester.startGesture(start);
    await swipe.moveBy(Offset(-distance, 0));
    expect(player.starts, 0);
    await swipe.up();
    expect(turn.target.value, 3);
    expect(player.starts, 1);
    expect(player.seeks, isEmpty);
    turn.jump(3);
    unawaited(turn.setPreview(true));
    await tester.pumpAndSettle();
    await tester.tapAt(stage.topRight + const Offset(-2, 2));
    expect(turn.target.value, 4);
    expect(player.seeks, [Duration.zero]);
    await tester.tap(find.byTooltip("Next pages"));
    await tester.tap(find.byTooltip("Next pages"));
    expect(turn.target.value, 6);
    expect(player.seeks, List.filled(3, Duration.zero));
    turn.jump(6);
    final short = await tester.startGesture(start);
    await short.moveBy(const Offset(-20, 0));
    await short.up();
    expect(turn.target.value, 6);
    turn.jump(6);
    final cancelled = await tester.startGesture(start);
    await cancelled.moveBy(Offset(-distance, 0));
    await cancelled.cancel();
    turn.jump(6);
    await tester.pumpAndSettle();
    final track = tester.getRect(find.byType(Slider));
    await tester.tapAt(track.centerRight - const Offset(20, 0));
    await tester.pumpAndSettle();
    expect(turn.target.value, turn.last);
    expect(player.seeks, hasLength(3));
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    turn.step(-1);
    expect(turn.position, turn.last - 1);
    dispatcher.clearAccessibilityFeaturesTestValue();
    expect(player.seeks, hasLength(3));
    final label = find.text("Page sound");
    await tester.tap(label);
    await tester.pumpAndSettle();
    expect(settings.photobookPageSound, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.tapAt(
      tester.getTopLeft(find.byType(MenuComponent)) + const Offset(4, 20),
    );
    await tester.pumpAndSettle();
    expect(settings.photobookPageSound, isTrue);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tester.tap(find.byType(ToggleSwitchComponent));
    await tester.pumpAndSettle();
    await prefs.reload();
    expect(LocalSettings(prefs).photobookPageSound, isFalse);
    turn.step(-1);
    expect(turn.ticker.isActive, isTrue);
    expect(player.starts, 1);
    expect(player.seeks, hasLength(3));
    turn.ticker.stop();
    await sound.dispose();
    expect(player.disposed, isTrue);
  });

  test("page sound checks the Android ringer for every turn", () async {
    SharedPreferences.setMockInitialValues({});
    final settings = LocalSettings(await SharedPreferences.getInstance());
    final player = _PaperPlayer();
    final ringer = _Ringer();
    final sound = PageSound.withPlayer(settings, player, android: ringer);
    addTearDown(sound.dispose);
    await sound.loaded;
    expect(player.attributes?.usage, AndroidAudioUsage.assistanceSonification);
    expect(
      player.attributes?.contentType,
      AndroidAudioContentType.sonification,
    );
    await sound.play();
    for (final mode in [AndroidRingerMode.vibrate, AndroidRingerMode.silent]) {
      ringer.mode = mode;
      await sound.play();
    }
    expect(player.starts, 1);
    expect(player.seeks, isEmpty);
    ringer.mode = AndroidRingerMode.normal;
    await sound.play();
    expect(player.seeks, [Duration.zero]);
  });

  test(
    "page sound restores music on iOS and leaves a newer session alone",
    () async {
      SharedPreferences.setMockInitialValues({});
      final settings = LocalSettings(await SharedPreferences.getInstance());
      final session = _IOSSession();
      final player = _PaperPlayer();
      final sound = PageSound.withPlayer(settings, player, ios: session);
      await sound.loaded;
      expect(session.current, AVAudioSessionCategory.ambient);
      await sound.play();
      await sound.dispose();
      expect(session.changes, [
        AVAudioSessionCategory.ambient,
        false,
        AVAudioSessionCategory.playback,
      ]);
      expect(player.starts, 1);
      session.changes.clear();
      final otherPlayer = _PaperPlayer();
      final next = PageSound.withPlayer(settings, otherPlayer, ios: session);
      await next.loaded;
      session.current = AVAudioSessionCategory.playAndRecord;
      await next.play();
      expect(otherPlayer.starts, 0);
      await next.dispose();
      expect(session.changes, [AVAudioSessionCategory.ambient]);
    },
  );

  test("pinching holds the focal point and clamps each axis independently", () {
    const view = Size(400, 500);
    const page = Size(400, 200);
    const focus = Offset(60, 0);
    final zoom = const BookZoom().move(view, page, focus, focus, 2);
    expect(zoom.scale, 2);
    expect(focus * zoom.scale + zoom.offset, focus);
    final panned = zoom.move(
      view,
      page,
      Offset.zero,
      const Offset(500, -500),
      1,
    );
    expect(panned.offset, const Offset(200, 0));
    final full = panned.move(
      view,
      page,
      Offset.zero,
      const Offset(-2000, 2000),
      5,
    );
    expect(full.scale, 4);
    expect(full.offset, const Offset(-600, 150));
    final rest = full.move(view, page, focus, focus, .1);
    expect(rest.scale, 1);
    expect(rest.offset, Offset.zero);
  });

  testWidgets(
    "Preview pinch cancels a turn, pans, hits the zoomed page and resets",
    (tester) async {
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(1200, 1200);
      addTearDown(tester.view.reset);
      final deck = _RenderQueue(sharp: true)..doc = _book();
      final opened = <int>[], selected = <int>[];
      final turn = TurnController(deck, tester, selected.add, opened.add);
      addTearDown(() {
        turn.dispose();
        deck.dispose();
      });
      turn.jump(2);
      deck.first.complete(_bitmap(600));
      await tester.pumpWidget(_app(OpenBook(turn)));
      unawaited(turn.setPreview(true));
      await tester.pumpAndSettle();
      final first = await tester.startGesture(const Offset(190, 200));
      await first.moveTo(const Offset(150, 200));
      expect(turn.ticker.isActive, isTrue);
      final second = await tester.startGesture(const Offset(250, 200));
      expect(turn.ticker.isActive, isFalse);
      await first.moveTo(const Offset(50, 200));
      expect(deck.calls, isNot(contains((2, 2160))));
      expect(deck.pages[2]!.image.width, 1440);
      await second.moveTo(const Offset(350, 200));
      expect(turn.position, 2);
      expect(turn.magnification.scale, closeTo(3, .001));
      expect(deck.calls, containsAll([(2, 2160), (3, 2160)]));
      await first.up();
      await second.moveBy(const Offset(-160, 0));
      await second.up();
      await tester.pumpAndSettle();
      expect(turn.position, 2);
      expect(opened, isEmpty);
      expect(selected, isEmpty);
      await tester.dragFrom(const Offset(300, 200), const Offset(-150, 0));
      await tester.pumpAndSettle();
      expect(turn.position, 2);
      expect(selected, isEmpty);
      expect(
        turn
            .pageRect(3, const Size.square(400))
            .contains(const Offset(90, 200)),
        isTrue,
      );
      await tester.tapAt(const Offset(90, 200));
      expect(opened, [3]);
      tester.view.physicalSize = const Size(1500, 900);
      await tester.pump();
      expect(turn.magnification.scale, 1);
      expect(turn.magnification.offset, Offset.zero);
      turn.jump(3);
      await tester.pumpAndSettle();
      for (final i in [2, 3]) {
        expect(deck.pages[i]!.image.width, 1440);
      }
      turn.jump(4);
      for (final i in [2, 3]) {
        expect(deck.pages[i]!.image.width, 144);
      }
    },
  );

  testWidgets(
    "leaving Preview paints sharp pages until each replacement is ready",
    (tester) async {
      final deck = _RenderQueue(sharp: true)..doc = _book();
      final turn = TurnController(deck, tester, (_) {}, (_) {})..jump(2);
      addTearDown(() {
        turn.dispose();
        deck.dispose();
      });
      deck.first.complete(_bitmap(600));
      await tester.pumpWidget(_app(OpenBook(turn)));
      unawaited(turn.setPreview(true));
      await tester.pumpAndSettle();
      expect(deck.calls, containsAll([(2, 144), (3, 144)]));
      final book = find.descendant(
        of: find.byType(OpenBook),
        matching: find.byType(CustomPaint),
      );
      void checkPaint(List<int> widths) {
        final canvas = TestRecordingCanvas();
        tester
            .widget<CustomPaint>(book)
            .painter!
            .paint(canvas, tester.getSize(book));
        expect([
          for (final call in canvas.invocations)
            if (call.invocation.memberName == #drawImageRect)
              (call.invocation.positionalArguments.first as ui.Image).width,
        ], widths);
      }

      checkPaint([1440, 1440]);
      final left = deck.held[2] = Completer<ui.Image?>();
      final right = deck.held[3] = Completer<ui.Image?>();
      unawaited(turn.setPreview(false));
      await tester.pumpAndSettle();
      expect(deck.reading, isFalse);
      checkPaint([1440, 1440]);
      left.complete(_bitmap(600));
      await tester.pump();
      checkPaint([600, 1440]);
      right.complete(_bitmap(600));
      await tester.pump();
      checkPaint([600, 600]);
      turn.jump(0);
      unawaited(turn.setPreview(true));
      await tester.pumpAndSettle();
      checkPaint([1440]);
      final cover = deck.pages[0]!.image;
      final pendingCover = deck.held[0] = Completer<ui.Image?>();
      unawaited(turn.setPreview(false));
      await tester.pumpAndSettle();
      unawaited(turn.setPreview(true));
      pendingCover.complete(_bitmap(768));
      await tester.pumpAndSettle();
      expect(deck.pages[0]!.image, same(cover));
      unawaited(turn.setPreview(false));
      await tester.pumpAndSettle();
      checkPaint([768]);
    },
  );

  testWidgets("the turn after a 4x pinch keeps both outgoing images sharp", (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(800, 800);
    addTearDown(tester.view.reset);
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    final deck = _RenderQueue(sharp: true)..doc = _book();
    final turn = TurnController(deck, tester, (_) {}, (_) {})..jump(2);
    addTearDown(() {
      turn.dispose();
      deck.dispose();
    });
    deck.first.complete(_bitmap(600));
    await tester.pumpWidget(_app(OpenBook(turn)));
    await turn.setPreview(true);
    await tester.pumpAndSettle();
    for (final spread in [2, 3, 4, 3]) {
      final pages = deck.doc.visible(spread).toList();
      final outgoing = pages.map((i) => deck.tile(i).value!).toList();
      expect(outgoing.map((image) => image.width), [1440, 1440]);
      await _pinchOut(tester, const Offset(200, 200));
      await tester.pumpAndSettle();
      expect(turn.magnification.scale, 4);
      expect(pages.map((i) => deck.tile(i).value!.width), [2160, 2160]);
      turn.step(spread == 4 ? -1 : 1);
      expect(turn.magnification.scale, 1);
      expect(deck.center, isNot(spread));
      expect(pages.map((i) => deck.tile(i).value), outgoing);
      expect(pages.map((i) => deck.pages[i]!.image), outgoing);
      await tester.pumpAndSettle();
      expect(pages.map((i) => deck.pages[i]!.image), outgoing);
    }
  });

  testWidgets(
    "a small pinch settles in 150 ms or immediately with reduced motion",
    (tester) async {
      final deck = _RenderQueue()..doc = _book();
      final turn = TurnController(
        deck,
        tester,
        (_) => fail("turned"),
        (_) => fail("tapped"),
      );
      addTearDown(() {
        turn.dispose();
        deck.dispose();
        deck.first.complete(null);
      });
      await tester.pumpWidget(_app(OpenBook(turn)));
      unawaited(turn.setPreview(true));
      await tester.pumpAndSettle();
      final dispatcher = tester.binding.platformDispatcher;
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      for (final reduced in [false, true]) {
        dispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(
          disableAnimations: reduced,
        );
        final first = await tester.startGesture(const Offset(100, 100));
        final second = await tester.startGesture(const Offset(200, 100));
        await second.moveBy(const Offset(8, 0));
        expect(turn.magnification.scale, 1.08);
        await second.up();
        await first.up();
        if (!reduced) {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 75));
          expect(turn.magnification.scale, inExclusiveRange(1, 1.08));
          await tester.pump(const Duration(milliseconds: 75));
        }
        expect(turn.magnification.scale, 1);
        expect(turn.magnification.offset, Offset.zero);
      }
    },
  );

  testWidgets(
    "a tap opens the page and each back path returns only to Preview",
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final header = _Deck();
      final order = _Order(header);
      final deck = _RenderQueue()..doc = header.doc;
      final progress = AnimationController(vsync: tester);
      addTearDown(progress.dispose);
      var editing = false;
      var page = 2;
      late StateSetter update;
      late final TurnController turn;
      turn = TurnController(
        deck,
        tester,
        (next) {
          update(() => page = next);
          turn.jump(deck.doc.spread(page));
        },
        (i) => update(() {
          page = i;
          editing = true;
        }),
      );
      addTearDown(() {
        turn.dispose();
        deck.dispose();
      });
      turn.jump(2);
      deck.first.complete(null);
      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return Stack(
                fit: StackFit.expand,
                children: [
                  BookView(
                    order: order,
                    onOrder: () {},
                    onTitle: () {},
                    onHistory: null,
                    turn: turn,
                    page: page,
                    editing: editing,
                    onLeave: () {},
                    photos: () {},
                    more: () {},
                    edit: (_, _) async => false,
                  ),
                  if (editing)
                    PageEdit(
                      deck: header,
                      doc: header.doc,
                      page: page,
                      progress: progress,
                      bookPosition: () => turn.pagePosition(page),
                      onClose: () => update(() => editing = false),
                      onPage: (_) {},
                      edit: (_, _) async => false,
                      photos: (_) {},
                      history: null,
                      menu: () {},
                    ),
                ],
              );
            },
          ),
        ),
      );
      await tester.tap(find.text("Preview"));
      await tester.pumpAndSettle();
      expect(
        find.text("Pinch to zoom. Tap a page to change it."),
        findsOneWidget,
      );
      final bounds = tester.getRect(find.byKey(turn.stageKey));
      for (final i in [2, 3]) {
        if (i == 3) {
          final a = await tester.startGesture(
            bounds.center - const Offset(40, 0),
          );
          final b = await tester.startGesture(
            bounds.center + const Offset(40, 0),
          );
          await b.moveBy(const Offset(160, 0));
          await a.up();
          await b.up();
          await tester.pumpAndSettle();
          expect(turn.magnification.scale, 3);
        }
        Rect pageBounds() =>
            turn.pageRect(i, bounds.size).shift(bounds.topLeft);
        final source = pageBounds();
        await tester.tapAt(source.intersect(bounds).center);
        await tester.pump();
        final moving = find.descendant(
          of: find.byType(PageEdit),
          matching: find.byType(PageImage),
        );
        progress.value = .00001;
        await tester.pump();
        expect(
          tester.getRect(moving),
          rectMoreOrLessEquals(source, epsilon: .01),
        );
        progress.value = 1;
        turn.resetZoom();
        await tester.pumpAndSettle();
        expect(find.byType(PageEdit), findsOneWidget);
        expect(page, i);
        if (i == 2) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(find.byTooltip("Back"));
        }
        await tester.pumpAndSettle();
        progress.value = 0;
        expect(find.byType(PageEdit), findsNothing);
        expect(turn.preview.isCompleted, isTrue);
        expect(turn.position, 2);
      }
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      await tester.tapAt(bounds.topRight + const Offset(-20, 20));
      await tester.pumpAndSettle();
      expect(turn.position, 3);
      expect(editing, isFalse);
    },
  );

  testWidgets("Replace keeps the frame selected and Remove clears it", (
    tester,
  ) async {
    final deck = _Deck();
    var doc = deck.doc;
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, update) => PageEdit(
            deck: deck,
            doc: doc,
            page: 4,
            progress: const AlwaysStoppedAnimation(1),
            bookPosition: () => (page: Rect.zero, clip: null),
            onClose: () {},
            onPage: (_) {},
            history: null,
            menu: () {},
            photos: (slot) async {
              final change = await showEditorSheet<Json>(
                context: context,
                builder: (context) => EditorSheet(
                  title: context.strings.photobookChooseReplacement,
                  listHeight: .72,
                  content: PhotoTray(
                    doc: doc,
                    trip: null,
                    files: {
                      11: _photo(3, 2),
                      13: _photo(3, 2, seconds: 4),
                      14: _photo(3, 3),
                    },
                    page: 4,
                    replace: slot,
                    thumbnail: (id) => Text("Photo $id"),
                    onPage: (_) => fail("Unexpected navigation"),
                    onEdit: (value) => Navigator.pop(context, value),
                  ),
                ),
              );
              expect(change, {"op": "replace", "slot": 0, "photo": "13"});
              update(() {
                doc = _book();
                doc.photos.add(<String, String>{"id": "13"});
                doc.slots(4).first["photo"] = 2;
              });
            },
            edit: (_, change) async {
              expect(change, {"op": "remove", "slot": 0});
              update(() => doc = _book()..pages[4] = _book().pages[2]);
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byType(PageTargets));
    await tester.tapAt(rect.centerLeft + Offset(rect.width * .25, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Replace"));
    await tester.pumpAndSettle();
    expect(find.text("Change this photo"), findsOneWidget);
    expect(find.text("The rest of that day"), findsNothing);
    await tester.tap(
      find.descendant(
        of: find.byType(ListView),
        matching: find.text("Photo 13"),
      ),
    );
    await tester.pumpAndSettle();
    expect(doc.ids(4).first, 13);
    expect(find.text("Crop"), findsOneWidget);
    expect(tester.widget<PageTargets>(find.byType(PageTargets)).selected, 0);
    await tester.tap(find.text("Remove"));
    await tester.pumpAndSettle();
    expect(find.text("Crop"), findsNothing);
    expect(
      tester.widget<PageTargets>(find.byType(PageTargets)).selected,
      isNull,
    );
  });

  test(
    "zoom images belong only to the current spread and expire on insert",
    () async {
      Document book() {
        final doc = _book()..data["focus"] = 2;
        doc.pages[3]["center"] = "three";
        doc.pages[5]["top"] = "five";
        return doc;
      }

      final deck = _RenderQueue(sharp: true)..accept(book());
      addTearDown(deck.dispose);
      deck.first.complete(_bitmap(600));
      deck.reading = true;
      deck.highResolution = true;
      await pumpEventQueue();
      int large() =>
          deck.pages.values.where((p) => p.image.width == 2160).length;
      expect(large(), 2);
      deck.focus(3);
      expect(large(), 0);
      deck.highResolution = true;
      await pumpEventQueue();
      expect(large(), 2);
      final inserted = book()..data["focus"] = 4;
      inserted.pages.insertAll(4, [_book().pages[3], _book().pages[3]]);
      inserted.faces.insertAll(inserted.faces.length - 2, [23, 24]);
      inserted.faces.last = 25;
      deck.accept(inserted);
      expect(large(), 0);
      await pumpEventQueue();
      deck.highResolution = true;
      await pumpEventQueue();
      expect(deck.pages[4]!.image.width, 2160);
      expect(deck.pages[5]!.image.width, 2160);
      expect(large(), 2);
    },
  );

  test(
    "page edits retain their preview and reordered pages reuse the right image",
    () async {
      Document book() => _book()
        ..data["focus"] = 2
        ..pages[2]["top"] = "two";
      final deck = _RenderQueue(sharp: true)..accept(book());
      addTearDown(deck.dispose);
      deck.first.complete(_bitmap(600));
      await pumpEventQueue();
      final two = deck.tile(2).value!.clone();
      final four = deck.tile(4).value!.clone();
      addTearDown(two.dispose);
      addTearDown(four.dispose);
      final reordered = book();
      final page = reordered.pages[2];
      reordered.pages[2] = reordered.pages[4];
      reordered.pages[4] = page;
      final count = deck.calls.length;
      deck.accept(reordered);
      expect(deck.tile(2).value!.isCloneOf(four), isTrue);
      expect(deck.tile(4).value!.isCloneOf(two), isTrue);
      expect(deck.calls, hasLength(count));
      deck.enlarge(2);
      final changed = book();
      changed.slots(2).single["photo"] = 1;
      deck.accept(changed);
      expect(deck.tile(2).value!.isCloneOf(four), isTrue);
      await deck.waitForFocusedPage();
      expect(deck.tile(2).value!.isCloneOf(four), isFalse);
    },
  );

  test(
    "a 100-page book warms nearest first and reuses untouched thumbnails",
    () async {
      Document book() {
        final doc = _book();
        doc.pages.insertAll(23, [
          for (var i = 0; i < 76; i++) {...doc.pages[3], "center": "extra $i"},
        ]);
        doc.faces
          ..clear()
          ..addAll([0, null, for (var i = 1; i <= 98; i++) i, null, 99]);
        doc.data["focus"] = 40;
        return doc;
      }

      final doc = book();
      final deck = _RenderQueue(sharp: true)..accept(doc);
      addTearDown(deck.dispose);
      expect(deck.calls, [(40, 600)]);
      deck.first.complete(_bitmap(600));
      await pumpEventQueue();
      expect(deck.calls.take(2), [(40, 600), (41, 600)]);
      Iterable<int> thumbnails() =>
          deck.calls.where((call) => call.$2 == 144).map((call) => call.$1);
      expect(thumbnails(), doc.near(doc.spread(40)));
      expect(thumbnails(), hasLength(100));
      final far = deck.tile(95).value;
      expect(far!.width, 144);
      deck.focus(1);
      await pumpEventQueue();
      expect(deck.tile(40).value!.width, 144);
      expect(deck.tile(95).value, same(far));
      final changed = book()..pages[48]["center"] = "New caption";
      deck.accept(changed);
      await pumpEventQueue();
      expect(thumbnails().skip(100), [48]);
      expect(deck.tile(95).value, same(far));
    },
  );

  test("an unrelated edit keeps the render already in flight", () async {
    final deck = _RenderQueue(sharp: true)..accept(_book());
    addTearDown(deck.dispose);
    final cover = _bitmap(768);
    deck.accept(_book()..pages[4]["top"] = "New caption");
    deck.first.complete(cover);
    await pumpEventQueue();
    expect(deck.pages[0]!.image, same(cover));
    expect(deck.calls.where((call) => call == (0, 768)), hasLength(1));
  });

  test(
    "scrubbing across uncached spreads preserves the resting cover until release",
    () async {
      final deck = _RenderQueue(sharp: true)..accept(_book());
      addTearDown(deck.dispose);
      final cover = _bitmap(768);
      deck.preview(7);
      deck.first.complete(cover);
      await pumpEventQueue();
      expect(deck.calls.take(3), [(0, 768), (12, 144), (13, 144)]);
      for (final spread in [7, 12, 3, 9]) {
        deck.preview(spread);
        await pumpEventQueue();
        expect(deck.center, 0);
        expect(deck.pages[0]!.image, same(cover));
        expect(deck.tile(0).value, same(cover));
        expect(cover.debugDisposed, isFalse);
      }
      deck.preview(9, () => deck.focus(9));
      expect(deck.center, 9);
      expect(deck.pages[16]!.image.width, 144);
      await pumpEventQueue();
      expect(deck.pages[16]!.image.width, 600);
    },
  );

  test("a spread needs one photo and an empty facing interior page", () {
    final doc = _book();
    expect(
      [
        for (var i = 0; i < doc.pages.length; i++)
          if (doc.canSpread(i)) i,
      ],
      [2, 6, 7],
    );
    doc.pages[3]["center"] = "Summer";
    expect(doc.canSpread(2), isFalse);
    expect(doc.captionFields(3), ["center"]);
    expect(doc.captionFields(4), ["top", "bottom"]);
    expect(doc.captionFields(7), isEmpty);
  });

  test("layout strip respects count, cover-only layouts and spreads", () {
    final doc = _book();
    Iterable<Object?> keys(int index) =>
        doc.layoutsFor(index).map((v) => v["key"]);
    expect(keys(0), ["1-moderate", "1-padded", "1-full"]);
    expect(keys(1), ["1-moderate", "1-full"]);
    expect(keys(3), isEmpty);
    expect(keys(4), ["pair"]);
    expect(keys(6), isEmpty);
  });

  test("focus renders next, without starting a second render", () async {
    final deck = _RenderQueue()..accept(_book());
    addTearDown(deck.dispose);
    deck.enlarge(4);
    deck.focus(3);
    expect(deck.calls, [(0, 768)]);
    deck.first.complete(null);
    await pumpEventQueue();
    expect(deck.calls.take(3), [(0, 768), (4, 1440), (5, 600)]);
  });

  test(
    "a far jump waits for both previews and keeps them during the upgrade",
    () async {
      final deck = _RenderQueue()..accept(_book());
      addTearDown(deck.dispose);
      final arrivals = <int>[];
      deck.preview(5);
      deck.preview(8, () {
        arrivals.addAll(
          deck.doc.visible(8).map((i) => deck.pages[i]!.image.width),
        );
        deck.focus(8);
      });
      expect(arrivals, isEmpty);
      deck.first.complete(null);
      await pumpEventQueue();
      expect(arrivals, [144, 144]);
      expect(deck.calls.take(5), [
        (0, 768),
        (14, 144),
        (15, 144),
        (14, 600),
        (15, 600),
      ]);
      expect(deck.pages[14]!.image.width, 144);
    },
  );

  testWidgets("Title prepares both jumps and returns to the original spread", (
    tester,
  ) async {
    final deck = _RenderQueue()..doc = _book();
    final swaps = <(int, double, bool)>[];
    late final TurnController turn;
    turn = TurnController(deck, tester, (page) {
      final spread = deck.doc.spread(page);
      swaps.add((
        page,
        turn.bookOpacity.value,
        deck.doc.visible(spread).every(deck.pages.containsKey),
      ));
      turn.jump(spread);
    }, (_) {});
    addTearDown(() {
      turn.dispose();
      deck.dispose();
    });
    const original = 14;
    turn.jump(deck.doc.spread(original));
    turn.step(1);
    final opening = turn.openTitle(original);
    expect(turn.ticker.isActive, isFalse);
    await tester.pump();
    expect(swaps, isEmpty);
    expect(turn.bookOpacity.value, 1);
    deck.first.complete(null);
    await tester.pumpAndSettle();
    await opening;
    expect(swaps, [(0, 0.0, true)]);
    expect(turn.position, 0);
    expect(turn.bookOpacity.value, 1);
    final closing = turn.closeTitle();
    await tester.pumpAndSettle();
    await closing;
    expect(swaps, [(0, 0.0, true), (original, 0.0, true)]);
    expect(turn.position, deck.doc.spread(original));
    expect(turn.bookOpacity.value, 1);
    expect(deck.calls, containsAllInOrder([(0, 144), (14, 144), (15, 144)]));
  });

  testWidgets(
    "turning to the final interior selects its left page, tapping opens it",
    (tester) async {
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      final deck = _RenderQueue()..doc = _book();
      final selected = <int>[], opened = <int>[];
      final turn = TurnController(deck, tester, selected.add, opened.add);
      addTearDown(() {
        turn.dispose();
        deck.dispose();
        deck.first.complete(null);
      });
      turn.jump(turn.last);
      turn.step(-1);
      expect(selected, [22]);
      expect(opened, isEmpty);
      await tester.pumpWidget(_app(OpenBook(turn)));
      final book = find.byType(OpenBook);
      Future<void> tap(int page) => tester.tapAt(
        tester.getTopLeft(book) +
            turn.pageRect(page, tester.getSize(book)).center,
      );
      await tap(22);
      turn.jump(2);
      await tap(2);
      await tap(3);
      turn.jump(0);
      await tap(0);
      turn.jump(turn.last);
      await tap(23);
      expect(opened, [22, 2, 3, 0, 23]);
      expect(selected, [22]);
    },
  );

  group("Book controls", () {
    late _Deck header;
    late _Order order;
    late TurnController turn;
    var orders = 0, titles = 0;

    Future<void> show(
      WidgetTester tester,
      Size size, {
      Document? book,
      int page = 2,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      header = _Deck();
      if (book != null) header.doc = book;
      order = _Order(header);
      final deck = _RenderQueue()..doc = header.doc;
      turn = TurnController(deck, tester, (_) {}, (_) {})
        ..jump(header.doc.spread(page));
      addTearDown(() {
        turn.dispose();
        deck.dispose();
      });
      deck.first.complete(null);
      await tester.pumpWidget(
        _app(
          SafeArea(
            bottom: false,
            child: BookView(
              order: order,
              onOrder: () => orders++,
              onTitle: () => titles++,
              onHistory: (_) async => true,
              turn: turn,
              page: page,
              photos: () {},
              more: () {},
              onLeave: () {},
              edit: (_, _) async => false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    setUpAll(
      () =>
          loadComponentFont("Inter", ["Regular", "Medium", "SemiBold", "Bold"]),
    );

    for (final title in ["Lisbon", "2024"]) {
      testWidgets(
        "$title without Classic keeps the plain slider and flat list",
        (tester) async {
          final doc = _book()..book["title"] = title;
          await show(tester, const Size(390, 844), book: doc);
          expect(find.text("Pages 2 and 3"), findsOneWidget);
          final slider = tester.widget<SliderTheme>(
            find
                .ancestor(
                  of: find.byType(Slider),
                  matching: find.byType(SliderTheme),
                )
                .first,
          );
          expect(
            slider.data.trackShape.runtimeType,
            RoundedRectSliderTrackShape,
          );
          await tester.tap(find.text("All pages"));
          await tester.pumpAndSettle();
          expect(find.byType(MonthPages), findsNothing);
          expect(find.text("24 of 100 pages"), findsNothing);
          expect(find.byType(ReorderableListView), findsOneWidget);
        },
      );
    }

    testWidgets(
      "Classic year hint uses unique placements and yields to Preview",
      (tester) async {
        final doc = _classic();
        doc.unused.addAll(List.generate(2300, (i) => 15 + i));
        await show(tester, const Size(390, 844), book: doc, page: 0);
        final hint = find.text(
          "2 of your 2,304 photos are in the book. The rest are in Photos, month by month.",
        );
        expect(hint, findsOneWidget);
        expect(
          tester.getTopLeft(hint).dy,
          greaterThan(tester.getBottomLeft(find.byType(BookScrubber)).dy),
        );
        tester.view.physicalSize = const Size(832, 384);
        await tester.pumpAndSettle();
        expect(hint, findsOneWidget);
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpAndSettle();
        await tester.tap(find.text("Preview"));
        await tester.pumpAndSettle();
        expect(hint, findsNothing);
        expect(find.textContaining("Pinch to zoom"), findsOneWidget);
      },
    );

    testWidgets("Classic opens the current month from the working screen", (
      tester,
    ) async {
      await show(tester, const Size(390, 844), book: _classic());
      expect(find.text("January · Pages 2 and 3"), findsOneWidget);
      expect(find.textContaining("Swipe to turn"), findsOneWidget);
      await tester.tap(find.text("All pages"));
      await tester.pumpAndSettle();
      expect(find.byType(MonthPages), findsOneWidget);
      expect(find.text("January").hitTestable(), findsOneWidget);
      expect(find.text("Pages 2 and 3").hitTestable(), findsOneWidget);
      await tester.tap(find.text("March"));
      await tester.pumpAndSettle();
      expect(find.text("Pages 2 and 3"), findsNothing);
      expect(find.text("Pages 10 and 11").hitTestable(), findsOneWidget);
    });

    testWidgets("Photos badge caps only counts above 99", (tester) async {
      await show(tester, const Size(832, 384));
      for (final count in [99, 100, 321]) {
        header.doc.unused
          ..clear()
          ..addAll(List.generate(count, (i) => i));
        order.showStage(PrintStage.review);
        await tester.pump();
        final text = find.text(count == 99 ? "99" : "99+");
        final icon = find.ancestor(of: text, matching: find.byType(Badge));
        final badge = find
            .ancestor(of: text, matching: find.byType(Container))
            .first;
        expect(text, findsOneWidget);
        expect(tester.getRect(badge).overlaps(tester.getRect(icon)), isFalse);
        expect(header.doc.unused, hasLength(count));
      }
    });

    testWidgets("a pinch recovers its focal point once the short axis fits", (
      tester,
    ) async {
      await show(tester, const Size(411, 923));
      await tester.tap(find.text("Preview"));
      await tester.pumpAndSettle();
      const point = Offset(46, 57);
      final focus = tester.getCenter(find.byType(OpenBook)) + point;
      await _pinchOut(tester, focus);
      final single = turn.magnification;
      turn.resetZoom();
      await _pinchOut(tester, focus, steps: 50);
      final zoom = turn.magnification;
      expect(zoom.scale, closeTo(4, .001));
      expect(zoom.scale, closeTo(single.scale, .001));
      expect(zoom.offset, offsetMoreOrLessEquals(single.offset));
      expect(point * zoom.scale + zoom.offset, offsetMoreOrLessEquals(point));
    });

    testWidgets("Next waits for the 150 ms zoom settle before turning", (
      tester,
    ) async {
      await show(tester, const Size(390, 844));
      await tester.tap(find.text("Preview"));
      await tester.pumpAndSettle();
      await _pinchOut(tester, tester.getCenter(find.byType(OpenBook)));
      await tester.tap(find.byTooltip("Next pages"));
      await tester.pump();
      expect(turn.magnification.scale, 4);
      await tester.pump(const Duration(milliseconds: 75));
      expect(turn.magnification.scale, inExclusiveRange(1, 4));
      expect(turn.target.value, 2);
      await tester.pump(const Duration(milliseconds: 75));
      expect(turn.magnification.scale, 1);
      expect(turn.position, 2);
      expect(turn.target.value, 3);
      expect(turn.ticker.isActive, isTrue);
      turn.jump(3);
    });

    testWidgets("Back and Close settle zoom before leaving Preview", (
      tester,
    ) async {
      await show(tester, const Size(390, 844));
      for (final system in [true, false]) {
        await tester.tap(find.text("Preview"));
        await tester.pumpAndSettle();
        await _pinchOut(tester, tester.getCenter(find.byType(OpenBook)));
        expect(turn.magnification.scale, 4);
        Future<void> back() async {
          if (system) {
            await tester.binding.handlePopRoute();
          } else {
            await tester.tap(find.byTooltip("Close"));
          }
          await tester.pumpAndSettle();
        }

        await back();
        expect(turn.magnification.scale, 1);
        expect(turn.preview.isCompleted, isTrue);
        expect(turn.position, 2);
        await back();
        expect(turn.preview.isDismissed, isTrue);
      }
    });

    testWidgets("portrait reserves Order for Preview and unfinished jobs", (
      tester,
    ) async {
      await show(tester, const Size(390, 844));
      final preview = find.text("Preview");
      final price = find.text(r"US$99, delivery included");
      final bar = find.byType(OrderBar);
      expect(price, findsNothing);
      expect(find.text("Order"), findsNothing);
      expect(bar, findsNothing);
      expect(find.byType(EditorTool), findsNWidgets(3));
      final button = find.byType(ButtonComponent);
      expect(
        tester.widget<ButtonComponent>(button).variant,
        ButtonComponentVariant.primary,
      );
      final pill = tester.getRect(find.byType(EditorBar));
      expect(tester.getRect(button).height, pill.height);
      expect(tester.getRect(button).left, greaterThan(pill.right));
      await tester.tap(preview);
      await tester.pumpAndSettle();
      expect(
        tester.getBottomLeft(find.textContaining("Pinch to zoom")).dy,
        lessThanOrEqualTo(tester.getTopLeft(bar).dy),
      );
      expect(price, findsOneWidget);
      expect(find.byType(EditorTool), findsNothing);
      await tester.tap(find.text("Order"));
      expect(orders, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      order.showStage(PrintStage.preparing);
      await tester.pumpAndSettle();
      expect(
        tester.getBottomLeft(find.byType(EditorBar).first).dy,
        lessThan(tester.getTopLeft(bar).dy),
      );
      expect(find.text("1 / 24"), findsOneWidget);
      await tester.tap(preview);
      await tester.pumpAndSettle();
      expect(turn.preview.isCompleted, isTrue);
      expect(bar, findsOneWidget);
      order.showStage(PrintStage.pdfReady);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text("PDF ready"), findsOneWidget);
      expect(price, findsOneWidget);
      order.reset();
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      expect(price, findsNothing);
    });

    testWidgets("short landscape leaves 44 dp for each tool above the job", (
      tester,
    ) async {
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
      await show(tester, const Size(640, 320));
      order.showStage(PrintStage.preparing);
      await tester.pumpAndSettle();
      final tools = find.byType(EditorTool);
      for (var i = 0; i < 3; i++) {
        expect(tester.getSize(tools.at(i)).height, greaterThanOrEqualTo(44));
      }
      expect(
        tester.getBottomLeft(tools.last).dy,
        lessThan(tester.getTopLeft(find.byType(OrderBar)).dy),
      );
    });

    testWidgets(
      "landscape rails fit the safe area and rotation keeps Preview",
      (tester) async {
        const size = Size(832, 384);
        const safe = Rect.fromLTRB(24, 24, 784, 384);
        tester.view.padding = const FakeViewPadding(
          left: 24,
          top: 24,
          right: 48,
        );
        await show(tester, size);
        Rect bounds(Finder finder) => tester.getRect(finder);
        final stage = find.byKey(turn.stageKey);
        final scrubber = find.byType(BookScrubber);
        final title = find.byType(EditorTitle);
        final bar = find.byType(OrderBar);
        final button = find.byType(ButtonComponent);
        final tools = find.byType(EditorBar);
        final close = find.byTooltip("Close");
        final arrows = [
          find.byTooltip("Previous pages"),
          find.byTooltip("Next pages"),
        ];
        final slider = find.byType(Slider);
        final history = [find.byTooltip("Undo"), find.byTooltip("Redo")];

        void check({required bool preview, bool job = false}) {
          final page = turn.pagePosition(2).page;
          expect(page.height, greaterThanOrEqualTo(preview ? 250 : 220));
          expect(bounds(arrows.first).center.dy, bounds(slider).center.dy);
          final parts = [
            stage,
            scrubber,
            close,
            if (!preview) ...[title, tools, ...history],
            if (preview || job) bar else button,
          ];
          for (final (i, part) in parts.indexed) {
            final rect = bounds(part);
            expect(rect.intersect(safe), rect, reason: part.toString());
            for (final other in parts.skip(i + 1)) {
              expect(
                rect.overlaps(bounds(other)),
                isFalse,
                reason: "$part overlaps $other",
              );
            }
          }
          for (final target in [
            close,
            button,
            slider,
            ...arrows,
            if (!preview) ...[
              ...history,
              title,
              ...List.generate(3, (i) => find.byType(EditorTool).at(i)),
            ],
          ]) {
            expect(
              bounds(target).shortestSide,
              greaterThanOrEqualTo(44),
              reason: target.toString(),
            );
            expect(bounds(target).intersect(safe), bounds(target));
          }
          expect(find.textContaining("Swipe to turn"), findsNothing);
          expect(find.textContaining("Pinch to zoom"), findsNothing);
        }

        check(preview: false);
        expect(bar, findsNothing);
        expect(find.text("Lisbon · Saved", findRichText: true), findsOneWidget);
        await tester.tap(title);
        expect(titles, 1);
        header.doc.book["title"] = "Lisbon " * 80;
        header.status.value = BookStatus.saveFailed;
        await tester.pumpAndSettle();
        final line = tester.widget<Text>(
          find.descendant(of: title, matching: find.byType(Text)),
        );
        expect(line.textSpan!.toPlainText(), startsWith(header.doc.title));
        expect(line.maxLines, 1);
        expect(line.overflow, TextOverflow.ellipsis);
        await tester.tap(find.text("Preview"));
        await tester.pumpAndSettle();
        check(preview: true);
        expect(title, findsNothing);
        expect(find.text(r"US$99"), findsOneWidget);
        expect(find.text("24 pages\ndelivery included"), findsOneWidget);
        expect(find.text("Order"), findsOneWidget);
        expect(find.byType(EditorTool), findsNothing);
        tester.view.physicalSize = const Size(384, 832);
        tester.view.padding = const FakeViewPadding(top: 24);
        await tester.pumpAndSettle();
        expect(turn.preview.isCompleted, isTrue);
        expect(turn.position, 2);
        expect(find.text("Order"), findsOneWidget);
        tester.view.physicalSize = size;
        tester.view.padding = const FakeViewPadding(
          left: 24,
          top: 24,
          right: 48,
        );
        await tester.pumpAndSettle();
        expect(turn.preview.isCompleted, isTrue);
        expect(turn.position, 2);
        await tester.tap(close);
        await tester.pumpAndSettle();
        for (final stage in [PrintStage.preparing, PrintStage.paymentReady]) {
          order.showStage(stage);
          await tester.pumpAndSettle();
          check(preview: false, job: true);
          expect(find.text("Preview"), findsNothing);
          expect(
            find.text(
              stage == PrintStage.preparing ? "1 / 24" : "Payment ready",
            ),
            findsOneWidget,
          );
        }
        order.reset();
        await tester.pumpAndSettle();
        expect(find.text("Preview"), findsOneWidget);
        expect(bar, findsNothing);
      },
    );
  });

  testWidgets(
    "book and controls are centered for both the cover and inside pages",
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(411, 923);
      addTearDown(tester.view.reset);
      final deck = _RenderQueue()..doc = _book();
      final turn = TurnController(deck, tester, (_) {}, (_) {});
      addTearDown(() {
        turn.dispose();
        deck.dispose();
        deck.first.complete(null);
      });
      final order = _Order(_Deck());
      await tester.pumpWidget(
        _app(
          BookView(
            order: order,
            onOrder: () {},
            onTitle: () {},
            onHistory: null,
            turn: turn,
            page: 0,
            onLeave: () {},
            photos: () {},
            more: () {},
            edit: (_, _) async => false,
          ),
        ),
      );
      for (final page in [0, 2]) {
        turn.jump(deck.doc.spread(page));
        await tester.pump();
        final book = tester.getRect(find.byKey(turn.stageKey));
        final top = book.top + turn.pageRect(page, book.size).top;
        final bottom = tester
            .getBottomLeft(find.textContaining("Swipe to turn"))
            .dy;
        final pill = tester.getTopLeft(find.byType(EditorBar).first).dy;
        expect(top - 60, closeTo(pill - bottom, 1));
      }
      expect(find.text("2"), findsOneWidget);
      deck.doc.unused.clear();
      order.showStage(PrintStage.preparing);
      await tester.pump();
      expect(find.text("0"), findsNothing);
      expect(find.textContaining("Swipe to turn"), findsNothing);
      expect(
        find.text("Getting your book ready. Editing is paused."),
        findsOneWidget,
      );
    },
  );

  testWidgets("opaque backdrop removes the book layer and keeps its state", (
    tester,
  ) async {
    final opacity = AnimationController(vsync: tester);
    addTearDown(opacity.dispose);
    final probe = _PaintProbe(opacity);
    await tester.pumpWidget(
      _app(
        BookBackdrop(
          opacity: opacity,
          child: CustomPaint(painter: probe),
        ),
      ),
    );
    final book = find.byWidgetPredicate(
      (widget) => widget is CustomPaint && widget.painter == probe,
    );
    final element = tester.element(book);
    Future<void> fade(double t) async {
      opacity.value = t;
      await tester.pump();
    }

    await fade(.2);
    final paints = probe.paints;
    await fade(.8);
    await fade(1);
    expect(book, findsNothing);
    expect(probe.paints, paints);
    await fade(.8);
    expect(probe.paints, paints + 1);
    await fade(.2);
    expect(probe.paints, paints + 1);
    await fade(0);
    expect(tester.element(book), same(element));
    expect(probe.paints, paints + 2);
  });

  testWidgets("layout previews switch together after a move", (tester) async {
    final deck = _Deck();
    Future<void> show(int page) => tester.pumpWidget(
      _app(
        PageLayouts(
          deck: deck,
          doc: deck.doc,
          page: page,
          layouts: deck.doc.layoutsFor(page),
          onChoose: (_) {},
        ),
      ),
    );
    final initial = deck.previews[11] = Completer();
    await show(2);
    await tester.pump();
    final second = find.bySemanticsLabel("Layout 2");
    expect(find.text("Layout"), findsNothing);
    expect(second, findsNothing);
    initial.complete(_bitmap(20));
    await tester.pumpAndSettle();
    expect(second, findsOneWidget);
    final firstPhoto = deck.previews[11] = Completer();
    final secondPhoto = deck.previews[12] = Completer();
    await show(4);
    firstPhoto.complete(_bitmap(20));
    await tester.pump();
    expect(second, findsOneWidget);
    secondPhoto.complete(_bitmap(20));
    await tester.pumpAndSettle();
    expect(second, findsNothing);
    expect(find.bySemanticsLabel("Layout 1"), findsOneWidget);
  });

  testWidgets(
    "the moving page carries its side of the fold in both directions",
    (tester) async {
      final zoom = AnimationController(vsync: tester, value: 0);
      addTearDown(zoom.dispose);
      await _showEditor(tester, (_, _) {}, progress: zoom);
      final fold = find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).gradient == pageFold,
      );
      for (final t in [.01, 1 / 6, 1 / 3, .8, 1 / 3, 1 / 6, .01]) {
        zoom.value = t;
        await tester.pump();
        final opacity = tester
            .widget<FadeTransition>(
              find
                  .ancestor(of: fold, matching: find.byType(FadeTransition))
                  .first,
            )
            .opacity
            .value;
        expect(opacity, closeTo(math.max(0, 1 - 3 * t), .001));
        final image = tester.getRect(find.byType(RawImage));
        final shade = tester.getRect(fold);
        expect(shade.right, closeTo(image.right, .01));
        expect(shade.width, closeTo(image.width * foldWidth, .01));
      }
    },
  );

  testWidgets(
    "captions and loaded layouts fade with the moving page in both directions",
    (tester) async {
      final zoom = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 300),
      );
      addTearDown(zoom.dispose);
      await _showEditor(tester, (_, _) {}, progress: zoom);
      zoom.forward();
      await tester.pump();
      double opacityOf(Type type) => tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.byType(type),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      await tester.pump(const Duration(milliseconds: 100));
      expect(opacityOf(PageTargets), 0);
      expect(opacityOf(PageLayouts), 0);
      await tester.pump(const Duration(milliseconds: 125));
      expect(find.byType(PageView), findsNothing);
      expect(find.byType(RawImage), findsOneWidget);
      expect(find.bySemanticsLabel("Layout 1"), findsOneWidget);
      expect(opacityOf(PageTargets), closeTo(.5, .001));
      expect(opacityOf(PageLayouts), closeTo(.5, .001));
      await tester.pumpAndSettle();
      expect(find.byType(PageView), findsOneWidget);
      expect(opacityOf(PageLayouts), 1);
      zoom.reverse();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 75));
      expect(opacityOf(PageTargets), closeTo(.5, .001));
      expect(opacityOf(PageLayouts), closeTo(.5, .001));
      await tester.pumpAndSettle();
      expect(find.byType(PageView), findsNothing);
    },
  );

  testWidgets(
    "only touching the slider shows cached pages and a clamped card",
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final deck = _RenderQueue()..doc = _book();
      final selected = <int>[];
      final turn = TurnController(deck, tester, selected.add, (_) {});
      addTearDown(() {
        turn.dispose();
        deck.dispose();
      });
      final haptics = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == "HapticFeedback.vibrate") {
            haptics.add(call.arguments);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(_app(Center(child: BookScrubber(turn: turn))));
      final track = tester.getRect(find.byType(Slider));
      final thumb = Offset(track.left + 20, track.center.dy);
      final pages = find.byType(PageImage);
      expect(pages, findsNothing);
      final row = find.ancestor(
        of: find.byTooltip("Next pages"),
        matching: find.byType(AnimatedOpacity),
      );
      double opacity() => tester.widget<AnimatedOpacity>(row).opacity;
      expect(opacity(), 1);
      final gesture = await tester.startGesture(thumb);
      await tester.pumpAndSettle();
      expect(pages, findsOneWidget);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNull);
      final card = find
          .ancestor(of: pages.first, matching: find.byType(Container))
          .first;
      expect(opacity(), 0);
      expect(find.byTooltip("Next pages").hitTestable(), findsNothing);
      expect(tester.getCenter(pages).dx, tester.getCenter(card).dx);
      expect(tester.getTopLeft(card).dx, 16);
      expect(tester.getBottomLeft(card).dy, track.center.dy - 12);
      await gesture.moveTo(track.center);
      await tester.pumpAndSettle();
      expect(pages, findsNWidgets(2));
      expect(tester.getCenter(card).dx, closeTo(track.center.dx, 1));
      expect(opacity(), 0);
      expect(
        find.descendant(of: card, matching: find.textContaining("Pages ")),
        findsOneWidget,
      );
      expect(selected, isEmpty);
      deck.first.complete(null);
      await tester.pumpAndSettle();
      for (final image in tester.widgetList<RawImage>(find.byType(RawImage))) {
        expect(image.image?.width, 144);
      }
      await gesture.moveBy(const Offset(1, 0));
      await tester.pump();
      await gesture.moveTo(Offset(track.right - 20, track.center.dy));
      await tester.pumpAndSettle();
      expect(tester.getTopRight(card).dx, 374);
      expect(pages, findsOneWidget);
      expect(haptics, [
        "HapticFeedbackType.selectionClick",
        "HapticFeedbackType.selectionClick",
      ]);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(opacity(), 1);
      expect(find.byTooltip("Next pages").hitTestable(), findsOneWidget);
      expect(selected, [23]);
      expect(pages, findsNothing);
    },
  );

  testWidgets(
    "four quick arrow taps update the label and thumb before landing",
    (tester) async {
      final deck = _RenderQueue()..doc = _book();
      final turn = TurnController(deck, tester, (_) {}, (_) {});
      addTearDown(() {
        turn.dispose();
        deck.dispose();
      });
      turn.ticker.muted = true;
      await tester.pumpWidget(_app(Center(child: BookScrubber(turn: turn))));
      final s = tester.element(find.byType(BookScrubber)).strings;
      for (var i = 1; i <= 4; i++) {
        await tester.tap(find.byTooltip("Next pages"));
        await tester.pump();
        expect(turn.position, 0);
        expect(turn.ticker.isActive, isTrue);
        expect(find.text(deck.doc.spreadLabel(i, s)), findsOneWidget);
        expect(tester.widget<Slider>(find.byType(Slider)).value, i.toDouble());
      }
      await tester.tap(find.byTooltip("Previous pages"));
      await tester.pump();
      expect(tester.widget<Slider>(find.byType(Slider)).value, 3);
      turn.ticker.stop();
    },
  );

  testWidgets(
    "arrows stop at both covers and preview keeps the selected spread during a job",
    (tester) async {
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final header = _Deck();
      final order = _Order(header);
      final deck = _RenderQueue()..doc = header.doc;
      final opened = <int>[];
      var page = 0;
      late StateSetter update;
      late final TurnController turn;
      turn = TurnController(deck, tester, (next) {
        update(() => page = next);
        turn.jump(deck.doc.spread(next));
      }, opened.add);
      var leave = 0;
      order.showStage(PrintStage.preparing);
      addTearDown(() {
        turn.dispose();
        deck.dispose();
      });
      turn.jump(0);
      deck.first.complete(null);
      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return BookView(
                order: order,
                onOrder: () {},
                onTitle: () {},
                onHistory: null,
                turn: turn,
                page: page,
                photos: () {},
                onLeave: () => leave++,
                more: () {},
                edit: (_, _) async => false,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final back = find.byTooltip("Previous pages");
      final next = find.byTooltip("Next pages");
      final position = tester.getCenter(next);
      bool enabled(Finder button) =>
          tester
              .widget<IconButton>(
                find.ancestor(of: button, matching: find.byType(IconButton)),
              )
              .onPressed !=
          null;
      expect(enabled(back), isFalse);
      expect(enabled(next), isTrue);
      expect(tester.getSize(back), const Size.square(44));
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(page, 1);
      expect(tester.getCenter(next), position);
      final book = find.byKey(turn.stageKey);
      final element = tester.element(book);
      final preview = find.text("Preview");
      await tester.tap(preview);
      await tester.pump();
      expect(turn.preview.value, 1);
      expect(preview.hitTestable(), findsNothing);
      final bounds = tester.getRect(book);
      final controls = tester.getRect(find.byType(BookScrubber));
      final arrow = tester.getCenter(next);
      final sliderPosition = tester.getRect(find.byType(Slider));
      final cover = turn.pageRect(0, bounds.size).shift(bounds.topLeft);
      final hint = find.textContaining("Editing is paused");
      expect(controls.top - cover.bottom, greaterThanOrEqualTo(24));
      final bar = tester.getRect(find.byType(OrderBar));
      expect(cover.top, closeTo(bar.top - tester.getBottomLeft(hint).dy, .01));
      void checkGroup() {
        expect(tester.getRect(book), bounds);
        expect(tester.getRect(find.byType(BookScrubber)), controls);
        expect(tester.getCenter(next), arrow);
        expect(tester.getRect(find.byType(Slider)), sliderPosition);
        final rect = turn.pageRect(page, bounds.size);
        expect(rect.center.dy + bounds.top, cover.center.dy);
        expect(rect.height, page == 0 ? cover.height : cover.height / 2);
      }

      Future<void> pinch() async {
        final at = tester.getCenter(book);
        final first = await tester.startGesture(at - const Offset(40, 0));
        final second = await tester.startGesture(at + const Offset(40, 0));
        await second.moveBy(const Offset(80, 0));
        await first.up();
        await second.up();
        await tester.pumpAndSettle();
        expect(turn.magnification.scale, 2);
      }

      checkGroup();
      await pinch();
      expect(tester.getCenter(next), arrow);
      expect(tester.getRect(find.byType(Slider)), sliderPosition);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(turn.magnification.scale, 1);
      expect(page, 0);
      checkGroup();
      await tester.tapAt(arrow);
      await tester.pumpAndSettle();
      expect(page, 1);
      expect(find.byType(PageImage), findsNothing);
      await tester.tapAt(arrow);
      await tester.pumpAndSettle();
      expect(page, 3);
      checkGroup();
      expect(find.text("Pages 2 and 3"), findsOneWidget);
      expect(deck.calls, containsAll([(2, 1440), (3, 1440)]));
      Future<void> tapPage() => tester.tapAt(
        tester.getTopLeft(book) +
            turn.pageRect(page, tester.getSize(book)).center,
      );
      await pinch();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(turn.magnification.scale, 1);
      expect(leave, 0);
      expect(turn.preview.value, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(turn.preview.value, 0);
      expect(turn.position, 2);
      expect(tester.element(book), same(element));
      await tapPage();
      expect(opened, [3]);
      order.reset();
      dispatcher.clearAccessibilityFeaturesTestValue();
      tester.view.physicalSize = const Size(808, 360);
      await tester.pumpAndSettle();
      final original = tester.getSize(book).height;
      await tester.tap(preview);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 125));
      final midway = tester.getSize(book).height;
      expect(midway, greaterThan(original));
      await tester.pump(const Duration(milliseconds: 125));
      final full = tester.getRect(book);
      expect(turn.preview.value, 1);
      expect(full.height, greaterThan(midway));
      expect(full.height, 360 - 44 - 16);
      expect(turn.pageRect(page, full.size).height, full.height);
      expect(tester.getTopLeft(next).dy, full.bottom);
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      await tester.pumpAndSettle();
      await pinch();
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChangeEnd!(slider.max);
      await tester.pumpAndSettle();
      expect(turn.magnification.scale, 1);
      expect(page, 23);
      expect(enabled(next), isFalse);
      expect(enabled(back), isTrue);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(page, 22);
      await tester.tap(find.byTooltip("Close"));
      await tester.pumpAndSettle();
      expect(leave, 0);
      expect(turn.preview.value, 0);
      expect(turn.position, 12);
      expect(page, 22);
    },
  );

  testWidgets("holding a photo swaps, crosses pages, cancels and takes out", (
    tester,
  ) async {
    final edits = <Json>[];
    await _showEditor(
      tester,
      (from, change) => edits.add({"from": from, ...change}),
    );
    final box = tester.getRect(find.byType(PhotoMove));
    final left = box.centerLeft + Offset(box.width * .25, 0);
    final right = box.centerLeft + Offset(box.width * .75, 0);
    Future<TestGesture> lift(Offset start) async {
      final gesture = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 550));
      await tester.pump();
      expect(find.text("Moving a photo"), findsOneWidget);
      return gesture;
    }

    final swap = await lift(left);
    await swap.moveTo(right);
    await tester.pump();
    expect(find.text("Swap"), findsOneWidget);
    expect(tester.getCenter(find.text("Swap")).dy, lessThan(right.dy));
    expect(find.text("Swap with this photo"), findsOneWidget);
    await swap.up();
    await tester.pumpAndSettle();
    expect(edits.single, {
      "from": 4,
      "op": "swap",
      "slot": 0,
      "page": 4,
      "other": 1,
    });
    final cancel = await lift(right);
    await cancel.moveTo(const Offset(180, 630));
    await tester.pump();
    expect(find.text("Let go to put it back"), findsOneWidget);
    await cancel.up();
    await tester.pumpAndSettle();
    expect(edits, hasLength(1));
    final take = await lift(left);
    await take.moveTo(const Offset(190, 764));
    await tester.pump();
    expect(find.text("Take it out of the book"), findsOneWidget);
    await take.up();
    await tester.pumpAndSettle();
    expect(edits.last, {"from": 4, "op": "remove", "slot": 0});
    final move = await lift(right);
    await move.moveTo(box.centerLeft);
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text("Page 3"), findsOneWidget);
    await move.moveTo(box.center);
    await tester.pump();
    expect(find.text("Add to this page"), findsOneWidget);
    await move.up();
    await tester.pumpAndSettle();
    expect(edits.last, {"from": 4, "op": "move", "slot": 1, "page": 3});
  });

  testWidgets(
    "Photos, Replace, All pages and More adapt to the safe area and dismiss on rotation",
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final deck = _Deck();
      deck.doc.unused.addAll(List.generate(60, (i) => i + 15));
      final body = find.byType(EditorSheet);
      await tester.pumpWidget(_app(const SizedBox()));
      final host = tester.element(find.byType(Scaffold));
      for (final wide in [false, true]) {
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
        for (final name in ["Photos", "Replace", "All pages", "More"]) {
          final photos = name == "Photos" || name == "Replace";
          final result = showEditorSheet<void>(
            context: host,
            builder: (_) => EditorSheet(
              title: name,
              listHeight: photos
                  ? .6
                  : name == "All pages"
                  ? .69
                  : null,
              content: switch (name) {
                "More" => MenuGroupComponent(
                  items: [
                    for (final label in [
                      "Title",
                      "Export PDF",
                      "Rebuild",
                      "Start over",
                    ])
                      MenuComponent(title: label, onTap: () {}),
                  ],
                ),
                "All pages" => AllPages(
                  deck: deck,
                  initialSpread: 0,
                  edit: (_, _) async => false,
                ),
                _ => PhotoTray(
                  doc: deck.doc,
                  files: const {},
                  trip: null,
                  page: 4,
                  replace: name == "Replace" ? 0 : null,
                  thumbnail: (id) => Text("Photo $id"),
                  onPage: (_) {},
                  onEdit: (_) {},
                ),
              },
            ),
          );
          await tester.pumpAndSettle();
          final rect = tester.getRect(body);
          if (wide) {
            expect(rect, const Rect.fromLTWH(412, 0, 420, 384));
          } else {
            expect(rect.bottom, 832);
            expect(rect.width, 384);
            expect(rect.top, greaterThan(24));
          }
          final close = tester.getRect(find.byTooltip("Close"));
          expect(close.width, 44);
          expect(close.height, 44);
          expect(close.top, greaterThanOrEqualTo(24));
          expect(close.right, lessThanOrEqualTo(rect.right - padding.right));
          if (photos) {
            final cells = [
              for (var i = 13; i < 18; i++)
                tester.getRect(find.byKey(ValueKey(i))),
            ];
            expect(cells.take(4).map((c) => c.top).toSet(), hasLength(1));
            expect(cells.last.top, greaterThan(cells.first.bottom));
            expect(
              cells[3].right,
              lessThanOrEqualTo(rect.right - padding.right),
            );
            await tester.drag(find.byType(PhotoTray), const Offset(0, -320));
            await tester.pumpAndSettle();
            expect(find.byKey(const ValueKey(13)).hitTestable(), findsNothing);
          }
          if (name == "More") {
            tester.view.physicalSize = tester.view.physicalSize.flipped;
          } else if (name == "Replace") {
            await tester.binding.handlePopRoute();
          } else {
            await tester.tapAt(const Offset(30, 50));
          }
          await tester.pumpAndSettle();
          expect(body, findsNothing);
          await result;
        }
      }
    },
  );

  testWidgets("tray selects unused photos, replaces one or jumps to its page", (
    tester,
  ) async {
    final doc = _book();
    final edits = <Json>[];
    final pages = <int>[];
    Future<void> open({int? slot}) => tester.pumpWidget(
      _app(
        PhotoTray(
          key: UniqueKey(),
          doc: doc,
          files: const {},
          trip: _trip(),
          page: 4,
          replace: slot,
          thumbnail: (id) => Text("Photo $id"),
          onPage: pages.add,
          onEdit: edits.add,
        ),
      ),
    );
    await open();
    expect(find.text("With you · 0"), findsNothing);
    await tester.tap(find.text("Yours · 1"));
    await tester.pumpAndSettle();
    expect(find.text("Photo 14"), findsNothing);
    await tester.tap(find.text("Photo 13"));
    await tester.pump();
    await tester.tap(find.text("Might belong · 1"));
    await tester.pumpAndSettle();
    expect(find.text("Photo 13"), findsNothing);
    expect(find.textContaining("No location"), findsOneWidget);
    await tester.tap(find.text("Photo 14"));
    await tester.pump();
    await tester.tap(find.text("Add to this page"));
    await tester.pumpAndSettle();
    expect(edits.last, {
      "op": "add",
      "photos": ["13", "14"],
    });
    await tester.tap(find.text("Add as new pages"));
    expect(edits.last, {
      "op": "addPages",
      "photos": ["13", "14"],
    });
    await open(slot: 1);
    await tester.tap(find.text("Photo 14"));
    expect(edits.last, {"op": "replace", "slot": 1, "photo": "14"});
    await tester.tap(find.text("In the book · 2"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("With you · 1"));
    await tester.pumpAndSettle();
    expect(find.text("Photo 11"), findsNothing);
    await tester.tap(find.text("Photo 12"));
    expect(pages, isEmpty);
    expect(edits, hasLength(3));
    await tester.tap(find.text("With you · 1"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Photo 11"));
    expect(edits.last, {"op": "replace", "slot": 1, "photo": "11"});
    expect(pages, isEmpty);
    await open();
    await tester.tap(find.text("In the book · 2"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Photo 12"));
    expect(pages, [4]);
  });

  test(
    "replacement suggestions use the inclusive minute, then the remaining local day",
    () {
      final doc = _classic();
      final files = {
        11: _photo(3, 2, seconds: 20, offset: 5),
        12: _photo(3, 2, seconds: 21, offset: 5),
        13: _photo(3, 2, seconds: 80, offset: 5),
        14: _photo(3, 2, seconds: 23, offset: 5),
        15: _photo(3, 2, seconds: 17, offset: 5),
        16: _photo(3, 2, seconds: 81, offset: 5),
        17: _photo(3, 2, seconds: 36000, offset: 5),
        18: _photo(3, 1, seconds: 86399, offset: 5),
        19: _photo(3, 1, seconds: 86200, offset: 5),
      };
      doc.unused.addAll([17, 15, 18, 19, 16]);
      final rows = replacementRows(doc, files, 11);
      expect(rows.nearby, [15, 14, 18, 13]);
      expect(rows.day, [16, 17]);
      expect(replacementRows(doc, files, 120).nearby, isEmpty);
    },
  );

  test(
    "a continuous burst extends past a minute and a two-second gap ends it",
    () {
      final doc = _book();
      final files = {
        for (var i = 0; i <= 64; i++) 11 + i: _photo(3, 2, seconds: i),
        76: _photo(3, 2, seconds: 66),
      };
      doc.unused
        ..clear()
        ..addAll(files.keys.skip(2));
      final rows = replacementRows(doc, files, 11);
      expect(rows.nearby, files.keys.skip(2).take(63));
      expect(rows.day, [76]);
    },
  );

  for (final classic in [false, true]) {
    testWidgets(
      "replacement suggestions above the ${classic ? "year" : "trip"} tray use the selected photo",
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        final doc = classic ? _classic() : _book();
        final edits = <Json>[];
        final files = {
          11: _photo(3, 2, seconds: 100),
          12: _photo(1, 1),
          13: _photo(3, 2, seconds: 102),
          14: _photo(3, 2, seconds: 500),
          for (var i = 15; i < 30; i++) i: _photo(3, 2, seconds: 100 + i),
          30: _photo(1, 2),
        };
        doc.unused.addAll(files.keys.skip(4));
        await tester.pumpWidget(
          _app(
            PhotoTray(
              doc: doc,
              trip: classic ? null : _trip(),
              files: files,
              page: 4,
              replace: 0,
              thumbnail: (id) => Text("Photo $id"),
              onPage: (_) => fail("Unexpected page jump"),
              onEdit: edits.add,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final near = find.text("Other shots like this");
        final rest = find.text("The rest of that day");
        final tabs = find.text("Not in the book · 18");
        expect(
          tester.getTopLeft(near).dy,
          lessThan(tester.getTopLeft(rest).dy),
        );
        expect(
          tester.getTopLeft(rest).dy,
          lessThan(tester.getTopLeft(tabs).dy),
        );
        expect(find.byType(ListView), findsNWidgets(2));
        if (classic) {
          expect(find.text("Saturday 2 March"), findsOneWidget);
          expect(find.text("Mar · 17"), findsOneWidget);
          expect(find.text("Photo 30"), findsNothing);
        } else {
          expect(find.text("Yours · 1"), findsOneWidget);
          expect(find.text("Mar · 17"), findsNothing);
        }
        final rows = find.byType(ListView);
        await tester.tap(
          find.descendant(of: rows.first, matching: find.text("Photo 13")),
        );
        await tester.tap(
          find.descendant(of: rows.last, matching: find.text("Photo 14")),
        );
        expect(edits, [
          {"op": "replace", "slot": 0, "photo": "13"},
          {"op": "replace", "slot": 0, "photo": "14"},
        ]);
        await tester.drag(rows.first, const Offset(-310, 0));
        await tester.pumpAndSettle();
        expect(
          find
              .descendant(of: rows.first, matching: find.text("Photo 13"))
              .hitTestable(),
          findsNothing,
        );
      },
    );
  }

  testWidgets(
    "Classic tray opens on the spread and keeps cross-month destinations",
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final doc = _classic()..unused.addAll([15, 16]);
      final files = {
        11: _photo(3, 2),
        12: _photo(4, 1),
        13: _photo(3, 9),
        14: _photo(3, 2),
        15: _photo(3, 9, seconds: 3),
        16: _photo(2, 1),
      };
      final changes = <Json>[];
      final pages = <int>[];
      await tester.pumpWidget(
        _app(
          PhotoTray(
            doc: doc,
            trip: null,
            files: files,
            page: 11,
            replace: null,
            thumbnail: (id) => Text("Photo $id"),
            onPage: pages.add,
            onEdit: changes.add,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text("Mar · 3"), findsOneWidget);
      expect(find.text("Apr · 0"), findsNothing);
      expect(
        tester.getTopLeft(find.text("Saturday 2 March")).dy,
        lessThan(tester.getTopLeft(find.text("Saturday 9 March")).dy),
      );
      for (final id in [13, 14, 15]) {
        await tester.tap(find.text("Photo $id"));
        await tester.pumpAndSettle();
      }
      expect(find.text("3 selected. They go in with March."), findsOneWidget);
      expect(find.byType(ButtonComponent), findsOneWidget);
      await tester.tap(find.text("Feb · 1"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Photo 16"));
      await tester.pumpAndSettle();
      expect(
        find.text("4 selected. They go in with February and March."),
        findsOneWidget,
      );
      await tester.tap(find.text("Add as new pages"));
      expect(changes.single, {
        "op": "addPages",
        "photos": ["13", "14", "15", "16"],
      });
      await tester.tap(find.text("In the book · 2"));
      await tester.pumpAndSettle();
      expect(find.text("Mar · 1"), findsOneWidget);
      expect(find.text("Apr · 1"), findsOneWidget);
      expect(find.text("Feb · 1"), findsNothing);
      await tester.tap(find.text("Photo 11"));
      expect(pages, [doc.placed[11]]);
    },
  );

  testWidgets(
    "Classic tray disables additions when full and omits suggestions for missing originals",
    (tester) async {
      final doc = _classic(length: 100);
      final files = {13: _photo(3, 2), 14: _photo(2, 1)};
      Future<void> show(int? slot) => tester.pumpWidget(
        _app(
          PhotoTray(
            key: UniqueKey(),
            doc: doc,
            trip: null,
            files: files,
            page: 4,
            replace: slot,
            thumbnail: (id) => Text("Photo $id"),
            onPage: (_) {},
            onEdit: (_) => fail("Unexpected edit"),
          ),
        ),
      );
      await show(null);
      await tester.tap(find.text("Mar · 1"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Photo 13"));
      await tester.pumpAndSettle();
      expect(
        find.text("The book is full. Replace a photo on a page instead."),
        findsOneWidget,
      );
      expect(
        tester.widget<ButtonComponent>(find.byType(ButtonComponent)).isDisabled,
        isTrue,
      );
      await show(0);
      await tester.pumpAndSettle();
      expect(find.text("Other shots like this"), findsNothing);
      expect(find.text("The rest of that day"), findsNothing);
      expect(find.text("Not in the book · 2"), findsOneWidget);
    },
  );

  testWidgets(
    "Classic tray shows the placed month when none of its photos are unused",
    (tester) async {
      final doc = _classic();
      final pages = <int>[];
      await tester.pumpWidget(
        _app(
          PhotoTray(
            doc: doc,
            trip: null,
            page: 10,
            replace: null,
            files: {
              11: _photo(3, 1),
              12: _photo(3, 2),
              13: _photo(1, 1),
              14: _photo(1, 1),
            },
            thumbnail: (id) => Text("Photo $id"),
            onPage: pages.add,
            onEdit: (_) => fail("Unexpected edit"),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text("Mar · 2"), findsOneWidget);
      await tester.tap(find.text("Photo 11"));
      expect(pages, [doc.placed[11]]);
      await tester.tap(find.text("Not in the book · 2"));
      await tester.pumpAndSettle();
      expect(find.text("Jan · 2"), findsOneWidget);
      expect(find.text("Mar · 2"), findsNothing);
    },
  );

  testWidgets("Classic tray builds only the visible month for 5000 photos", (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final doc = _classic();
    (doc.data["months"] as List).last["number"] = 12;
    final files = {
      for (var i = 0; i < 5000; i++)
        11 + i: _photo(1 + i % 12, 1 + (i ~/ 12) % 28, seconds: i),
    };
    doc.unused
      ..clear()
      ..addAll(files.keys.skip(2));
    final built = <int>{};
    await tester.pumpWidget(
      _app(
        PhotoTray(
          doc: doc,
          files: files,
          trip: null,
          page: 14,
          replace: null,
          thumbnail: (id) {
            built.add(id);
            return const SizedBox();
          },
          onPage: (_) {},
          onEdit: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text("Not in the book · 4,998"), findsOneWidget);
    expect(find.text("Dec · 416").hitTestable(), findsOneWidget);
    expect(built.map((i) => files[i]!.galleryDateTime.month).toSet(), {12});
    expect(built.length, lessThan(50));
    built.clear();
    await tester.tap(find.text("Nov · 416"));
    await tester.pumpAndSettle();
    expect(built.map((i) => files[i]!.galleryDateTime.month).toSet(), {11});
    expect(built.length, lessThan(50));
  });

  testWidgets("Classic track matches spread lengths, labels and drag preview", (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final deck = _RenderQueue()..doc = _classic();
    final doc = deck.doc;
    final turn = TurnController(deck, tester, (_) {}, (_) {})
      ..jump(doc.spread(10));
    addTearDown(() {
      turn.dispose();
      deck.dispose();
    });
    final segments = monthSegments(doc);
    expect(segments.map((s) => s.length * doc.last), [1.5, 4, 2, 1, 3, 1.5]);
    expect(segments.map((s) => s.month?.name), [
      null,
      "January",
      "March",
      "April",
      null,
      null,
    ]);
    await tester.pumpWidget(_app(Center(child: BookScrubber(turn: turn))));
    expect(find.text("March · Pages 10 and 11"), findsOneWidget);
    final track = tester.getRect(find.byType(Slider));
    final x = track.left + 20 + (track.width - 40) * 6.5 / doc.last;
    expect(tester.getCenter(find.text("M")).dx, closeTo(x, .1));
    expect(
      tester.widget<Text>(find.text("M")).style!.color,
      isNot(tester.widget<Text>(find.text("J")).style!.color),
    );
    final gesture = await tester.startGesture(Offset(x - 5, track.center.dy));
    await tester.pumpAndSettle();
    expect(find.text("March"), findsOneWidget);
    expect(find.text("Pages 10 and 11"), findsOneWidget);
    expect(
      tester.getCenter(find.text("March")).dy,
      lessThan(tester.getCenter(find.text("Pages 10 and 11")).dy),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    final label = tester
        .widget<Slider>(find.byType(Slider))
        .semanticFormatterCallback!;
    expect(label(0), "Front cover");
    expect(label(1), "Page 1");
    expect(label(12), "Page 22");
    expect(label(13), "Back cover");
    tester.view.physicalSize = const Size(240, 540);
    await tester.pumpAndSettle();
    expect(find.text("A"), findsNothing);
    expect(find.text("M"), findsOneWidget);
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(find.text("M"), findsNothing);
    expect(find.text("March · Pages 10 and 11"), findsOneWidget);
  });

  testWidgets("Classic resizes the open month, undoes and expires the notice", (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final deck = _Deck()..doc = _classic();
    var undos = 0;
    Document next(int pages) {
      final doc = _classic(march: pages, length: 20 + pages);
      doc.data["focus"] = pages == 6 ? 14 : 10;
      return doc;
    }

    await tester.pumpWidget(
      _app(
        MonthPages(
          deck: deck,
          initialSpread: 6,
          undo: () async {
            undos++;
            deck.doc = next(4);
            return true;
          },
          edit: (page, change) async {
            expect(page, 10);
            expect(change["op"], "resizeMonth");
            deck.doc = next(change["change"] == "grow" ? 6 : 4);
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final text in [
      "Front cover and page 1",
      "January",
      "March",
      "April",
      "Last page and back cover",
      "24 of 100 pages",
      "4 pages",
      "14 of 18 photos",
      "Pages 10 and 11",
      "1 to 3 March",
    ]) {
      expect(find.text(text), findsOneWidget);
    }
    final add = find.byTooltip("Add two pages to March");
    final subtract = find.byTooltip("Remove two pages from March");
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.text("26 of 100 pages"), findsOneWidget);
    expect(find.text("6 pages"), findsOneWidget);
    expect(find.text("2 pages added from 23 March"), findsOneWidget);
    await tester.tap(find.text("Undo"));
    await tester.pumpAndSettle();
    expect(undos, 1);
    expect(find.text("Undo"), findsNothing);
    expect(find.text("24 of 100 pages"), findsOneWidget);
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.tap(subtract);
    await tester.pumpAndSettle();
    expect(find.text("2 pages removed from March"), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text("Undo"), findsNothing);
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.tap(find.text("March"));
    await tester.pumpAndSettle();
    expect(find.text("Undo"), findsNothing);
    expect(find.text("Pages 10 and 11"), findsNothing);
    expect(find.byType(PageImage), findsNWidgets(4 + 8 + 6 + 2));
    await tester.tap(find.text("April"));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip("Add two pages to April"));
    await tester.pumpAndSettle();
    expect(find.text("26 of 100 pages"), findsOneWidget);
  });

  testWidgets(
    "Classic opens in view, enforces both limits and drops the last pair of a month",
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(832, 384);
      addTearDown(tester.view.reset);
      final deck = _Deck()..doc = _classic(length: 100);
      final host = GlobalKey();
      await tester.pumpWidget(_app(SizedBox(key: host)));
      final result = showEditorSheet<int>(
        context: host.currentContext!,
        builder: (_) => MonthPages(
          deck: deck,
          initialSpread: 8,
          undo: () async => false,
          edit: (page, change) async {
            expect(page, 15);
            expect(change, {"op": "removeSpread"});
            deck.doc = _classic(length: 98, april: false)..data["focus"] = 14;
            return true;
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(MonthPages)), const Size(420, 384));
      expect(find.text("April").hitTestable(), findsOneWidget);
      bool enabled(String tip) =>
          tester
              .widget<IconButton>(
                find.ancestor(
                  of: find.byTooltip(tip),
                  matching: find.byType(IconButton),
                ),
              )
              .onPressed !=
          null;
      expect(enabled("Add two pages to April"), isFalse);
      expect(enabled("Remove two pages from April"), isFalse);
      await tester.ensureVisible(find.text("March"));
      await tester.tap(find.text("March"));
      await tester.pumpAndSettle();
      expect(find.text("Pages 14 and 15"), findsNothing);
      expect(enabled("Add two pages to March"), isFalse);
      expect(enabled("Remove two pages from March"), isTrue);
      await tester.ensureVisible(find.text("April"));
      await tester.tap(find.text("April"));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip("Remove these two pages"));
      await tester.pumpAndSettle();
      expect(find.text("April"), findsNothing);
      await tester.ensureVisible(find.text("January"));
      await tester.tap(find.text("January"));
      await tester.pumpAndSettle();
      expect(enabled("Add two pages to January"), isFalse);
      await tester.tap(find.text("Pages 2 and 3"));
      await tester.pumpAndSettle();
      expect(await result, 3);
    },
  );

  testWidgets("Classic pins openers and limits edits to the selected months", (
    tester,
  ) async {
    final deck = _Deck()..doc = _classic(march: 2, april: false);
    final doc = deck.doc;
    final edits = <Json>[];
    await tester.pumpWidget(
      _app(
        MonthPages(
          deck: deck,
          initialSpread: 2,
          undo: () async => false,
          edit: (page, change) async {
            edits.add({"page": page, ...change});
            return false;
          },
        ),
      ),
    );
    expect(find.byType(ReorderableListView), findsNothing);
    expect(doc.canInsert(3), isFalse);
    expect(doc.canInsert(10), isTrue);
    expect(doc.canRemove(10), isTrue);
    expect(doc.canRemove(12), isFalse);
    final remove = find.byTooltip("Remove these two pages");
    await tester.tap(remove.first);
    await tester.pumpAndSettle();
    expect(edits, isEmpty);
    await tester.tap(remove.at(1));
    await tester.pumpAndSettle();
    expect(edits.single, {"page": 5, "op": "removeSpread"});
    edits.clear();
    await tester.pumpWidget(
      _app(
        PhotoTray(
          doc: doc,
          trip: null,
          page: 3,
          replace: null,
          files: {13: _photo(1, 4), 14: _photo(2, 8)},
          thumbnail: (id) => Text("Photo $id"),
          onPage: (_) {},
          onEdit: edits.add,
        ),
      ),
    );
    await tester.tap(find.text("Photo 13"));
    await tester.pumpAndSettle();
    expect(
      find.text("January is full. Replace a photo on a page instead."),
      findsOneWidget,
    );
    await tester.tap(find.text("Add as new pages"), warnIfMissed: false);
    expect(edits, isEmpty);
    await tester.tap(find.text("Photo 13"));
    await tester.tap(find.text("Feb · 1"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Photo 14"));
    await tester.pumpAndSettle();
    expect(find.text("Add to this page"), findsNothing);
    expect(edits, isEmpty);
    await tester.tap(find.text("Add as new pages"));
    expect(edits.single, {
      "op": "addPages",
      "photos": ["14"],
    });
  });

  testWidgets("only paired interior rows can be dragged or removed", (
    tester,
  ) async {
    final deck = _Deck();
    final changes = <(int, Json)>[];
    await tester.pumpWidget(
      _app(
        AllPages(
          deck: deck,
          initialSpread: 0,
          edit: (i, c) async {
            changes.add((i, c));
            return false;
          },
        ),
      ),
    );
    expect(find.text("Front cover"), findsOneWidget);
    expect(find.textContaining("at least 24 pages"), findsOneWidget);
    await tester.tap(find.byTooltip("Remove these two pages").first);
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
    expect(find.text("Page 1"), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ReorderableDelayedDragStartListener),
        matching: find.text("Page 1"),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(ReorderableDelayedDragStartListener),
        matching: find.text("Pages 2 and 3"),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip("Add two pages after this").first);
    expect(changes.first.$1, 1);
    expect(changes.first.$2, {"op": "insertSpread"});
    final drag = await tester.startGesture(
      tester.getCenter(find.text("Pages 2 and 3")),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await drag.moveBy(const Offset(0, 90));
    await tester.pump(const Duration(milliseconds: 250));
    await drag.moveBy(const Offset(0, 38));
    await tester.pump(const Duration(milliseconds: 350));
    await drag.up();
    await tester.pumpAndSettle();
    expect(changes.last.$2, {"op": "moveSpread", "to": 4});
  });

  testWidgets("select slots, deselect on paper and swipe between pages", (
    tester,
  ) async {
    final edits = <Json>[];
    await _showEditor(tester, (_, change) => edits.add(change));
    final target = find.byType(PageTargets);
    Future<void> tap(double x) async {
      final box = tester.getRect(target);
      await tester.tapAt(Offset(box.left + box.width * x, box.center.dy));
      await tester.pumpAndSettle();
    }

    await tap(.75);
    expect(find.text("Both pages"), findsNothing);
    await tester.tap(find.text("Rotate"));
    expect(edits.single, {"op": "rotate", "slot": 1});
    await tap(.03);
    expect(find.text("Rotate"), findsNothing);
    await tap(.25);
    await tester.tap(find.text("Remove"));
    expect(edits.last, {"op": "remove", "slot": 0});
    Future<void> swipe(double dx) async {
      await tester.drag(target, Offset(dx, 0));
      await tester.pumpAndSettle();
    }

    await swipe(300);
    expect(find.text("Page 3"), findsOneWidget);
    expect(find.text("Add text"), findsOneWidget);
    expect(find.byType(PageLayouts), findsNothing);
    await swipe(300);
    await tap(.5);
    expect(find.text("Both pages"), findsOneWidget);
    await tester.tap(find.bySemanticsLabel("Layout 2"));
    expect(edits.last, {"op": "layout", "key": "1-full"});
    await tester.tap(find.text("Shuffle"));
    expect(edits.last, {"op": "layout", "key": "1-full"});
    for (var i = 0; i < 4; i++) {
      await swipe(-300);
    }
    expect(find.text("Page 6"), findsOneWidget);
    expect(find.text("Caption"), findsNothing);
    expect(find.byType(PageLayouts), findsNothing);
    expect(find.text("Rotate"), findsNothing);
    await tap(.5);
    expect(find.text("One page"), findsOneWidget);
    expect(find.text("Both pages"), findsNothing);
  });

  testWidgets(
    "the first caption on a full photo previews the print inset until the tile catches up",
    (tester) async {
      final deck = _Deck();
      final text = TextEditingController(text: "Lisbon");
      addTearDown(text.dispose);
      for (final (index, width) in [(0, 144.0), (1, 160.0)]) {
        final sheet = deck.doc.pages[index];
        sheet["layout"] = "1-full";
        final source = Texture(_bitmap(200), fullBleed: true);
        addTearDown(source.dispose);
        deck.pages[index] = source;
        deck.tile(index).value = source.image;
        Future<void> show(String? field) async {
          await tester.pumpWidget(
            _app(
              SizedBox.square(
                dimension: 200,
                child: CaptionPreview(
                  deck: deck,
                  doc: deck.doc,
                  page: index,
                  field: field,
                  text: text,
                ),
              ),
            ),
          );
        }

        final image = find.byType(RawImage);
        await show(null);
        expect(tester.getSize(image).width, 200);
        await show("top");
        expect(tester.getSize(image).width, width);
        sheet["top"] = text.text;
        sheet["layout"] = index == 0 ? "1-padded" : "1-moderate";
        await show(null);
        expect(tester.getSize(image).width, width);
        final rendered = Texture(_bitmap(200));
        addTearDown(rendered.dispose);
        deck.pages[index] = rendered;
        deck.tile(index).value = rendered.image;
        await tester.pump();
        expect(tester.getSize(image).width, 200);
      }
    },
  );

  test(
    "live and committed ink match a fresh render over a stale tile",
    () async {
      const edge = 500;
      final doc = _book();
      doc.pages[4]["top"] = "Previous";
      final text = TextEditingController(
        text: ("Lisbon by the sea " * 6).trim(),
      );
      addTearDown(text.dispose);
      Future<ui.Image> render() =>
          renderBookPage(doc, 4, edge, (_, _) async => null);
      final stale = await render();
      addTearDown(stale.dispose);

      Future<ui.Image> preview(String? field) async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder)..drawImage(stale, Offset.zero, Paint());
        CaptionInk(
          doc,
          4,
          doc.frames(4),
          field,
          text,
          Colors.transparent,
        ).paint(canvas, const Size.square(500));
        final picture = recorder.endRecording();
        final image = await picture.toImage(edge, edge);
        picture.dispose();
        addTearDown(image.dispose);
        return image;
      }

      final draft = await preview("top");
      doc.pages[4]["top"] = text.text;
      final committed = await preview(null);
      final fresh = await render();
      addTearDown(fresh.dispose);
      final expected = (await fresh.toByteData())!.buffer.asUint8List();
      for (final image in [draft, committed]) {
        expect((await image.toByteData())!.buffer.asUint8List(), expected);
      }
    },
  );

  final bar = find.byType(CaptionBar);
  final field = find.byType(TextField);
  final target = find.byType(PageTargets);
  final addCaption = find.descendant(
    of: target,
    matching: find.text("Add a caption"),
  );

  Future<void> keyboard(WidgetTester tester, double height) async {
    tester.view.viewInsets = FakeViewPadding(bottom: height);
    tester.view.padding = FakeViewPadding(
      bottom: math.max(0, tester.view.viewPadding.bottom - height),
    );
    await tester.pump(const Duration(milliseconds: 32));
  }

  CaptionInk ink(WidgetTester tester) => tester
      .widgetList<CustomPaint>(
        find.descendant(
          of: find.byType(CaptionPreview),
          matching: find.byType(CustomPaint),
        ),
      )
      .map((w) => w.painter)
      .whereType<CaptionInk>()
      .single;

  for (final action in [
    "Done",
    "action key",
    "hide keyboard",
    "back",
    "discard",
  ]) {
    testWidgets(
      "caption bar closes once on $action without resizing the page",
      (tester) async {
        final edits = <Json>[];
        await _showEditor(tester, (_, change) => edits.add(change));
        tester.view.viewPadding = const FakeViewPadding(bottom: 24);
        await keyboard(tester, 0);
        final normal = tester.getRect(target);
        final tools = tester.getCenter(find.text("Add photo"));
        await tester.tap(addCaption.last);
        await tester.pumpAndSettle();
        expect(tester.getRect(target), normal);
        final input = tester.widget<TextField>(field);
        expect(input.style!.fontSize, TextStyles.body.fontSize);
        expect(input.maxLines, 1);
        for (final h in [160.0, 300.0, 430.0]) {
          await keyboard(tester, h);
          final rect = tester.getRect(target);
          expect(rect.size, normal.size);
          expect(rect.left, normal.left);
          expect(tester.getBottomLeft(bar).dy, 844 - h);
          if (h < 430) {
            expect(rect, normal);
          } else {
            expect(rect.top, lessThan(normal.top));
            expect(
              rect.top + .95 * rect.height,
              lessThan(tester.getTopLeft(bar).dy),
            );
          }
        }
        await tester.enterText(field, "  West  ");
        await tester.pump();
        expect(ink(tester).field, "bottom");
        expect(ink(tester).text.text, "  West  ");
        expect(edits, isEmpty);
        switch (action) {
          case "Done":
            await tester.tap(find.text("Done"));
          case "discard":
            await tester.tap(find.byTooltip("Discard"));
          case "back":
            await tester.binding.handlePopRoute();
          case "action key":
            await tester.testTextInput.receiveAction(TextInputAction.done);
          case "hide keyboard":
            break;
        }
        await tester.pump();
        for (final h in [400.0, 300.0, 125.0, 58.0, 12.0, 0.0]) {
          await keyboard(tester, h);
          expect(tester.getRect(target).size, normal.size);
          if (h > 0) {
            expect(tester.getBottomLeft(bar).dy, 844 - h);
            expect(tester.getCenter(find.text("Add photo")), tools);
            expect(find.text("Add photo").hitTestable(), findsNothing);
          } else {
            expect(bar, findsNothing);
          }
          if (action != "hide keyboard") {
            expect(
              ink(tester).doc.pages[4]["bottom"],
              action == "discard" ? "" : "West",
            );
          }
        }
        await tester.pumpAndSettle();
        expect(field, findsNothing);
        expect(tester.getRect(target), normal);
        expect(tester.getCenter(find.text("Add photo")), tools);
        expect(ink(tester).field, isNull);
        if (action == "discard") {
          expect(edits, isEmpty);
          expect(addCaption, findsNWidgets(2));
        } else {
          expect(edits.single, {
            "op": "captions",
            "top": "",
            "bottom": "West",
            "center": "",
          });
          expect(find.bySemanticsLabel("West"), findsOneWidget);
        }
      },
    );
  }

  testWidgets(
    "switching captions keeps the same input and skips unchanged undo entries",
    (tester) async {
      final edits = <Json>[];
      await _showEditor(tester, (_, change) => edits.add(change), dark: true);
      final normal = tester.getRect(target);
      await tester.tap(addCaption.first);
      await tester.pumpAndSettle();
      await keyboard(tester, 280);
      final input = tester.widget<TextField>(field);
      expect(input.style!.color!.computeLuminance(), greaterThan(.5));
      final long = ("Lisbon " * 32).trim();
      await tester.enterText(field, long);
      await tester.pump();
      expect(ink(tester).text.text, long);
      expect(tester.getRect(target), normal);
      await tester.tap(addCaption);
      await tester.pumpAndSettle();
      expect(edits.single["top"], long);
      expect(input.focusNode!.hasFocus, isTrue);
      expect(tester.widget<TextField>(field).focusNode, same(input.focusNode));
      expect(tester.testTextInput.isVisible, isTrue);
      expect(input.controller!.text, isEmpty);
      await tester.enterText(field, "Summer");
      await tester.pump();
      await tester.tap(find.bySemanticsLabel(long));
      await tester.pumpAndSettle();
      expect(edits.last, {
        "op": "captions",
        "top": long,
        "bottom": "Summer",
        "center": "",
      });
      expect(input.controller!.text, long);
      expect(input.focusNode!.hasFocus, isTrue);
      await tester.enterText(field, " $long ");
      await tester.tap(find.text("Done"));
      await keyboard(tester, 0);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(edits, hasLength(2));
      expect(tester.getRect(target), normal);
    },
  );

  testWidgets(
    "the print warning appears and clears without replacing the field",
    (tester) async {
      await _showEditor(tester, (_, _) {});
      await tester.tap(addCaption.first);
      await tester.pumpAndSettle();
      await keyboard(tester, 300);
      final warning = find.text("Long captions print smaller.");
      final input = tester.element(field);
      final normal = tester.getRect(target);
      for (final value in ["Morning", "A" * 246, "Evening"]) {
        await tester.enterText(field, value);
        await tester.pump();
        expect(warning, value.length == 246 ? findsOneWidget : findsNothing);
        expect(tester.element(field), same(input));
        expect(tester.testTextInput.isVisible, isTrue);
        expect(tester.getRect(target), normal);
        expect(tester.getBottomLeft(bar).dy, 544);
      }
    },
  );

  test(
    "title input keeps complete graphemes and maps selection and composition",
    () {
      var rejected = false;
      final formatter = TitleFormatter((emoji) => rejected = emoji);
      const prefix = "Été #1 * ★ ";
      const emoji = "🇫🇷1️⃣#⃣👩🏽‍💻©";
      const suffix = "京都";
      const input = "$prefix$emoji$suffix";
      final result = formatter.formatEditUpdate(
        TextEditingValue.empty,
        const TextEditingValue(
          text: input,
          selection: TextSelection.collapsed(offset: input.length),
          composing: TextRange(
            start: prefix.length + emoji.length,
            end: input.length,
          ),
        ),
      );
      expect(rejected, isTrue);
      expect(result.text, "$prefix$suffix");
      expect(result.selection.extentOffset, result.text.length);
      expect(result.composing.textInside(result.text), suffix);
      final limit = "𐐀" * 148 + "e\u0301";
      final full = formatter.formatEditUpdate(
        result,
        TextEditingValue(text: "${limit}more"),
      );
      expect(full.text, limit);
      expect(rejected, isFalse);
      expect(
        formatter.formatEditUpdate(full, TextEditingValue(text: "X$limit")),
        full,
      );
      expect(
        formatter
            .formatEditUpdate(
              result,
              TextEditingValue(text: "${"a" * 149}e\u0301"),
            )
            .text,
        "a" * 149,
      );
    },
  );

  testWidgets(
    "Title uses word suggestions, drops emoji immediately and saves valid text",
    (tester) async {
      final edits = <Json>[];
      await _showEditor(
        tester,
        (_, change) => edits.add(change),
        initialPage: 0,
        editingTitle: true,
      );
      await keyboard(tester, 310);
      final input = tester.widget<TextField>(field);
      expect(input.keyboardType, TextInputType.text);
      expect(input.textCapitalization, TextCapitalization.words);
      final editable = tester.widget<EditableText>(find.byType(EditableText));
      expect(editable.autocorrect, isTrue);
      expect(editable.enableSuggestions, isTrue);
      final warning = find.text("Titles can't include emoji.");
      await tester.enterText(field, "Lisbon😀");
      await tester.pump();
      expect(input.controller!.text, "Lisbon");
      expect(warning, findsOneWidget);
      await tester.enterText(field, "Lisbon 24");
      await tester.pump();
      expect(warning, findsNothing);
      await tester.enterText(field, "Lisbon 🇵🇹24 🏝️");
      await tester.pump();
      expect(warning, findsOneWidget);
      expect(input.controller!.text, "Lisbon 24 ");
      await tester.tap(find.text("Done"));
      await keyboard(tester, 0);
      await tester.pumpAndSettle();
      expect(edits.single, {"op": "title", "title": "Lisbon 24"});
      expect(bar, findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    },
  );

  testWidgets(
    "Title has its own shrink warning, 150 scalar limit and empty hint",
    (tester) async {
      final edits = <Json>[];
      await _showEditor(
        tester,
        (_, change) => edits.add(change),
        initialPage: 0,
        editingTitle: true,
      );
      final input = tester.widget<TextField>(field);
      const long = "Long titles print smaller.";
      await tester.enterText(field, "T" * 175);
      await tester.pump();
      expect(input.controller!.text, "T" * 150);
      expect(find.text(long), findsOneWidget);
      expect(find.text("Long captions print smaller."), findsNothing);
      await tester.enterText(field, "${"T" * 150}😀");
      await tester.pump();
      expect(find.text(long), findsNothing);
      expect(find.text("Titles can't include emoji."), findsOneWidget);
      await tester.enterText(field, "");
      await tester.pump();
      expect(find.text("Add a title"), findsOneWidget);
      expect(find.text("Untitled book"), findsOneWidget);
      expect(find.text(long), findsNothing);
      await tester.tap(find.text("Done"));
      await tester.pumpAndSettle();
      expect(edits.single, {"op": "title", "title": ""});
    },
  );

  for (final action in ["Done", "action key", "hide keyboard", "discard"]) {
    testWidgets("Title previews the cover and header and closes on $action", (
      tester,
    ) async {
      final deck = _Deck();
      deck.doc.pages.first["top"] = deck.doc.title;
      final edits = <Json>[];
      var closed = 0;
      final zoom = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 300),
      );
      addTearDown(zoom.dispose);
      await _showEditor(
        tester,
        (i, change) {
          expect(i, 0);
          edits.add(change);
        },
        progress: zoom,
        initialPage: 0,
        editingTitle: true,
        fixture: deck,
        onClose: () => closed++,
      );
      zoom.forward();
      await tester.pumpAndSettle();
      await keyboard(tester, 300);
      expect(tester.widget<TextField>(field).controller!.text, "Lisbon");
      expect(find.byType(TextFormField), findsNothing);
      expect(find.text("Long captions print smaller."), findsNothing);
      await tester.enterText(field, "  Lisboa  ");
      await tester.pump();
      expect(
        find.descendant(
          of: find.byType(EditorHeader),
          matching: find.text("Lisboa"),
        ),
        findsOneWidget,
      );
      expect(ink(tester).field, "top");
      expect(ink(tester).text.text.trim(), "Lisboa");
      expect(deck.doc.title, "Lisbon");
      switch (action) {
        case "Done":
          await tester.tap(find.text("Done"));
        case "action key":
          await tester.testTextInput.receiveAction(TextInputAction.done);
        case "discard":
          await tester.tap(find.byTooltip("Discard"));
        case "hide keyboard":
          break;
      }
      await keyboard(tester, 0);
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      expect(closed, 1);
      if (action == "discard") {
        expect(edits, isEmpty);
        expect(deck.doc.title, "Lisbon");
      } else {
        expect(edits.single, {"op": "title", "title": "Lisboa"});
        expect(deck.doc.title, "Lisboa");
      }
      expect(deck.doc.pages.first["top"], deck.doc.title);
    });
  }

  testWidgets("Title leaves a separately edited cover alone", (tester) async {
    final deck = _Deck();
    deck.doc.book["custom_cover_title"] = true;
    deck.doc.pages.first["top"] = "Independent";
    final edits = <Json>[];
    await _showEditor(
      tester,
      (_, change) => edits.add(change),
      initialPage: 0,
      editingTitle: true,
      fixture: deck,
    );
    await tester.enterText(field, "Spine");
    await tester.pump();
    expect(ink(tester).field, isNull);
    expect(
      find.descendant(
        of: find.byType(EditorHeader),
        matching: find.text("Spine"),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text("Done"));
    await tester.pumpAndSettle();
    expect(edits.single, {"op": "title", "title": "Spine"});
    expect(deck.doc.pages.first["top"], "Independent");
  });

  testWidgets(
    "centre text grows to three lines and commits with the action key",
    (tester) async {
      final edits = <Json>[];
      await _showEditor(
        tester,
        (_, change) => edits.add(change),
        initialPage: 3,
      );
      final normal = tester.getRect(target);
      await tester.tap(find.text("Add text"));
      await tester.pumpAndSettle();
      await keyboard(tester, 330);
      final input = tester.widget<TextField>(field);
      expect(input.minLines, 1);
      expect(input.maxLines, 3);
      final one = tester.getSize(field).height;
      await tester.enterText(field, "one\ntwo\nthree");
      await tester.pump();
      final three = tester.getSize(field).height;
      expect(three, greaterThan(one));
      final warning = find.text("Long captions print smaller.");
      expect(warning, findsNothing);
      await tester.enterText(field, "line\n" * 40);
      await tester.pump();
      expect(warning, findsOneWidget);
      const message = "one\ntwo\nthree\nfour";
      await tester.enterText(field, message);
      await tester.pump();
      expect(tester.getSize(field).height, three);
      expect(tester.getRect(target), normal);
      expect(ink(tester).text.text, message);
      expect(warning, findsNothing);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await keyboard(tester, 0);
      await tester.pumpAndSettle();
      expect(edits.single["center"], message);
      expect(field, findsNothing);
      expect(tester.getRect(target), normal);
    },
  );

  testWidgets(
    "landscape page lands between the rail and scrollable layout choices",
    (tester) async {
      final deck = _Deck();
      final choices = deck.doc.layouts;
      for (var i = 2; i <= 12; i++) {
        choices.add({...choices[3], "key": "pair-$i"});
      }
      final zoom = AnimationController(vsync: tester);
      addTearDown(zoom.dispose);
      final edits = <Json>[];
      await _showEditor(
        tester,
        (_, change) => edits.add(change),
        fixture: deck,
        progress: zoom,
      );
      tester.view.physicalSize = const Size(832, 384);
      const padding = FakeViewPadding(left: 24, top: 24, right: 48, bottom: 16);
      tester.view.viewPadding = padding;
      tester.view.padding = padding;
      const safe = Rect.fromLTRB(24, 24, 784, 368);
      await tester.pumpAndSettle();
      zoom.value = .9999;
      await tester.pump();
      final landing = tester.getRect(find.byType(RawImage));
      zoom.value = 1;
      await tester.pumpAndSettle();
      final page = tester.getRect(target);
      expect((landing.center - page.center).distance, lessThan(.1));
      expect(landing.width, closeTo(page.width, .1));
      expect(page.size, const Size.square(328));
      expect(find.byType(PageImage), findsNothing);
      expect(find.text("Page 4 · Lisbon", findRichText: true), findsOneWidget);
      expect(find.text("Crop"), findsNothing);
      final first = scaledFrame(
        deck.doc.frames(4).first,
        page.width,
      ).shift(page.topLeft);
      expect(addCaption, findsNWidgets(2));
      for (final text in tester.renderObjectList<RenderBox>(addCaption)) {
        expect(
          (text.localToGlobal(Offset.zero) & text.size).overlaps(first),
          isFalse,
        );
      }
      await tester.tapAt(first.center);
      await tester.pumpAndSettle();
      expect(tester.getRect(target), page);
      final parts = [
        find.byType(EditorHeader),
        target,
        find.byType(EditorTitle),
        find.byType(PageLayouts),
        find.byType(EditorBar).first,
        find.byType(EditorBar).last,
      ];
      for (final (i, part) in parts.indexed) {
        final bounds = tester.getRect(part);
        expect(bounds.intersect(safe), bounds);
        for (final other in parts.skip(i + 1)) {
          expect(
            bounds.overlaps(tester.getRect(other)),
            isFalse,
            reason: "$part and $other",
          );
        }
      }
      for (final finder in [
        for (final label in ["Back", "Undo", "Redo"]) find.byTooltip(label),
        for (final label in [
          "Crop",
          "Replace",
          "Rotate",
          "Remove",
          "Add photo",
          "Caption",
          "Shuffle",
          "Page",
        ])
          find.ancestor(
            of: find.text(label),
            matching: find.byType(EditorTool),
          ),
      ]) {
        final bounds = tester.getRect(finder);
        expect(bounds.shortestSide, greaterThanOrEqualTo(44));
        expect(bounds.intersect(safe), bounds);
      }
      for (var i = 1; i <= 12; i++) {
        final item = find.bySemanticsLabel("Layout $i");
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        expect(tester.getSize(item), const Size.square(64));
        await tester.tap(item);
        expect(edits.last["key"], i == 1 ? "pair" : "pair-$i");
      }
      await tester.drag(target, const Offset(300, 0));
      await tester.pumpAndSettle();
      expect(find.text("Page 3 · Lisbon", findRichText: true), findsOneWidget);
      expect(find.text("Crop"), findsNothing);
    },
  );

  testWidgets(
    "landscape take-out target stays clear of the page and does not auto-turn",
    (tester) async {
      final edits = <Json>[];
      await _showEditor(tester, (_, change) => edits.add(change));
      tester.view.physicalSize = const Size(832, 384);
      tester.view.padding = const FakeViewPadding(right: 48);
      await tester.pumpAndSettle();
      final page = tester.getRect(target);
      final start = page.centerLeft + Offset(page.width * .25, 0);
      for (final remove in [false, true]) {
        final gesture = await tester.startGesture(start);
        await tester.pump(const Duration(milliseconds: 550));
        await tester.pump();
        final out = tester.getRect(
          find.text("Drop here to take it out of the book"),
        );
        expect(out.left, greaterThan(page.right));
        expect(out.right, lessThanOrEqualTo(784));
        await gesture.moveTo(
          remove ? out.center : Offset(start.dx, page.bottom - 80),
        );
        await tester.pump(const Duration(milliseconds: 600));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(
          find.text("Page 4 · Lisbon", findRichText: true),
          findsOneWidget,
        );
        expect(
          edits,
          remove
              ? [
                  {"op": "remove", "slot": 0},
                ]
              : isEmpty,
        );
      }
    },
  );

  testWidgets(
    "landscape crop and selection survive rotation without moving the page",
    (tester) async {
      await _showEditor(tester, (_, _) {});
      final position = tester.getRect(target);
      await tester.tapAt(position.centerLeft + Offset(position.width * .25, 0));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(832, 384);
      await tester.pumpAndSettle();
      final page = tester.getRect(target);
      await tester.tap(find.text("Crop"));
      await tester.pumpAndSettle();
      final crop = find.byType(InlineCrop);
      final state = tester.state(crop);
      expect(tester.getRect(find.byType(PageView)), page);
      for (final label in ["Reset", "Done"]) {
        final button = find.ancestor(
          of: find.text(label),
          matching: find.byType(ButtonComponent),
        );
        expect(tester.getTopLeft(button).dx, greaterThan(page.right));
        expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
      }
      final photo = find.descendant(of: crop, matching: find.byType(RawImage));
      await tester.drag(photo, const Offset(36, 0));
      await tester.pumpAndSettle();
      final moved = tester.getRect(photo);
      for (final size in [const Size(384, 832), const Size(832, 384)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(tester.state(crop), same(state));
      }
      expect(tester.getRect(photo), moved);
      await tester.tap(find.text("Reset"));
      await tester.pumpAndSettle();
      expect(tester.getRect(photo), isNot(moved));
      await tester.tap(find.byTooltip("Back"));
      await tester.pumpAndSettle();
      expect(tester.getRect(target), page);
      expect(find.text("Crop"), findsOneWidget);
    },
  );

  testWidgets("landscape full bleed keeps caption entry off the photo", (
    tester,
  ) async {
    final deck = _Deck();
    deck.doc.pages[2]["layout"] = "1-full";
    await _showEditor(tester, (_, _) {}, initialPage: 2, fixture: deck);
    tester.view.physicalSize = const Size(832, 384);
    await tester.pumpAndSettle();
    expect(addCaption, findsNothing);
    await tester.tap(find.text("Caption"));
    await tester.pumpAndSettle();
    expect(ink(tester).field, "top");
    await tester.ensureVisible(addCaption);
    await tester.pumpAndSettle();
    await tester.tap(addCaption);
    await tester.pumpAndSettle();
    expect(ink(tester).field, "bottom");
  });

  testWidgets("landscape keeps the bar and active line above the keyboard", (
    tester,
  ) async {
    await _showEditor(tester, (_, _) {});
    tester.view.physicalSize = const Size(832, 384);
    await tester.pumpAndSettle();
    final normal = tester.getRect(target);
    final back = tester.getRect(find.byTooltip("Back"));
    await tester.tap(addCaption.last);
    await tester.pumpAndSettle();
    await keyboard(tester, 200);
    expect(tester.getRect(find.byTooltip("Back")), back);
    final rect = tester.getRect(target);
    expect(rect.size, normal.size);
    final area = tester.getRect(bar);
    expect(area.bottom, 184);
    expect(area.top, greaterThanOrEqualTo(0));
    expect(
      rect.top + rect.height * .95,
      inInclusiveRange(normal.top, area.top),
    );
    expect(tester.getBottomLeft(field).dy + 22, lessThanOrEqualTo(area.bottom));
    final viewport = find
        .ancestor(of: target, matching: find.byType(ClipRect))
        .last;
    expect(tester.getTopLeft(viewport).dy, normal.top);
    for (final item in [find.byTooltip("Discard"), field, find.text("Done")]) {
      expect(tester.getTopLeft(item).dy, greaterThanOrEqualTo(area.top));
      expect(tester.getBottomRight(item).dy, lessThanOrEqualTo(area.bottom));
    }
    await tester.enterText(field, "East");
    await tester.dragFrom(
      Offset(rect.center.dx, (area.top + normal.top) / 2),
      const Offset(0, 300),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(bar), area);
    expect(addCaption.hitTestable(), findsOneWidget);
    await tester.tap(addCaption);
    await tester.pumpAndSettle();
    expect(ink(tester).field, "top");
    expect(ink(tester).doc.pages[4]["bottom"], "East");
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.text("Done"));
    await keyboard(tester, 0);
    await tester.pumpAndSettle();
    expect(tester.getRect(target), normal);
  });

  testWidgets(
    "a tall keyboard covers the landscape page without shrinking it or the title controls",
    (tester) async {
      await _showEditor(tester, (_, _) {}, initialPage: 0, editingTitle: true);
      tester.view.physicalSize = const Size(760, 316);
      await tester.pumpAndSettle();
      final page = tester.getRect(find.byType(PageView));
      for (final space in [96.0, 80.0, 64.0]) {
        await keyboard(tester, 316 - space);
        for (final title in ["Lisbon", "Lisbon🎉", "West" * 30]) {
          await tester.enterText(field, title);
          await tester.pump();
          final bounds = tester.getRect(bar);
          expect(tester.getRect(find.byType(PageView)), page);
          expect(page.width, 300);
          expect(
            tester.getSize(find.byTooltip("Discard")).shortestSide,
            greaterThanOrEqualTo(44),
          );
          expect(bounds.bottom, closeTo(space, .01));
          expect(tester.getRect(find.text("Done")).height, greaterThan(10));
          expect(find.text("Done").hitTestable(), findsOneWidget);
          expect(find.byTooltip("Discard").hitTestable(), findsOneWidget);
          for (final item in [
            field,
            find.byTooltip("Discard"),
            find.text("Done"),
          ]) {
            expect(
              tester.getTopLeft(item).dy,
              greaterThanOrEqualTo(bounds.top),
            );
            expect(
              tester.getBottomRight(item).dy,
              lessThanOrEqualTo(bounds.bottom),
            );
          }
        }
      }
      await tester.tap(find.byTooltip("Discard"));
      await keyboard(tester, 0);
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
    },
  );

  testWidgets("Done keeps the crop visible until the edited page is ready", (
    tester,
  ) async {
    final deck = _Deck();
    final edits = <Json>[];
    await _showEditor(tester, (_, change) => edits.add(change), fixture: deck);
    final rect = tester.getRect(find.byType(PageTargets));
    await tester.tapAt(rect.centerLeft + Offset(rect.width * .25, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Crop"));
    await tester.pumpAndSettle();
    final crop = find.byType(InlineCrop);
    final photo = find.descendant(of: crop, matching: find.byType(RawImage));
    await tester.drag(photo, const Offset(36, 0));
    await tester.pumpAndSettle();
    final moved = tester.getRect(photo);
    await tester.tap(find.text("Done"));
    await tester.pump(const Duration(milliseconds: 200));
    expect(edits.single["op"], "crop");
    expect((edits.single["crop"] as Json)["x"], greaterThan(0));
    expect(tester.getRect(photo), moved);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(crop, findsOneWidget);
    deck.refreshed.complete();
    await tester.pumpAndSettle();
    expect(crop, findsNothing);
    expect(find.text("Crop"), findsOneWidget);
  });

  testWidgets("crop shows both sides of a spread in a single frame", (
    tester,
  ) async {
    final doc = _book();
    await tester.pumpWidget(
      _app(
        Center(
          child: InlineCrop(
            frame: doc.frames(7).single,
            edge: 300,
            slot: doc.slots(7).single,
            loadImage: () async => null,
            onDone: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSize(
        find
            .descendant(
              of: find.byType(InlineCrop),
              matching: find.byType(Stack),
            )
            .first,
      ),
      const Size(300, 150),
    );
  });

  testWidgets("in-place crop clamps movement to the frame and resets", (
    tester,
  ) async {
    final image = ui.PictureRecorder();
    Canvas(image).drawColor(Colors.blue, BlendMode.src);
    final picture = image.endRecording();
    final photo = picture.toImageSync(200, 100);
    picture.dispose();
    final crops = <Json>[];
    await tester.pumpWidget(
      _app(
        Center(
          child: InlineCrop(
            frame: const Rect.fromLTWH(0, 0, 100, 100),
            edge: 200,
            slot: _book().slots(2).single,
            loadImage: () async => photo,
            onDone: (value) async => crops.add(value),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final center = tester.getCenter(find.byType(RawImage));
    await tester.drag(find.byType(RawImage), const Offset(160, 100));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Done"));
    await tester.pumpAndSettle();
    expect(crops.single, {"zoom": 1, "x": .5, "y": 0});
    final left = await tester.startGesture(center - const Offset(10, 0));
    final right = await tester.startGesture(center + const Offset(10, 0));
    await left.moveBy(const Offset(-25, 0));
    await right.moveBy(const Offset(25, 0));
    await left.moveBy(const Offset(-170, 0));
    await right.moveBy(const Offset(170, 0));
    await tester.pump();
    await left.up();
    await right.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text("Done"));
    expect(crops.last["zoom"], 4);
    await tester.pumpAndSettle();
    await tester.tap(find.text("Reset"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Done"));
    expect(crops.last, {"zoom": 1, "x": 0, "y": 0});
  });
}
