import "dart:io";

import "package:path/path.dart" as path;
import "package:synchronized/synchronized.dart";

class PhotobookDrafts {
  PhotobookDrafts(Directory support, this._currentUser)
    : _root = Directory(path.join(support.path, "photobooks"));

  final Directory _root;
  final int? Function() _currentUser;
  final _lock = Lock();

  File _file(int userID, int albumID) {
    if (_currentUser() != userID) throw StateError("Photobook account changed");
    return File(path.join(_root.path, "$userID", "$albumID.json"));
  }

  Future<String?> read(int userID, int albumID) {
    return _lock.synchronized(() async {
      try {
        return await _file(userID, albumID).readAsString();
      } on PathNotFoundException {
        return null;
      }
    });
  }

  Future<void> save(int userID, int albumID, String json) {
    return _lock.synchronized(() async {
      final file = _file(userID, albumID);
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
