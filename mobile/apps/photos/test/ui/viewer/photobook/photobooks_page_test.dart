import "package:ente_components/ente_components.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/photobook_hint_card.dart";
import "package:photos/ui/viewer/photobook/photobook_models.dart";
import "package:photos/ui/viewer/photobook/photobook_shelf.dart";
import "package:photos/ui/viewer/photobook/photobook_strings.dart";
import "package:photos/ui/viewer/photobook/photobook_tile.dart";
import "package:photos/ui/viewer/photobook/photobooks_page.dart";

void main() {
  testWidgets("shows only the title until the albums arrive", (tester) async {
    await _show(tester, null);
    expect(find.text("Photobooks"), findsWidgets);
    expect(find.byType(FilterChipComponent), findsNothing);
    expect(find.byType(PhotobookHintCard), findsNothing);

    await _show(tester, _catalog([]));
    expect(find.byType(PhotobookHintCard), findsOneWidget);
  });

  testWidgets("trips load beside albums and remain visible without years", (
    tester,
  ) async {
    final book = Photobook(
      title: "Rome",
      subtitle: "May 2026",
      cover: (_) => const SizedBox(),
    );
    final album = Photobook(
      title: "Family",
      subtitle: "5 photos",
      cover: (_) => const SizedBox(),
    );
    await _show(tester, _catalog([album]), isFindingTrips: true);
    expect(find.byType(PhotobookFindingTrips), findsOneWidget);
    expect(find.text("Family"), findsOneWidget);
    await _show(
      tester,
      PhotobookCatalog(
        tripYears: [
          PhotobookTripYear(label: "2026", trips: [book]),
        ],
        years: const [],
        albums: [album],
        gifts: const [],
      ),
    );
    expect(find.byType(PhotobookFindingTrips), findsNothing);
    expect(find.text("Rome"), findsOneWidget);
    await tester.tap(find.text("Trips").first);
    await tester.pumpAndSettle();
    expect(find.text("2026"), findsOneWidget);
    expect(find.text("Family"), findsNothing);
  });

  testWidgets("shows the albums shelf and opens the tapped album", (
    tester,
  ) async {
    final albums = [
      for (var i = 1; i <= 7; i++)
        Photobook(
          title: "Album $i",
          subtitle: "$i photos",
          cover: (_) => const SizedBox(),
        ),
    ];
    final opened = <Photobook>[];
    await _show(tester, _catalog(albums), onOpen: opened.add);

    expect(
      tester
          .widgetList<FilterChipComponent>(find.byType(FilterChipComponent))
          .map((chip) => chip.label),
      ["All", "Albums"],
    );
    expect(find.byType(PhotobookShelf), findsOneWidget);
    expect(find.byType(PhotobookTile), findsNWidgets(6));

    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final width in [360.0, 411.0, 720.0]) {
      tester.view.physicalSize = Size(width, 844);
      await tester.pumpAndSettle();
      final fourth = tester.getRect(find.byType(PhotobookTile).at(3));
      expect(width - fourth.left, closeTo(fourth.width / 3, .01));
    }
    await tester.tap(find.text("Album 2"));
    expect(opened, [albums[1]]);
  });
}

PhotobookCatalog _catalog(List<Photobook> albums) => PhotobookCatalog(
  tripYears: const [],
  years: const [],
  albums: albums,
  gifts: const [],
);

Future<void> _show(
  WidgetTester tester,
  PhotobookCatalog? catalog, {
  ValueChanged<Photobook>? onOpen,
  bool isFindingTrips = false,
}) => tester.pumpWidget(
  MaterialApp(
    theme: ComponentTheme.lightTheme(),
    home: PhotobooksPage(
      catalog: catalog,
      isFindingTrips: isFindingTrips,
      strings: _strings,
      onOpen: onOpen ?? (_) {},
    ),
  ),
);

const _strings = PhotobookStrings(
  title: "Photobooks",
  subtitle: "",
  all: "All",
  trips: "Trips",
  years: "Years",
  albums: "Albums",
  gifts: "Gifts",
  seeAll: "See all",
  giftIdea: "",
  tripsNote: "",
  yearsNote: "",
  albumsNote: "",
  giftsNote: "",
  setBirthdayNote: "",
  findingTrips: "",
  noTripsTitle: "",
  noTripsMessage: "",
  noPhotosTitle: "",
  noPhotosMessage: "",
);
