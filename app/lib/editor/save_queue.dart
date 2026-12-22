import 'dart:async';

/// Serializes writes and drains edits made while a previous write is pending.
/// A failed write keeps the document dirty so navigation/exit can be cancelled.
class SaveQueue {
  int _revision = 0;
  int _savedRevision = 0;
  Completer<void>? _pending;
  Future<void> Function()? _drainWrite;

  bool get dirty => _revision != _savedRevision;
  bool get saving => _pending != null;

  void markDirty() => _revision++;

  void discard() => _savedRevision = _revision;

  Future<void> flush(Future<void> Function() write, {bool drainAll = true}) {
    // A manual save joining a one-shot autosave owns any follow-up writes.
    // Other waiters share its result, including failures.
    final current = _pending;
    if (current == null && !dirty) return Future<void>.value();
    if (drainAll) _drainWrite ??= write;
    if (current != null) return current.future;

    final pending = _pending = Completer<void>();
    pending.complete(_drain(write));
    return pending.future;
  }

  Future<void> _drain(Future<void> Function() write) async {
    try {
      while (dirty) {
        final revision = _revision;
        await write();
        // discard() may already have acknowledged a newer revision.
        if (_savedRevision < revision) _savedRevision = revision;
        final next = _drainWrite;
        if (next == null) break;
        write = next;
      }
    } finally {
      _pending = null;
      _drainWrite = null;
    }
  }
}
