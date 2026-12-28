import "dart:io";

import "package:path/path.dart" as path;
import "package:synchronized/synchronized.dart";

class PhotobookDrafts {
  PhotobookDrafts(Directory support, this._currentUser)
    : _root = Directory(path.join(support.path, "photobooks"));

  final Directory _root;
  final int? Function() _currentUser;
  final _lock = Lock();

  File _file(int userID, String draftKey) {
    if (_currentUser() != userID) throw StateError("Photobook account changed");
    return File(path.join(_root.path, "$userID", "$draftKey.json"));
  }

  Future<String?> read(int userID, String draftKey) {
    return _lock.synchronized(() async {
      try {
        return await _file(userID, draftKey).readAsString();
      } on PathNotFoundException {
        return null;
      }
    });
  }

  Future<void> save(int userID, String draftKey, String json) {
    return _lock.synchronized(() async {
      final file = _file(userID, draftKey);
      await file.parent.create(recursive: true);
      final temp = File("${file.path}.tmp");
      try {
        await temp.writeAsString(json, flush: true);
        await temp.rename(file.path);
      } on FileSystemException {
        if (await temp.exists()) await temp.delete();
        rethrow;
      }
    });
  }

  Future<void> discard(int userID, String draftKey) {
    return _lock.synchronized(() async {
      final file = _file(userID, draftKey);
      if (await file.exists()) await file.delete();
    });
  }

  Future<void> clear() {
    return _lock.synchronized(() async {
      try {
        await _root.delete(recursive: true);
      } on PathNotFoundException {
        return;
      }
    });
  }
}
