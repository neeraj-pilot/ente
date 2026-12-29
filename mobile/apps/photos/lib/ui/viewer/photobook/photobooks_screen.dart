import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/viewer/photobook/editor.dart";
import "package:photos/ui/viewer/photobook/photobook_accent.dart";
import "package:photos/ui/viewer/photobook/photobook_catalog.dart";
import "package:photos/ui/viewer/photobook/photobook_hint_card.dart";
import "package:photos/ui/viewer/photobook/photobook_shelf.dart";
import "package:photos/ui/viewer/photobook/photobook_tile.dart";

enum _View { all, trips, years, albums }

const _columns = 3;
const _columnGap = 17.0;
const _shelfLength = 6;
const _shelfGap = 10.0;
const _chipLabelStyle = TextStyles.bodyBold;
const _chipPadding = EdgeInsets.symmetric(horizontal: 14, vertical: 10);
const _pinnedGap = 10.0;
const _belowChips = 14 - _pinnedGap;

class PhotobooksScreen extends StatefulWidget {
  const PhotobooksScreen({super.key});

  @override
  State<PhotobooksScreen> createState() => _PhotobooksScreenState();
}

class _PhotobooksScreenState extends State<PhotobooksScreen> {
  final _scrollController = ScrollController();
  _View _view = _View.all;
  List<Photobook>? _albums;
  List<PhotobookTripYear>? _tripYears;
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
      unawaited(_load(loadTripBooks(strings), (years) => _tripYears = years));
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

  StringsLocalizations get _strings => context.strings;
  bool get _findingTrips => inAppPhotobook && _tripYears == null;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isLoading = _albums == null || (inAppPhotobook && _years == null);
    final hasYears = _years?.isNotEmpty ?? false;
    final views = [
      _View.all,
      if (_findingTrips || (_tripYears?.isNotEmpty ?? false) || hasYears)
        _View.trips,
      if (hasYears) _View.years,
      if (_albums?.isNotEmpty ?? false) _View.albums,
    ];
    final view = views.contains(_view) ? _view : _View.all;
    final hasNothing = views.length == 1;

