import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photos/models/collection/collection.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/ui/viewer/photobook/album_deck.dart';
import 'package:photos/ui/viewer/photobook/crop.dart';
import 'package:photos/ui/viewer/photobook/deck.dart';
import 'package:photos/ui/viewer/photobook/print_book.dart';
import 'package:photos/ui/viewer/photobook/turn.dart';

const _pine = Color(0xff205846);
const _cream = Color(0xfff7f5ef);

const inAppPhotobook = bool.fromEnvironment("photobook-editor");

Future<void> openPhotobookEditor(
  BuildContext context,
  Collection album,
  List<EnteFile> files,
) async {
  final photos = <int, EnteFile>{
    for (final file in files)
      if (file.fileType == FileType.image ||
          file.fileType == FileType.livePhoto)
        ?file.uploadedFileID: file,
  };
  if (photos.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text("Add backed-up photos to make a book.")),
    );
    return;
  }
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (context) => Theme(
        data: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: _pine,
            primary: _pine,
            surface: _cream,
          ),
          scaffoldBackgroundColor: _cream,
        ),
        child: _Editor(album, photos),
      ),
    ),
  );
}

class _Editor extends StatefulWidget {
  const _Editor(this.album, this.photos);
  final Collection album;
  final Map<int, EnteFile> photos;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> with SingleTickerProviderStateMixin {
  late final deck = AlbumDeck(widget.album, widget.photos);
  final film = ScrollController();
  late final turn = TurnController(deck, this, select);
  bool ready = false, busy = false, preview = false;
  int selected = 0;
  Document get doc => deck.doc;

  @override
  void initState() {
    super.initState();
    unawaited(apply(deck.open));
  }

  @override
  void dispose() {
    turn.dispose();
    deck.dispose();
    film.dispose();
    super.dispose();
  }

  void message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  void select(int page) {
    if (!mounted) return;
    setState(() => selected = page);
    if (film.hasClients) {
      final pos = film.position;
      final x = (page * 66 + 43 - pos.viewportDimension / 2).clamp(
        0.0,
        pos.maxScrollExtent,
      );
      if ((x - pos.pixels).abs() > 1) {
        unawaited(
          film.animateTo(
            x,
            duration: const Duration(milliseconds: 190),
            curve: Curves.easeOut,
          ),
        );
      }
    }
  }

  Future<void> apply(Future<Document> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final next = await action();
      if (!mounted) return;
      final initial = !ready;
      deck.accept(next);
      ready = true;
      turn.jump(deck.center);
      select(next.focus);
      if (initial && next.focus != 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) => select(next.focus));
      }
    } on PlatformException catch (e) {
      message(e.message ?? e.code);
    } catch (_) {
      message(
        ready
            ? 'Couldn’t update this book.'
            : 'Couldn’t open this book. Try again.',
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> edit(Json change) => apply(() => deck.edit(selected, change));

  Future<void> title() async {
    var input = doc.title;
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Spine title'),
        content: TextFormField(
          initialValue: doc.title,
          autofocus: true,
          enableSuggestions: false,
          autocorrect: false,
          enableIMEPersonalizedLearning: false,
          maxLength: 150,
          decoration: const InputDecoration(
            hintText: 'Book spine title (optional)',
          ),
          onChanged: (v) => input = v,
          onFieldSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, input),
            child: const Text('Done'),
          ),
        ],
      ),
    );
    if (value == null || !mounted) return;
    await edit({'op': 'title', 'title': value});
  }

  Future<void> captions() async {
    final sheet = doc.pages[selected];
    final keys = doc.slots(selected).isEmpty ? ['center'] : ['top', 'bottom'];
    final values = {
      for (final k in ['top', 'center', 'bottom']) k: sheet[k] as String,
    };
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          0,
          24,
          MediaQuery.viewInsetsOf(ctx).bottom + 24,
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  doc.label(selected),
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                for (final key in keys)
                  TextFormField(
                    initialValue: values[key],
                    autofocus: key == keys.first,
                    decoration: InputDecoration(
                      labelText: switch (key) {
                        'top' => 'Top caption',
                        'bottom' => 'Bottom caption',
                        _ => 'Page text',
                      },
                    ),
                    maxLines: key == 'center' ? 4 : 1,
                    onChanged: (text) => values[key] = text,
                  ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Save captions'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (ok == true && mounted) await edit({'op': 'captions', ...values});
  }

  Future<int?> options(String title, List<String> items) =>
      showModalBottomSheet<int>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (ctx) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
                child: Text(title, style: Theme.of(ctx).textTheme.titleLarge),
              ),
              for (int i = 0; i < items.length; i++)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                  title: Text(items[i]),
                  onTap: () => Navigator.pop(ctx, i),
                ),
            ],
          ),
        ),
      );

  Future<void> layout() async {
    final count = doc.slots(selected).length;
    final allowed = doc.layouts
        .where(
          (l) =>
              (l['frames'] as List).length == count &&
              (l['cover_only'] == false || selected == 0),
        )
        .toList();
    final result = await showModalBottomSheet<Json>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: GridView.count(
          shrinkWrap: true,
          crossAxisCount: 3,
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 22),
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          children: [
            for (final item in allowed)
              Semantics(
                label: item['key'] as String,
                button: true,
                child: GestureDetector(
                  onTap: () => Navigator.pop(ctx, item),
                  child: Container(
                    color: Colors.white,
                    padding: const EdgeInsets.all(5),
                    child: LayoutBuilder(
                      builder: (ctx, box) => Stack(
                        children: [
                          for (final frame
                              in (item['frames'] as List).cast<Json>())
                            Positioned.fromRect(
                              rect: frameRect(frame, box.maxWidth / 100),
                              child: ColoredBox(
                                color:
                                    doc.pages[selected]['layout'] == item['key']
                                    ? _pine
                                    : const Color(0xffb5c3ba),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (result != null && mounted) {
      await edit({'op': 'layout', 'key': result['key']});
    }
  }

  Future<void> photo({String? action}) async {
    final slots = doc.slots(selected);
    final index = slots.length == 1
        ? 0
        : await options('Choose a photo', [
            for (int i = 0; i < slots.length; i++) 'Photo ${i + 1}',
          ]);
    if (index == null || !mounted) return;
    if (action != null) return edit({'op': action, 'slot': index});
    final slot = slots[index];
    final aspect = doc.frames(selected)[index].size.aspectRatio;
    final value = await Navigator.push<Json>(
      context,
      MaterialPageRoute(
        builder: (_) => CropScreen(
          loadImage: () => deck.cropImage(slot),
          slot: slot,
          aspect: aspect,
        ),
      ),
    );
    if (value != null && mounted) {
      await edit({'op': 'crop', 'slot': index, 'crop': value});
    }
  }

  Future<void> showPrint({required bool order}) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => Theme(
            data: Theme.of(context),
            child: PrintBook(deck: deck, order: order),
          ),
        ),
      );

  Future<void> menu() async {
    final captions = deck.captions;
    final actions = <String, VoidCallback>{
      'Order book': () => showPrint(order: true),
      'Export PDF': () => showPrint(order: false),
      'Spine title': title,
      if (captions.isNotEmpty)
        'Use photo captions': () async {
          if (await options('Fill empty captions on single-photo pages?', [
                    'Add captions',
                    'Cancel',
                  ]) ==
                  0 &&
              mounted) {
            await edit({'op': 'photoCaptions', 'captions': captions});
          }
        },
      if (doc.slots(selected).isNotEmpty) ...{
        'Rotate photo': () => photo(action: 'rotate'),
        'Remove photo': () => photo(action: 'remove'),
      },
      'Join or split spread': () => edit({'op': 'spread'}),
      'Insert page': () => edit({'op': 'insert', 'after': true, 'count': 1}),
      'Remove page': () => edit({'op': 'delete'}),
      'Regroup photos': () async {
        if (await options('Rebuild pages and clear page edits?', [
                  'Regroup',
                  'Cancel',
                ]) ==
                0 &&
            mounted) {
          await edit({'op': 'regroup'});
        }
      },
    };
    final item = await options('Book options', actions.keys.toList());
    if (mounted && item != null) actions.values.elementAt(item)();
  }

  Widget strip() => SizedBox(
    height: 83,
    child: ListView.builder(
      controller: film,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      itemExtent: 66,
      itemCount: doc.pages.length,
      itemBuilder: (context, i) => Semantics(
        label: doc.label(i),
        button: true,
        selected: selected == i,
        child: GestureDetector(
          onTap: () {
            turn.jump(doc.spread(i));
            select(i);
          },
          child: Column(
            children: [
              Container(
                height: 61,
                width: 61,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  border: Border.all(
                    color: selected == i ? _pine : Colors.transparent,
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: ColoredBox(
                  color: Colors.white,
                  child: ValueListenableBuilder(
                    valueListenable: deck.tile(i),
                    builder: (_, image, _) => RawImage(
                      image: image,
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.low,
                    ),
                  ),
                ),
              ),
              Text(
                i == 0
                    ? 'Front'
                    : i == doc.pages.length - 1
                    ? 'Back'
                    : '$i',
                style: TextStyle(
                  fontSize: 11,
                  color: selected == i ? _pine : Colors.black54,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (!ready) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: busy
              ? const CircularProgressIndicator()
              : FilledButton(
                  onPressed: () => apply(deck.open),
                  child: const Text('Retry'),
                ),
        ),
      );
    }
    final hasPhoto = doc.slots(selected).isNotEmpty;
    return Scaffold(
      body: SafeArea(
        child: AbsorbPointer(
          absorbing: busy,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 14, right: 6),
                child: Row(
                  children: [
                    if (Navigator.canPop(context)) const BackButton(),
                    Expanded(
                      child: InkWell(
                        onTap: title,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          child: Text(
                            doc.title.isEmpty
                                ? 'Spine title (optional)'
                                : doc.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: 'serif',
                              fontWeight: FontWeight.bold,
                              fontSize: doc.title.isEmpty ? 16 : 21,
                              color: doc.title.isEmpty ? Colors.black54 : _pine,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (!preview)
                      for (final redo in [false, true])
                        IconButton(
                          tooltip: redo ? 'Redo' : 'Undo',
                          icon: Icon(redo ? Icons.redo : Icons.undo),
                          onPressed: doc.data[redo ? 'redo' : 'undo'] == true
                              ? () => apply(
                                  () => deck.history(selected, redo: redo),
                                )
                              : null,
                        ),
                    IconButton(
                      tooltip: 'Book options',
                      onPressed: menu,
                      icon: const Icon(Icons.more_horiz),
                    ),
                  ],
                ),
              ),
              if (busy) const LinearProgressIndicator(),
              ValueListenableBuilder(
                valueListenable: deck.status,
                builder: (_, message, _) => message == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(message, textAlign: TextAlign.center),
                      ),
              ),
              Expanded(child: OpenBook(turn)),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: 'Previous',
                    onPressed: () => turn.step(-1),
                    icon: const Icon(Icons.chevron_left),
                  ),
                  SizedBox(
                    width: 145,
                    child: Text(
                      doc.label(selected),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontFamily: 'serif', fontSize: 19),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Next',
                    onPressed: () => turn.step(1),
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
              if (!preview) strip(),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Wrap(
                  alignment: WrapAlignment.spaceEvenly,
                  children: [
                    if (!preview) ...[
                      TextButton.icon(
                        onPressed:
                            hasPhoto && doc.pages[selected]['spread'] != true
                            ? layout
                            : null,
                        icon: const Icon(Icons.grid_view_outlined),
                        label: const Text('Layout'),
                      ),
                      TextButton.icon(
                        onPressed: captions,
                        icon: const Icon(Icons.title),
                        label: const Text('Text'),
                      ),
                      TextButton.icon(
                        onPressed: hasPhoto ? photo : null,
                        icon: const Icon(Icons.crop),
                        label: const Text('Crop'),
                      ),
                    ],
                    FilledButton(
                      onPressed: () => setState(() => preview = !preview),
                      child: Text(preview ? 'Edit' : 'Preview'),
                    ),
                    if (preview) ...[
                      TextButton.icon(
                        onPressed: () => showPrint(order: false),
                        icon: const Icon(Icons.picture_as_pdf_outlined),
                        label: const Text('PDF'),
                      ),
                      FilledButton.tonal(
                        onPressed: () => showPrint(order: true),
                        child: const Text('Order book'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
