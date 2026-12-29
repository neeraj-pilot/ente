import "package:material_ui/material_ui.dart";
import "package:photos/models/collection/collection.dart";
import "package:photos/models/file/file.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/viewer/photobook/album_deck.dart";
import "package:photos/ui/viewer/photobook/editor.dart";
import "package:photos/ui/viewer/photobook/photobook_sheet.dart";

bool get canOpenPhotobook =>
    inAppPhotobook ||
    (flagService.photobook && endpointConfig.photobookOrigin != null);

Future<void> openPhotobook(
  BuildContext context,
  Collection album,
  List<EnteFile> files, {
  required int? coverID,
}) => inAppPhotobook
    ? openPhotobookEditor(
        context,
        BookSource(
          title: album.decryptedName ?? album.name ?? "",
          draftKey: album.id.toString(),
          coverID: coverID,
        ),
        files,
      )
    : showPhotobookSheet(
        context,
        album,
        endpointConfig.photobookOrigin!,
        files,
      );