    return Scaffold(
      backgroundColor: context.componentColors.backgroundBase,
      body: AppBarComponent(
        title: _strings.photobooks,
        subtitle: _strings.photobooksSubtitle,
        controller: _scrollController,
        bottom: hasNothing ? null : _chips(views, view),
        slivers: [
          SliverSafeArea(
            top: false,
            sliver: SliverPadding(
              padding: const EdgeInsets.only(bottom: Spacing.xxl),
              sliver: SliverMainAxisGroup(
                slivers: hasNothing
                    ? [if (!isLoading) _box(_noPhotosCard(), top: 0)]
                    : switch (view) {
                        _View.all => _all(views),
                        _View.trips => _trips(),
                        _View.years => _books(
                          _strings.photobookYearsNote,
                          _years!,
                        ),
                        _View.albums => _books(
                          _strings.photobookAlbumsNote,
                          _albums!,
                        ),
                      },
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _show(_View view) {
    setState(() => _view = view);
    _scrollController.jumpTo(0);
  }

  PreferredSizeWidget _chips(List<_View> views, _View selected) {
    final height = FilterChipComponent.heightForTextScale(
      context,
      textStyle: _chipLabelStyle,
      verticalPadding: _chipPadding.vertical,
    );
    return PreferredSize(
      preferredSize: Size.fromHeight(height + _pinnedGap),
      child: Align(
        alignment: Alignment.topLeft,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
          child: Row(
            spacing: Spacing.sm,
            children: [
              for (final view in views)
                FilterChipComponent(
                  label: _label(view),
                  labelStyle: _chipLabelStyle,
                  padding: _chipPadding,
                  state: view == selected
                      ? FilterChipComponentState.selected
                      : FilterChipComponentState.unselected,
                  showSelectedTrailing: false,
                  onChanged: (_) => _show(view),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _label(_View view) {
    return switch (view) {
      _View.all => _strings.all,
      _View.trips => _strings.photobookTrips,
      _View.years => _strings.photobookYears,
      _View.albums => _strings.albums,
    };
  }

  List<Widget> _all(List<_View> views) {
    final shelves = [
      if (views.contains(_View.trips)) _tripsSection(),
      if (views.contains(_View.years)) _shelf(_View.years, _years!),
      if (views.contains(_View.albums)) _shelf(_View.albums, _albums!),
    ];
    return [
      for (final (index, shelf) in shelves.indexed)
        SliverPadding(
          padding: EdgeInsets.only(top: index == 0 ? 0 : _shelfGap),
          sliver: SliverToBoxAdapter(child: shelf),
        ),
    ];
  }

  Widget _tripsSection() {
    if (_findingTrips) {
      return PhotobookShelf(
        title: _strings.photobookTrips,
        trailing: _tripProgress(),
        tiles: _placeholders(),
      );
    }
    if (_tripYears!.isEmpty) {
      return Column(
        children: [
          PhotobookSectionHeader(title: _strings.photobookTrips),
          Padding(padding: _pagePadding(0), child: _noTripsCard()),
        ],
      );
    }
    return _shelf(_View.trips, _tripYears!.expand((year) => year.trips));
  }

  List<Widget> _books(String note, List<Photobook> books) => [
    _note(note, top: _belowChips),
    _grid(_tiles(books), top: Spacing.lg),
  ];

  List<Widget> _trips() {
    if (_findingTrips) {
      return [
        _box(_tripProgress(), top: _belowChips),
        _grid(_placeholders(), top: Spacing.lg),
      ];
    }
    if (_tripYears!.isEmpty) {
      return [_box(_noTripsCard(), top: _belowChips)];
    }
    return [
      _note(_strings.photobookTripsNote, top: _belowChips),
      for (final (index, year) in _tripYears!.indexed) ...[
        _note(year.label, top: index == 0 ? Spacing.lg : Spacing.xxl),
        _grid(_tiles(year.trips), top: 10),
      ],
    ];
  }

  Widget _shelf(_View view, Iterable<Photobook> books) {
    return PhotobookShelf(
      title: _label(view),
      trailing: _seeAll(view),
      tiles: _tiles(books.take(_shelfLength)),
    );
  }

  Widget _seeAll(_View view) => Semantics(
    button: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _show(view),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          Spacing.lg,
          Spacing.md,
          0,
          Spacing.md,
        ),
        child: Text(
          _strings.seeAll,
          style: TextStyles.body.copyWith(color: photobookAccentText(context)),
        ),
      ),
    ),
  );

  Widget _tripProgress() => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: Spacing.sm,
    children: [
      const LoadingComponent(size: LoadingComponentSize.small),
      Flexible(
        child: Text(
          _strings.photobookFindingTrips,
          style: TextStyles.mini.copyWith(
            color: context.componentColors.textLight,
          ),
        ),
      ),
    ],
  );

  List<Widget> _placeholders() {
    return List.filled(_shelfLength, const PhotobookTilePlaceholder());
  }

  List<Widget> _tiles(Iterable<Photobook> books) {
    return [
      for (final book in books)
        PhotobookTile(book: book, onTap: () => book.open(context)),
    ];
  }

  Widget _noTripsCard() {
    return PhotobookHintCard(
      icon: HugeIcons.strokeRoundedLocation01,
      title: _strings.photobookNoTripsTitle,
      message: _strings.photobookNoTripsMessage,
    );
  }

  Widget _noPhotosCard() {
    return PhotobookHintCard(
      icon: HugeIcons.strokeRoundedImage01,
      title: _strings.photobookNoPhotosTitle,
      message: _strings.photobookNoPhotosMessage,
    );
  }

  Widget _note(String text, {required double top}) {
    return _box(
      Text(
        text,
        style: TextStyles.mini.copyWith(
          color: context.componentColors.textLight,
        ),
      ),
      top: top,
    );
  }

  Widget _grid(List<Widget> tiles, {required double top}) {
    return SliverPadding(
      padding: _pagePadding(top),
      sliver: SliverList.separated(
        itemCount: (tiles.length / _columns).ceil(),
        separatorBuilder: (_, _) => const SizedBox(height: Spacing.xl),
        itemBuilder: (_, row) {
          final first = row * _columns;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: _columnGap,
            children: [
              for (var index = first; index < first + _columns; index++)
                Expanded(
                  child: index < tiles.length ? tiles[index] : const SizedBox(),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _box(Widget child, {required double top}) {
    return SliverPadding(
      padding: _pagePadding(top),
      sliver: SliverToBoxAdapter(child: child),
    );
  }

  EdgeInsets _pagePadding(double top) {
    return EdgeInsets.fromLTRB(Spacing.lg, top, Spacing.lg, 0);
  }
}
