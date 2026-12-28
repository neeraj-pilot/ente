import "dart:async";

import "package:ente_strings/ente_strings.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/viewer/photobook/editor.dart";
import "package:photos/ui/viewer/photobook/photobook_catalog.dart";
import "package:photos/ui/viewer/photobook/photobook_models.dart";
import "package:photos/ui/viewer/photobook/photobook_strings.dart";
import "package:photos/ui/viewer/photobook/photobooks_page.dart";

class PhotobooksScreen extends StatefulWidget {
  const PhotobooksScreen({super.key});

  @override
  State<PhotobooksScreen> createState() => _PhotobooksScreenState();
}

class _PhotobooksScreenState extends State<PhotobooksScreen> {
  List<Photobook>? _albums;
  List<PhotobookTripYear>? _trips;
  List<Photobook>? _years;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(localSettings.markPhotobookOpened());
    final strings = context.strings;
    unawaited(_load(loadAlbumBooks(strings), (books) => _albums = books));
    if (inAppPhotobook) {
      unawaited(_load(loadYearBooks(strings), (books) => _years = books));
      unawaited(_load(loadTripBooks(strings), (years) => _trips = years));
    }
  }

  Future<void> _load<T>(
    Future<List<T>> request,
    void Function(List<T>) show,
  ) async {
    List<T> books;
    try {
      books = await request;
    } catch (error, stack) {
      Logger("Photobooks").warning("Could not load books", error, stack);
      books = [];
    }
    if (mounted) setState(() => show(books));
  }

  @override
  Widget build(BuildContext context) {
    final findingTrips = inAppPhotobook && _trips == null;
    final loading = _albums == null || (inAppPhotobook && _years == null);
    final catalog = PhotobookCatalog(
      tripYears: _trips ?? const [],
      years: _years ?? const [],
      albums: _albums ?? const [],
      gifts: const [],
    );
    final empty =
        catalog.tripYears.isEmpty &&
        catalog.years.isEmpty &&
        catalog.albums.isEmpty;
    return PhotobooksPage(
      catalog: loading && empty && !findingTrips ? null : catalog,
      strings: _strings(context.strings),
      isFindingTrips: findingTrips,
      onOpen: (book) => (book as CatalogPhotobook).open(context),
    );
  }
}

PhotobookStrings _strings(StringsLocalizations strings) {
  return PhotobookStrings(
    title: strings.photobooks,
    subtitle: strings.photobooksSubtitle,
    all: strings.all,
    trips: strings.photobookTrips,
    years: strings.photobookYears,
    albums: strings.albums,
    gifts: strings.photobookGifts,
    seeAll: strings.seeAll,
    giftIdea: strings.photobookGiftIdea,
    tripsNote: strings.photobookTripsNote,
    yearsNote: strings.photobookYearsNote,
    albumsNote: strings.photobookAlbumsNote,
    giftsNote: strings.photobookGiftsNote,
    setBirthdayNote: strings.photobookSetBirthdayNote,
    findingTrips: strings.photobookFindingTrips,
    noTripsTitle: strings.photobookNoTripsTitle,
    noTripsMessage: strings.photobookNoTripsMessage,
    noPhotosTitle: strings.photobookNoPhotosTitle,
    noPhotosMessage: strings.photobookNoPhotosMessage,
  );
}
