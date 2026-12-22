import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/library_browser.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  late Directory root;
  late LibraryController library;
  bool moving = false;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('recording-drag-');
    library = LibraryController(VaultRepository(DirectoryVaultFs(root)));
    await library.refresh();
  });
  tearDown(() async {
    library.dispose();
    await root.delete(recursive: true);
  });
  Future<void> host(
    WidgetTester t, {
    TargetPlatform platform = TargetPlatform.android,
  }) async {
    t.view.physicalSize = const Size(420, 850);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true, platform: platform),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: library,
            builder: (_, _) => LibraryBrowser(
              parent: library.notebook ?? '',
              viewKey: library.notebook ?? 'root',
              heading: 'Books',
              items: library.items,
              manual: true,
              empty: const Text('Empty'),
              cardBuilder: (i) => Card(
                child: ListTile(
                  key: ValueKey('tile:${i.path}'),
                  title: Text(i.title),
                  onTap: () => library.openBook(i.path),
                ),
              ),
              onNavigate: library.openBook,
              onMove: (item, parent) async {
                moving = true;
                try {
                  await library.moveItem(item, parent);
                } finally {
                  moving = false;
                }
              },
              onInsert: library.insertItem,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> io(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 350 && (!done() || moving); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(done() && !moving, isTrue);
    await t.pump(const Duration(milliseconds: 180));
  }

  testWidgets('long-press Note drops into Book and survives reopening', (
    t,
  ) async {
    await t.runAsync(() async {
      await library.repo.createNotebook('Shelf');
      await library.repo.createNotebook('Target', parent: 'Shelf');
      await library.repo.createNote('Shelf', title: 'MoveMe');
      await library.openBook('Shelf');
    });
    await host(t);
    final gesture = await t.startGesture(t.getCenter(find.text('MoveMe')));
    await t.pump(const Duration(milliseconds: 400));
    await gesture.moveTo(t.getCenter(find.text('Target')));
    await t.pump(const Duration(milliseconds: 80));
    await gesture.up();
    await io(
      t,
      () =>
          File('${root.path}/Shelf/Target/MoveMe.md').existsSync() &&
          library.items.every((i) => i.path != 'Shelf/MoveMe.md'),
    );
    expect(
      await t.runAsync(() => library.repo.fs.exists('Shelf/MoveMe.md')),
      isFalse,
    );
    expect(
      (await t.runAsync(
        () => VaultRepository(library.repo.fs).entriesIn('Shelf/Target'),
      ))!.single.title,
      'MoveMe',
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('long-press mixed reorder saves insertion order', (t) async {
    await t.runAsync(() async {
      await library.repo.createNotebook('Shelf');
      await library.repo.createNotebook('A', parent: 'Shelf');
      await library.repo.createNote('Shelf', title: 'N');
      await library.repo.createNotebook('B', parent: 'Shelf');
      await library.openBook('Shelf');
    });
    await host(t);
    final moving = library.items.first;
    final gesture = await t.startGesture(
      t.getCenter(find.byKey(ValueKey('tile:${moving.path}'))),
    );
    await t.pump(const Duration(milliseconds: 400));
    await gesture.moveBy(const Offset(0, 10));
    await t.pump(const Duration(milliseconds: 180));
    await gesture.moveTo(t.getCenter(find.byKey(const ValueKey('insert-3'))));
    await t.pump(const Duration(milliseconds: 80));
    await gesture.up();
    await io(t, () => library.items.last.path == moving.path);
    expect(
      library.repo
          .orderOf('Shelf', library.items.map((i) => i.path).toList())
          .last,
      moving.path,
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'hover enters Book while dragging then root target supports moving back',
    (t) async {
      await t.runAsync(() async {
        await library.repo.createNotebook('Shelf');
        await library.repo.createNotebook('A', parent: 'Shelf');
        await library.repo.createNotebook('Child', parent: 'Shelf/A');
        await library.repo.createNote('Shelf', title: 'N');
        await library.openBook('Shelf');
      });
      await host(t);
      var gesture = await t.startGesture(t.getCenter(find.text('N')));
      await t.pump(const Duration(milliseconds: 400));
      await gesture.moveTo(t.getCenter(find.text('A')));
      await t.pump(const Duration(milliseconds: 30));
      await gesture.moveBy(const Offset(1, 1));
      await t.pump(const Duration(milliseconds: 750));
      await io(
        t,
        () =>
            library.notebook == 'Shelf/A' &&
            library.items.any((i) => i.title == 'Child'),
      );
      await gesture.moveTo(t.getCenter(find.text('Child')));
      await t.pump(const Duration(milliseconds: 50));
      await gesture.up();
      await io(
        t,
        () =>
            File('${root.path}/Shelf/A/Child/N.md').existsSync() &&
            library.items.every((i) => i.path != 'Shelf/N.md'),
      );
      await t.runAsync(() => library.openBook('Shelf/A/Child'));
      await t.pumpAndSettle();
      gesture = await t.startGesture(t.getCenter(find.text('N')));
      await t.pump(const Duration(milliseconds: 400));
      await gesture.moveTo(t.getCenter(find.text('Move to Vault Root')));
      await t.pump(const Duration(milliseconds: 80));
      await gesture.up();
      await io(
        t,
        () =>
            File('${root.path}/N.md').existsSync() &&
            library.items.every((i) => i.path != 'Shelf/A/Child/N.md'),
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('Windows mouse handle moves entire Book into another Book', (
    t,
  ) async {
    await t.runAsync(() async {
      await library.repo.createNotebook('Source');
      await library.repo.createNote('Source', title: 'Inside');
      await library.repo.createNotebook('Target');
      await library.setSection('all');
    });
    await host(t, platform: TargetPlatform.windows);
    final tile = find.byKey(const ValueKey('tile:Source'));
    final gesture = await t.startGesture(
      t.getCenter(tile),
      kind: PointerDeviceKind.mouse,
    );
    await t.pump();
    await gesture.moveBy(const Offset(0, 15));
    await t.pump();
    await gesture.moveTo(t.getCenter(find.text('Target')));
    await t.pump(const Duration(milliseconds: 70));
    await gesture.up();
    await io(
      t,
      () =>
          File('${root.path}/Target/Source/Inside.md').existsSync() &&
          library.items.every((i) => i.path != 'Source'),
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('cancelled drag leaves order and source files intact', (t) async {
    await t.runAsync(() async {
      await library.repo.createNotebook('Shelf');
      await library.repo.createNotebook('A', parent: 'Shelf');
      await library.repo.createNote('Shelf', title: 'Keep');
      await library.openBook('Shelf');
    });
    await host(t);
    final before = library.items.map((i) => i.path).toList();
    final gesture = await t.startGesture(t.getCenter(find.text('Keep')));
    await t.pump(const Duration(milliseconds: 400));
    await gesture.moveBy(const Offset(10, 80));
    await t.pump(const Duration(milliseconds: 50));
    await gesture.cancel();
    await t.pumpAndSettle();
    expect(library.items.map((i) => i.path), before);
    expect(File('${root.path}/Shelf/Keep.md').existsSync(), isTrue);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('edge dragging auto-scrolls a virtualised list and can cancel', (
    t,
  ) async {
    await t.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await library.repo.createNotebook(
          'Book${i.toString().padLeft(2, '0')}',
        );
      }
      await library.setSection('all');
    });
    await host(t);
    expect(find.text('Book39'), findsNothing);
    final gesture = await t.startGesture(t.getCenter(find.text('Book00')));
    await t.pump(const Duration(milliseconds: 400));
    await gesture.moveTo(const Offset(210, 820));
    for (var i = 0; i < 50; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('Book00').evaluate().length, lessThanOrEqualTo(1));
    expect(
      find.text('Book12').evaluate().isNotEmpty ||
          find.text('Book10').evaluate().isNotEmpty,
      isTrue,
    );
    await gesture.cancel();
    await t.pumpAndSettle();
    expect(library.items.first.title, 'Book00');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
