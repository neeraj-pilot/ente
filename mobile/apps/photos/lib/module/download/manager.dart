import "dart:async";
import "dart:io";

import "package:dio/dio.dart";
import "package:flutter/foundation.dart";
import "package:logging/logging.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/network/network.dart";

import "package:photos/module/download/file_url.dart";
import "package:photos/module/download/task.dart";
import "package:photos/utils/device_storage_error.dart";

class DownloadManager {
  final _logger = Logger('DownloadManager');
  static const int downloadChunkSize = 40 * 1024 * 1024;
  static const String noConnectionError = 'NO_CONNECTION';
  static const String notEnoughStorageError = 'NOT_ENOUGH_STORAGE';
  static const String unavailableError = 'UNAVAILABLE';
  static const String applePhotosUnsupportedResourceError =
      'APPLE_PHOTOS_UNSUPPORTED_RESOURCE';

  final Dio _dio;

  final Map<int, DownloadTask> _tasks = {};

  final Map<int, Completer<DownloadResult>> _completers = {};
  final Map<int, StreamController<DownloadTask>> _streams = {};
  final Map<int, CancelToken> _cancelTokens = {};
  final Map<int, int> _downloadStartTimes = {};

  DownloadManager(this._dio);

  Stream<DownloadTask> watchDownload(int fileId) {
    _streams[fileId] ??= StreamController<DownloadTask>.broadcast();
    return _streams[fileId]!.stream;
  }

  bool enableResumableDownload(int? size) {
    if (size == null) return false;
    //todo: Use FileUrlType.direct instead of FileUrlType.directDownload
    return size > downloadChunkSize;
  }

  Future<DownloadResult> download(
    int fileId,
    String filename,
    int totalBytes,
  ) async {
    _downloadStartTimes[fileId] = DateTime.now().microsecondsSinceEpoch;
    if (_completers.containsKey(fileId)) {
      return _completers[fileId]!.future;
    }

    final completer = Completer<DownloadResult>();
    _completers[fileId] = completer;

    final existingTask = _tasks[fileId];
    var task =
        existingTask ??
        DownloadTask(id: fileId, filename: filename, totalBytes: totalBytes);

    _tasks[fileId] = task;

    if (task.isCompleted) {
      final filePath = task.filePath;
      if (filePath != null && await File(filePath).exists()) {
        if (completer.isCompleted) {
          return completer.future;
        }
        _logger.info(
          'Download already completed for ${task.filename} (${task.bytesDownloaded}/${task.totalBytes} bytes)',
        );
        final result = DownloadResult(task, true);
        if (identical(_completers[fileId], completer)) {
          _completers.remove(fileId);
        }
        completer.complete(result);
        return result;
      }
      if (completer.isCompleted) {
        return completer.future;
      }
      _logger.info(
        'Completed file missing for ${task.filename}; restarting download',
      );
      task = DownloadTask(
        id: fileId,
        filename: filename,
        totalBytes: totalBytes,
      );
      _tasks[fileId] = task;
    }
    unawaited(_startDownload(task, completer));
    return completer.future;
  }

  Future<void> pause(int fileId) async {
    // Video player disposal can issue a late pause, so ignore pauses during
    // the first second.
    final startTime = _downloadStartTimes[fileId];
    if (startTime == null ||
        DateTime.now().microsecondsSinceEpoch - startTime < 1e6) {
      _logger.info('Download paused too soon, ignoring pause request');
      return;
    }
    final token = _cancelTokens[fileId];
    if (token != null && !token.isCancelled) {
      token.cancel('paused');
    }

    final task = _tasks[fileId];
    if (task != null && task.isActive) {
      _updateTask(task.copyWith(status: DownloadStatus.paused));
    }

    final stream = _streams[fileId];
    if (stream != null && !stream.hasListener) {
      await stream.close();
      _streams.remove(fileId);
    }
  }

  Future<void> cancel(int fileId) async {
    final completer = _completers[fileId];
    final token = _cancelTokens[fileId];
    if (token != null && !token.isCancelled) {
      token.cancel('cancelled');
    }

    final task = _tasks.remove(fileId);
    DownloadTask? cancelledTask;
    if (task != null) {
      cancelledTask = task.copyWith(status: DownloadStatus.cancelled);
      _notifyProgress(cancelledTask);
    }
    _cleanup(fileId, completer: completer, cancelToken: token);
    if (completer != null && !completer.isCompleted) {
      completer.complete(
        DownloadResult(
          cancelledTask ??
              DownloadTask(
                id: fileId,
                filename: '',
                totalBytes: 0,
                status: DownloadStatus.cancelled,
              ),
          false,
        ),
      );
    }
    if (task != null && !_completers.containsKey(fileId)) {
      await _deleteFiles(task);
    }
  }

