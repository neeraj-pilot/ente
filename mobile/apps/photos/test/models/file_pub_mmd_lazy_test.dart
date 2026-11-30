import "package:flutter_test/flutter_test.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/metadata/file_magic.dart";

void main() {
  test(
    "EnteFile metadata getters avoid decoding JSON when keys are absent",
    () {
      // Non-JSON marker proves jsonDecode is skipped when keys are absent.
      final file = EnteFile()
        ..title = "IMG_0001.jpg"
        ..pubMmdEncodedJson = '{"w":4032,"h":3024, NOT_DECODED}';

      expect(file.displayName, "IMG_0001.jpg");
      expect(file.caption, isNull);
      expect(file.uploaderName, isNull);
      expect(file.cameraMake, isNull);
      expect(file.cameraModel, isNull);
    },
  );

  test("EnteFile metadata getters decode and return values when keys exist", () {
    final file = EnteFile()
      ..title = "IMG_0001.jpg"
      ..pubMmdEncodedJson =
          '{"editedName":"sunset.jpg","caption":"beach","uploaderName":"Alice","cameraMake":"Apple","cameraModel":"iPhone 15","w":100,"h":200}';

    expect(file.displayName, "sunset.jpg");
    expect(file.caption, "beach");
    expect(file.uploaderName, "Alice");
    expect(file.cameraMake, "Apple");
    expect(file.cameraModel, "iPhone 15");
    expect(file.width, 100);
    expect(file.height, 200);
  });

  test("PubMagicMetadata.fromEncodedJson fast-paths empty JSON", () {
    final empty = PubMagicMetadata.fromEncodedJson("{}");
    final blank = PubMagicMetadata.fromEncodedJson("");
    expect(empty.caption, isNull);
    expect(blank.editedName, isNull);
  });
}
