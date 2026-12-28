import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/photobook_gift_card.dart";
import "package:photos/ui/viewer/photobook/photobook_grid.dart";
import "package:photos/ui/viewer/photobook/photobook_hint_card.dart";
import "package:photos/ui/viewer/photobook/photobook_models.dart";
import "package:photos/ui/viewer/photobook/photobook_shelf.dart";
import "package:photos/ui/viewer/photobook/photobook_strings.dart";
import "package:photos/ui/viewer/photobook/photobook_tile.dart";

enum _View { all, trips, years, albums, gifts }

const _shelfLength = 6;
const _shelfGap = 10.0;
const _chipLabelStyle = TextStyles.bodyBold;
const _chipPadding = EdgeInsets.symmetric(horizontal: 14, vertical: 10);
const _pinnedGap = 10.0;
const _belowChips = 14 - _pinnedGap;

class PhotobooksPage extends StatefulWidget {
  const PhotobooksPage({
    super.key,
    required this.catalog,
    required this.strings,
    required this.onOpen,
    this.isFindingTrips = false,
  });

  final PhotobookCatalog? catalog;
  final PhotobookStrings strings;
  final ValueChanged<Photobook> onOpen;
  final bool isFindingTrips;

  @override
  State<PhotobooksPage> createState() => _PhotobooksPageState();
}

class _PhotobooksPageState extends State<PhotobooksPage> {
  final _scrollController = ScrollController();
  _View _view = _View.all;

  PhotobookCatalog get _catalog => widget.catalog!;
  PhotobookStrings get _strings => widget.strings;

  List<_View> get _views => [
    _View.all,
    if (widget.isFindingTrips ||
        _catalog.tripYears.isNotEmpty ||
        _catalog.years.isNotEmpty)
      _View.trips,
    if (_catalog.years.isNotEmpty) _View.years,
    if (_catalog.albums.isNotEmpty) _View.albums,
    if (_catalog.gifts.isNotEmpty) _View.gifts,
  ];

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isLoading = widget.catalog == null;
    final views = isLoading ? const [_View.all] : _views;
    final view = views.contains(_view) ? _view : _View.all;
    final hasNothing = views.length == 1;

    return Scaffold(
      backgroundColor: context.componentColors.backgroundBase,
      body: AppBarComponent(
        title: _strings.title,
        subtitle: _strings.subtitle,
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
                        _View.years => [
                          _note(_strings.yearsNote, top: _belowChips),
                          _grid(_tiles(_catalog.years), top: Spacing.lg),
                        ],
                        _View.albums => [
                          _note(_strings.albumsNote, top: _belowChips),
                          _grid(_tiles(_catalog.albums), top: Spacing.lg),
                        ],
                        _View.gifts => _gifts(),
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
      _View.trips => _strings.trips,
      _View.years => _strings.years,
      _View.albums => _strings.albums,
      _View.gifts => _strings.gifts,
    };
  }

  List<Widget> _all(List<_View> views) {
    final hasGift = views.contains(_View.gifts);
    final shelves = [
      if (views.contains(_View.trips)) _tripsSection(),
      if (views.contains(_View.years)) _shelf(_View.years, _catalog.years),
      if (views.contains(_View.albums)) _shelf(_View.albums, _catalog.albums),
    ];
    return [
      if (hasGift) _box(_giftCard(_catalog.gifts.first), top: _belowChips),
      for (final (index, shelf) in shelves.indexed)
        _section(shelf, top: index == 0 && !hasGift ? 0 : _shelfGap),
    ];
  }

  Widget _tripsSection() {
    if (widget.isFindingTrips) {
      return PhotobookShelf(
        title: _strings.trips,
        trailing: PhotobookFindingTrips(label: _strings.findingTrips),
        tiles: _placeholders(),
      );
    }
    if (_catalog.tripYears.isEmpty) {
      return Column(
        children: [
          PhotobookSectionHeader(title: _strings.trips),
          Padding(padding: _pagePadding(0), child: _noTripsCard()),
        ],
      );
    }
    return _shelf(_View.trips, _catalog.tripYears.expand((year) => year.trips));
  }

  List<Widget> _trips() {
    if (widget.isFindingTrips) {
      return [
        _box(
          PhotobookFindingTrips(label: _strings.findingTrips),
          top: _belowChips,
        ),
        _grid(_placeholders(), top: Spacing.lg),
      ];
    }
    if (_catalog.tripYears.isEmpty) {
      return [_box(_noTripsCard(), top: _belowChips)];
    }
    return [
      _note(_strings.tripsNote, top: _belowChips),
      for (final (index, year) in _catalog.tripYears.indexed) ...[
        _note(year.label, top: index == 0 ? Spacing.lg : Spacing.xxl),
        _grid(_tiles(year.trips), top: 10),
      ],
    ];
  }

  List<Widget> _gifts() {
    return [
      _note(_strings.giftsNote, top: _belowChips),
      for (final (index, gift) in _catalog.gifts.indexed)
        _box(_giftCard(gift), top: index == 0 ? Spacing.lg : Spacing.sm),
      _note(_strings.setBirthdayNote, top: Spacing.lg),
    ];
  }

  Widget _shelf(_View view, Iterable<Photobook> books) {
    return PhotobookShelf(
      title: _label(view),
      trailing: PhotobookSeeAllButton(
        label: _strings.seeAll,
        onTap: () => _show(view),
      ),
      tiles: _tiles(books.take(_shelfLength)),
    );
  }

  List<Widget> _placeholders() {
    return List.filled(_shelfLength, const PhotobookTilePlaceholder());
  }

  List<Widget> _tiles(Iterable<Photobook> books) {
    return [
      for (final book in books)
        PhotobookTile(book: book, onTap: () => widget.onOpen(book)),
    ];
  }

  Widget _giftCard(Photobook gift) {
    return PhotobookGiftCard(
      label: _strings.giftIdea,
      gift: gift,
      onTap: () => widget.onOpen(gift),
    );
  }

  Widget _noTripsCard() {
    return PhotobookHintCard(
      icon: HugeIcons.strokeRoundedLocation01,
      title: _strings.noTripsTitle,
      message: _strings.noTripsMessage,
    );
  }

  Widget _noPhotosCard() {
    return PhotobookHintCard(
      icon: HugeIcons.strokeRoundedImage01,
      title: _strings.noPhotosTitle,
      message: _strings.noPhotosMessage,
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
      sliver: PhotobookSliverGrid(tiles: tiles),
    );
  }

  Widget _section(Widget child, {required double top}) {
    return SliverPadding(
      padding: EdgeInsets.only(top: top),
      sliver: SliverToBoxAdapter(child: child),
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