  Future<DownloadTask?> getDownload(int fileId) async => _tasks[fileId];

  Future<List<DownloadTask>> getAllDownloads() async => _tasks.values.toList();

  Future<void> _startDownload(
    DownloadTask task,
    Completer<DownloadResult> completer,
  ) async {
    CancelToken? cancelToken;
    try {
      task = task.copyWith(status: DownloadStatus.downloading);
      _updateTask(task);

      final token = CancelToken();
      cancelToken = token;
      _cancelTokens[task.id] = token;

      final basePath = encryptedFilePath(task.id);

      final baseFile = File(basePath);
      if (await baseFile.exists()) {
        final existingSize = await baseFile.length();
        if (token.isCancelled) {
          if (!completer.isCompleted) {
            final currentTask =
                _tasks[task.id] ??
                task.copyWith(status: DownloadStatus.cancelled);
            completer.complete(DownloadResult(currentTask, false));
          }
          return;
        }
        if (existingSize == task.totalBytes) {
          _logger.info(
            'Download already exists for ${task.filename} ($existingSize/${task.totalBytes} bytes)',
          );
          task = task.copyWith(
            status: DownloadStatus.completed,
            filePath: basePath,
            bytesDownloaded: existingSize,
          );
          _updateTask(task);
          if (!completer.isCompleted) {
            completer.complete(DownloadResult(task, true));
          }
          return;
        } else {
          _logger.warning(
            'Existing file size mismatch for ${task.filename}: '
            'expected ${task.totalBytes}, but got $existingSize',
          );
          await baseFile.delete();
        }
      }

      final totalChunks = (task.totalBytes / downloadChunkSize).ceil();
      final existingChunks = await _validateExistingChunks(
        basePath,
        task.totalBytes,
        totalChunks,
      );

      task = task.copyWith(
        bytesDownloaded: _calculateDownloadedBytes(
          existingChunks,
          task.totalBytes,
          totalChunks,
        ),
      );
      _updateTask(task);

      _logger.info(
        'Resuming download for ${task.filename} (${task.bytesDownloaded}/${task.totalBytes} bytes)',
      );
      String? downloadUrl;
      for (int i = 0; i < totalChunks; i++) {
        if (existingChunks[i]) {
          continue;
        }
        if (token.isCancelled) {
          _logger.info('Download cancelled for ${task.filename}');
          break;
        }
        downloadUrl ??= await _resolveDownloadUrl(task.id, token);
        await _downloadChunk(
          task,
          basePath,
          i,
          totalChunks,
          token,
          downloadUrl,
        );
        existingChunks[i] = true;
      }

      if (!token.isCancelled) {
        final finalPath = await _combineChunks(basePath, totalChunks);
        if (token.isCancelled || !identical(_completers[task.id], completer)) {
          if (!_completers.containsKey(task.id)) {
            final finalFile = File(finalPath);
            if (await finalFile.exists()) {
              try {
                await finalFile.delete();
              } catch (_) {}
            }
          }
          if (!completer.isCompleted) {
            completer.complete(
              DownloadResult(
                task.copyWith(status: DownloadStatus.cancelled),
                false,
              ),
            );
          }
          return;
        }
        task = task.copyWith(
          status: DownloadStatus.completed,
          filePath: finalPath,
          bytesDownloaded: task.totalBytes,
        );
        _updateTask(task);
        if (!completer.isCompleted) {
          completer.complete(DownloadResult(task, true));
        }
      } else if (!completer.isCompleted) {
        final currentTask =
            _tasks[task.id] ?? task.copyWith(status: DownloadStatus.cancelled);
        completer.complete(DownloadResult(currentTask, false));
      }
    } catch (e) {
      if ((cancelToken?.isCancelled ?? false) ||
          (e is DioException && e.type == DioExceptionType.cancel)) {
        _logger.info('Download cancelled for ${task.filename}');
        if (!completer.isCompleted) {
          final currentTask =
              _tasks[task.id] ??
              task.copyWith(status: DownloadStatus.cancelled);
          completer.complete(DownloadResult(currentTask, false));
        }
        return;
      }
      _logger.warning('Error downloading ${task.filename}', e);
      final isNetworkError = _isNetworkError(e);
      final isDeviceStorageFull = isDeviceStorageFullError(e);
      final String errorCode = _getErrorCode(e);
      task = task.copyWith(
        status: isNetworkError || isDeviceStorageFull
            ? DownloadStatus.paused
            : DownloadStatus.error,
        error: errorCode,
      );
      if (identical(_completers[task.id], completer)) {
        _updateTask(task);
      }
      if (!completer.isCompleted) {
        completer.complete(DownloadResult(task, false));
      }
    } finally {
      _cleanup(task.id, completer: completer, cancelToken: cancelToken);
    }
  }

