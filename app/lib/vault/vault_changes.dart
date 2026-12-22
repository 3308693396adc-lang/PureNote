import 'vault_fs.dart';

typedef VaultChangeCallback = void Function({required bool fromRemoteSync});

/// Weak, in-process epochs and lightweight listeners for vault mutations; no I/O or polling.
abstract final class VaultChanges {
  static final _epochs = Expando<int>();
  static final _listeners = Expando<Set<VaultChangeCallback>>();

  static int read(VaultFs fs) => _epochs[fs] ?? 0;

  static void bump(VaultFs fs, {bool fromRemoteSync = false}) {
    _epochs[fs] = read(fs) + 1;
    final set = _listeners[fs];
    if (set == null || set.isEmpty) return;
    for (final fn in List<VaultChangeCallback>.of(set)) {
      try {
        fn(fromRemoteSync: fromRemoteSync);
      } catch (_) {}
    }
  }

  /// Subscribes to mutations on [fs]. Returns a disposer callback.
  static void Function() listen(VaultFs fs, VaultChangeCallback callback) {
    final set = _listeners[fs] ??= <VaultChangeCallback>{};
    set.add(callback);
    return () {
      _listeners[fs]?.remove(callback);
    };
  }
}
