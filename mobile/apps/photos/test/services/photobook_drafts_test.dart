import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:photos/services/photobook_drafts.dart";

void main() {
  test(
    "reopening and logout wait for pending saves and reject stale editors",
    () async {
      final support = await Directory.systemTemp.createTemp("photobook-");
      addTearDown(() => support.delete(recursive: true));
      int? user = 7;
      final drafts = PhotobookDrafts(support, () => user);
      const draft = '{"focus":3}';
      final firstSave = drafts.save(7, "1", draft);
      final reopened = drafts.read(7, "1");
      await firstSave;
      expect(await reopened, draft);

      final secondSave = drafts.save(7, "2", draft);
      user = null;
      await Future.wait([secondSave, drafts.clear()]);
      user = 8;
      await expectLater(drafts.save(7, "1", draft), throwsStateError);
      user = 7;
      expect(await drafts.read(7, "1"), isNull);
      expect(await drafts.read(7, "2"), isNull);
    },
  );
}