  static String encryptedFilePath(int fileId) =>
      '${Configuration.instance.getTempDirectory()}$fileId.encrypted';

  static String chunkFilePath(String basePath, int part) {
    return '$basePath.${part}_part';
  }

  Future<List<bool>> _validateExistingChunks(
    String basePath,
    int totalBytes,
    int totalChunks,
  ) async {
    final existingChunks = List.filled(totalChunks, false);

    for (int i = 0; i < totalChunks; i++) {
      final chunkFile = File(chunkFilePath(basePath, i + 1));
      if (!await chunkFile.exists()) continue;

      final expectedSize = i == totalChunks - 1
          ? totalBytes - (i * downloadChunkSize)
          : downloadChunkSize;

      final actualSize = await chunkFile.length();
      if (actualSize == expectedSize) {
        _logger.info('existing chunk ${i + 1} is valid');
        existingChunks[i] = true;
      } else {
        _logger.warning(
          'Chunk ${i + 1} is corrupted: expected $expectedSize bytes, '
          'but got $actualSize bytes',
        );
        existingChunks[i] = false;
        try {
          await chunkFile.delete();
        } catch (e) {
          _logger.warning('Failed to delete corrupted chunk ${i + 1}', e);
        }
      }
    }

    return existingChunks;
  }

  int _calculateDownloadedBytes(
    List<bool> existingChunks,
    int totalBytes,
    int totalChunks,
  ) {
    int bytes = 0;
    for (int i = 0; i < existingChunks.length; i++) {
      if (existingChunks[i]) {
        bytes += i == totalChunks - 1
            ? totalBytes - (i * downloadChunkSize)
            : downloadChunkSize;
      }
    }
    return bytes;
  }

  Future<void> _downloadChunk(
    DownloadTask task,
    String basePath,
    int chunkIndex,
    int totalChunks,
    CancelToken cancelToken,
    String downloadUrl,
  ) async {
    final chunkPath = chunkFilePath(basePath, chunkIndex + 1);
    final startByte = chunkIndex * downloadChunkSize;
    final endByte = chunkIndex == totalChunks - 1
        ? task.totalBytes - 1
        : (startByte + downloadChunkSize) - 1;
    _logger.info('Downloading chunk ${chunkIndex + 1}/$totalChunks');
    try {
      await _dio.download(
        downloadUrl,
        chunkPath,
        options: Options(
          headers: {HttpHeaders.rangeHeader: "bytes=$startByte-$endByte"},
        ),
        cancelToken: cancelToken,
        deleteOnError: false,
        onReceiveProgress: (received, total) async {
          final updatedTask = task.copyWith(
            bytesDownloaded: (chunkIndex) * downloadChunkSize + received,
          );
          _notifyProgress(updatedTask);
        },
      );
    } catch (e) {
      if (!(e is DioException && e.type == DioExceptionType.cancel)) {
        try {
          final chunkFile = File(chunkPath);
          if (await chunkFile.exists()) {
            await chunkFile.delete();
          }
        } catch (_) {}
      }
      rethrow;
    }
    final chunkFileSize = await File(chunkPath).length();
    task = task.copyWith(
      bytesDownloaded: (chunkIndex) * downloadChunkSize + chunkFileSize,
    );
    _updateTask(task);
  }

