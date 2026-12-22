import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/util/hash.dart';
import 'package:recording/vault/directory_vault_fs.dart';

void main() {
  test(
    'preserves truncated JSON target as .corrupt when valid .bak exists',
    () async {
      final root = await Directory.systemTemp.createTemp('purenote-atomic-a-');
      addTearDown(() => root.delete(recursive: true));
      final fs = DirectoryVaultFs(root, delay: (_) async {});

      final target = File(p.join(root.path, 'data.json'));
      final bak = File('${target.path}.bak');
      final corrupt = File('${target.path}.corrupt');

      await target.writeAsString('{"a":');
      await bak.writeAsString('{"previous": true}');

      await fs.writeStringAtomic('data.json', '{"fresh": 1}');

      expect(await target.readAsString(), '{"fresh": 1}');
      expect(await corrupt.exists(), isTrue);
      expect(await corrupt.readAsString(), '{"a":');
    },
  );

  test(
    'retries asynchronously when target is exclusively locked without busy-wait',
    () async {
      final root = await Directory.systemTemp.createTemp('purenote-atomic-b-');
      addTearDown(() => root.delete(recursive: true));

      final target = File(p.join(root.path, 'locked.json'));
      await target.writeAsString('{"v": 1}');

      RandomAccessFile? heldLock = await target.open(mode: FileMode.append);
      heldLock.lockSync(FileLock.exclusive);
      addTearDown(() async {
        if (heldLock != null) {
          try {
            heldLock!.unlockSync();
          } catch (_) {}
          try {
            await heldLock!.close();
          } catch (_) {}
        }
      });

      final delays = <Duration>[];
      final fs = DirectoryVaultFs(
        root,
        delay: (duration) async {
          delays.add(duration);
          if (delays.length == 2 && heldLock != null) {
            final handle = heldLock!;
            heldLock = null;
            handle.unlockSync();
            await handle.close();
          }
        },
      );

      final sw = Stopwatch()..start();
      await fs.writeStringAtomic('locked.json', '{"v": 2}');
      sw.stop();

      expect(await target.readAsString(), '{"v": 2}');
      // On Windows an open exclusive lock blocks rename and triggers async retry
      // with exponential backoff (40ms, 80ms) without real wall-clock busy-wait.
      if (Platform.isWindows) {
        expect(delays, [
          const Duration(milliseconds: 40),
          const Duration(milliseconds: 80),
        ]);
        expect(sw.elapsedMilliseconds, lessThan(500));
      }
    },
  );

  test('refuses to overwrite .json with an empty payload', () async {
    final root = await Directory.systemTemp.createTemp('purenote-atomic-c-');
    addTearDown(() => root.delete(recursive: true));
    final fs = DirectoryVaultFs(root, delay: (_) async {});

    await fs.writeStringAtomic('config.json', '{"keep": true}');
    await expectLater(
      fs.writeStringAtomic('config.json', ''),
      throwsStateError,
    );
    expect(await fs.readString('config.json'), '{"keep": true}');
  });

  test('accepts UTF-8 BOM and whitespace wrapped JSON and handles recovery', () async {
    final root = await Directory.systemTemp.createTemp('purenote-atomic-bom-');
    addTearDown(() => root.delete(recursive: true));
    final fs = DirectoryVaultFs(root, delay: (_) async {});

    final target = File(p.join(root.path, 'bom.json'));
    final bak = File('${target.path}.bak');
    final corrupt = File('${target.path}.corrupt');

    await target.writeAsString('\uFEFF  {"ok": true}  \n');
    await bak.writeAsString('{"older": true}');

    await fs.writeStringAtomic('bom.json', '{"next": true}');
    expect(await target.readAsString(), '{"next": true}');
    expect(await corrupt.exists(), isFalse);
  });

  test('sha256BytesBackground matches sha256Bytes for small and >1MB payloads', () async {
    final small = Uint8List.fromList(List<int>.generate(128, (i) => i & 0xff));
    expect(await sha256BytesBackground(small), sha256Bytes(small));

    final large = Uint8List(1024 * 1024 + 64);
    for (var i = 0; i < large.length; i++) {
      large[i] = (i * 31) & 0xff;
    }
    expect(await sha256BytesBackground(large), sha256Bytes(large));
  });
}
