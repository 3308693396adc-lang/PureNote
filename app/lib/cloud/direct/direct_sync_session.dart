import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../purenote_cloud_backend.dart';

/// Bounds each drive operation separately so a large vault can keep making progress.
class DirectSyncSession extends PureNoteCloudBackend
    implements DirectNoteBackend {
  DirectSyncSession(this.drive, {this.timeout = const Duration(seconds: 60)});
  final PureNoteCloudBackend drive;
  final Duration timeout;
  final _pending = <void Function()>{};
  PureNoteBackendStatus? status;
  bool cancelled = false;
  bool _closed = false;

  @override
  PureNoteSyncMode get mode => drive.mode;
  @override
  String get displaySyncPath => drive.displaySyncPath;
  @override
  String get syncRootId => drive.syncRootId;

  void cancel() {
    cancelled = true;
    for (final abort in _pending.toList()) {
      abort();
    }
    close();
  }

  Future<T> _run<T>(Future<T> Function() action, {bool blob = false}) async {
    if (cancelled || _closed) throw StateError('同步已停止');
    final stop = Completer<T>();
    void abort() => stop.completeError(StateError('已取消同步'));
    _pending.add(abort);
    try {
      return await Future.any([stop.future, Future.sync(action)]).timeout(
        blob ? const Duration(minutes: 5) : timeout,
        onTimeout: () => throw TimeoutException('网盘请求超时'),
      );
    } finally {
      _pending.remove(abort);
    }
  }

  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async {
    final result = await _run(
      () => drive.probeAndEnsurePureSeriesTree(ensureTree: ensureTree),
    );
    status = result;
    return result;
  }

  @override
  Future<Uint8List?> readNoteFileBytes(
    String path, {
    bool Function()? isCancelled,
    bool legacy = false,
  }) => _run(() async {
    bool stopped() => cancelled || (isCancelled?.call() ?? false);
    final source = drive;
    if (legacy) {
      if (source is! DirectNoteBackend) return null;
      return source.readNoteFileBytes(path, isCancelled: stopped, legacy: true);
    }
    // Retry only idempotent reads. A dropped connection during a write
    // can leave a committed object, so writes must be reconciled first.
    try {
      return await source.readNoteFileBytes(path, isCancelled: stopped);
    } on IOException catch (error) {
      if (error is! SocketException && error is! HandshakeException) rethrow;
      if (stopped() || _closed) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (stopped() || _closed) rethrow;
      return source.readNoteFileBytes(path, isCancelled: stopped);
    }
  }, blob: path.startsWith('objects/'));

  @override
  Future<void> writeNoteFileBytes(String path, List<int> bytes) => _run(
    () => drive.writeNoteFileBytes(path, bytes),
    blob: path.startsWith('objects/'),
  );
  @override
  Future<void> deleteNoteFile(String path) =>
      _run(() => drive.deleteNoteFile(path));
  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) =>
      _run(() => drive.notifyRemoteChanged(sourceDevice: sourceDevice));
  @override
  void close() {
    if (_closed) return;
    _closed = true;
    drive.close();
  }
}