  Future<String> _resolveDownloadUrl(
    int fileID,
    CancelToken cancelToken,
  ) async {
    final signedUrl = await FileUrl.tryGetV3Url(
      NetworkClient.instance.enteDio,
      fileID,
      FileUrlType.directDownload,
      headers: {"X-Auth-Token": Configuration.instance.getToken()},
      cancelToken: cancelToken,
    );
    if (signedUrl != null) {
      return signedUrl;
    }

    final response = await _dio.get<void>(
      FileUrl.getLegacyUrl(fileID, FileUrlType.directDownload),
      options: Options(
        followRedirects: false,
        receiveDataWhenStatusError: false,
        headers: {"X-Auth-Token": Configuration.instance.getToken()},
        validateStatus: (status) {
          return status != null &&
              status >= HttpStatus.multipleChoices &&
              status < HttpStatus.badRequest;
        },
      ),
      cancelToken: cancelToken,
    );
    final location = response.headers.value(HttpHeaders.locationHeader);
    if (location == null || location.isEmpty) {
      throw StateError(
        'Missing redirect location for file $fileID '
        '(status ${response.statusCode})',
      );
    }
    return location;
  }

  @visibleForTesting
  Future<String> combineChunks(String basePath, int totalChunks) =>
      _combineChunks(basePath, totalChunks);

  Future<String> _combineChunks(String basePath, int totalChunks) async {
    final finalFile = File(basePath);
    final outFile = finalFile.openSync(mode: FileMode.writeOnly);
    var completed = false;
    try {
      for (int i = 1; i <= totalChunks; i++) {
        final chunkFile = File(chunkFilePath(basePath, i));
        await for (final data in chunkFile.openRead()) {
          await outFile.writeFrom(data);
        }
      }
      await outFile.close();
      completed = true;
    } finally {
      if (!completed) {
        try {
          await outFile.close();
        } catch (_) {}
        try {
          if (await finalFile.exists()) {
            await finalFile.delete();
          }
        } catch (_) {}
      }
    }
    for (int i = 1; i <= totalChunks; i++) {
      final chunkFile = File(chunkFilePath(basePath, i));
      if (await chunkFile.exists()) {
        await chunkFile.delete();
      }
    }
    return finalFile.path;
  }

  Future<void> _deleteFiles(DownloadTask task) async {
    try {
      final basePath = encryptedFilePath(task.id);
      final finalFile = File(basePath);
      if (await finalFile.exists()) await finalFile.delete();

      final totalChunks = (task.totalBytes / downloadChunkSize).ceil();
      for (int i = 1; i <= totalChunks; i++) {
        final chunkFile = File(chunkFilePath(basePath, i));
        if (await chunkFile.exists()) await chunkFile.delete();
      }
    } catch (e) {
      _logger.warning('Error deleting files: $e');
    }
  }

  void _updateTask(DownloadTask task) {
    _tasks[task.id] = task;
    _notifyProgress(task);
  }

  void _notifyProgress(DownloadTask task) {
    final stream = _streams[task.id];
    if (stream != null && !stream.isClosed) {
      stream.add(task);
    }
  }

  void _cleanup(
    int fileId, {
    Completer<DownloadResult>? completer,
    CancelToken? cancelToken,
  }) {
    if (completer == null || identical(_completers[fileId], completer)) {
      _completers.remove(fileId);
    }
    if (cancelToken == null || identical(_cancelTokens[fileId], cancelToken)) {
      _cancelTokens.remove(fileId);
    }

    final stream = _streams[fileId];
    if (stream != null && !stream.hasListener) {
      stream.close();
      _streams.remove(fileId);
    }
  }

  Future<void> dispose() async {
    for (final completer in _completers.values) {
      if (!completer.isCompleted) {
        completer.completeError('Disposed');
      }
    }
    _completers.clear();

    for (final token in _cancelTokens.values) {
      token.cancel('Disposed');
    }
    _cancelTokens.clear();

    for (final stream in _streams.values) {
      await stream.close();
    }
    _streams.clear();

    _tasks.clear();
  }

  bool _isNetworkError(Object error) {
    if (error is DioException) {
      return error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.connectionError ||
          error.type == DioExceptionType.unknown;
    }
    if (error is SocketException) {
      return true;
    }
    if (error is FileSystemException && error.message.contains('Connection')) {
      return true;
    }
    return false;
  }

  String _getErrorCode(Object error) {
    if (isDeviceStorageFullError(error)) {
      return notEnoughStorageError;
    }
    if (_isNetworkError(error)) {
      return noConnectionError;
    }
    if (error is DioException) {
      final status = error.response?.statusCode;
      if (status == 404 || status == 410) {
        return unavailableError;
      }
    }
    return error.toString();
  }
}
