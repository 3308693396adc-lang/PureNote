// P0-3: a page opened from an AI citation must not be overwritten by the
// saved reading position, viewer layout events, the highlight search or an
// older jump that finishes late.
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/pdf/pdf_jump.dart';

/// A viewer whose page moves only when goTo finishes, after a delay, and
/// which emits layout noise (page 1) while it works, like pdfrx does.
class _FakeViewer {
  _FakeViewer(this.jump, {this.delays = const [Duration(milliseconds: 5)]});

  final PdfJumpCoordinator jump;
  final List<Duration> delays;
  int page = 1;
  int calls = 0;
  final requested = <int>[];

  Future<void> goTo(int target) async {
    final delay = delays[calls % delays.length];
    calls++;
    requested.add(target);
    // Layout noise while moving.
    jump.acceptViewerPage(1);
    await Future<void>.delayed(delay);
    page = target;
    jump.acceptViewerPage(target);
  }
}

void main() {
  test('explicit citation page beats the saved reading position', () async {
    final jump = PdfJumpCoordinator(explicitPage: 9, savedPage: 3);
    final viewer = _FakeViewer(jump);
    var savedRestored = false;
    expect(jump.initialTarget(14), 9);
    // Layout events before the restore are ignored.
    expect(jump.acceptViewerPage(1), isFalse);
    await jump.restore(
      totalPages: 14,
      goTo: viewer.goTo,
      restoreSaved: () async => savedRestored = true,
    );
    expect(savedRestored, isFalse);
    expect(viewer.page, 9);
    expect(jump.currentPage, 9);
    // After the restore genuine scrolling is accepted again.
    expect(jump.acceptViewerPage(10), isTrue);
    expect(jump.currentPage, 10);
  });

  test('without a citation the saved position is restored', () async {
    final jump = PdfJumpCoordinator(savedPage: 6);
    final viewer = _FakeViewer(jump);
    var savedRestored = false;
    await jump.restore(
      totalPages: 14,
      goTo: viewer.goTo,
      restoreSaved: () async => savedRestored = true,
    );
    expect(savedRestored, isTrue);
    expect(jump.currentPage, 6);
    expect(viewer.calls, 0);
  });

  test('consecutive clicks on different cited pages land on each page', () async {
    final jump = PdfJumpCoordinator(explicitPage: 2, savedPage: 1);
    final viewer = _FakeViewer(jump);
    await jump.restore(totalPages: 14, goTo: viewer.goTo, restoreSaved: () async {});
    for (final target in [5, 12, 3, 14, 1]) {
      final applied = await jump.jumpTo(target, totalPages: 14, goTo: viewer.goTo);
      expect(applied, isTrue);
      expect(viewer.page, target);
      expect(jump.currentPage, target);
    }
  });

  test('rapid jumps end on the last page even when earlier ones finish late', () async {
    final jump = PdfJumpCoordinator(explicitPage: 1, savedPage: 1);
    final viewer = _FakeViewer(
      jump,
      delays: const [
        Duration(milliseconds: 40),
        Duration(milliseconds: 1),
        Duration(milliseconds: 25),
        Duration(milliseconds: 3),
      ],
    );
    await jump.restore(totalPages: 30, goTo: viewer.goTo, restoreSaved: () async {});
    final random = math.Random(7);
    for (var round = 0; round < 20; round++) {
      final targets = [for (var i = 0; i < 6; i++) 1 + random.nextInt(30)];
      final results = await Future.wait([
        for (final target in targets)
          jump.jumpTo(target, totalPages: 30, goTo: viewer.goTo),
      ]);
      expect(viewer.page, targets.last, reason: 'round $round: $targets');
      expect(jump.currentPage, targets.last);
      expect(results.last, isTrue);
      // Superseded requests are skipped instead of being replayed.
      expect(results.where((applied) => applied), hasLength(1));
    }
  });

  test('repeated clicks on the same page are idempotent', () async {
    final jump = PdfJumpCoordinator(explicitPage: 4, savedPage: 1);
    final viewer = _FakeViewer(jump);
    await jump.restore(totalPages: 14, goTo: viewer.goTo, restoreSaved: () async {});
    for (var i = 0; i < 5; i++) {
      await jump.jumpTo(7, totalPages: 14, goTo: viewer.goTo);
      expect(viewer.page, 7);
    }
    await Future.wait([
      for (var i = 0; i < 5; i++) jump.jumpTo(7, totalPages: 14, goTo: viewer.goTo),
    ]);
    expect(viewer.page, 7);
    expect(jump.currentPage, 7);
  });

  test('a jump requested while the document is still restoring is applied after it', () async {
    final jump = PdfJumpCoordinator(explicitPage: 2, savedPage: 8);
    final viewer = _FakeViewer(jump, delays: const [Duration(milliseconds: 30)]);
    final restoring = jump.restore(
      totalPages: 14,
      goTo: viewer.goTo,
      restoreSaved: () async {},
    );
    // A second citation is tapped before the first one finished opening.
    final early = await jump.jumpTo(11, totalPages: 14, goTo: viewer.goTo);
    expect(early, isFalse, reason: 'deferred to the restore');
    await restoring;
    expect(viewer.page, 11);
    expect(jump.currentPage, 11);
  });

  test('out-of-range cited pages are clamped to the document', () async {
    final jump = PdfJumpCoordinator(explicitPage: 99, savedPage: 1);
    final viewer = _FakeViewer(jump);
    await jump.restore(totalPages: 14, goTo: viewer.goTo, restoreSaved: () async {});
    expect(viewer.page, 14);
    await jump.jumpTo(0, totalPages: 14, goTo: viewer.goTo);
    expect(viewer.page, 1);
  });

  test('highlight search only moves to a match on the cited page', () async {
    final jump = PdfJumpCoordinator(explicitPage: 7, savedPage: 1);
    await jump.restore(
      totalPages: 14,
      goTo: (_) async {},
      restoreSaved: () async {},
    );
    // Same words on the contents page (2) are found first: no move yet.
    expect(jump.highlightMatchIndex([2], searchComplete: false), isNull);
    expect(jump.highlightMatchIndex([2, 7, 9], searchComplete: false), 1);
    // Once applied it never moves the view again.
    expect(jump.highlightMatchIndex([2, 7, 9], searchComplete: true), isNull);

    final elsewhere = PdfJumpCoordinator(explicitPage: 7, savedPage: 1);
    await elsewhere.restore(
      totalPages: 14,
      goTo: (_) async {},
      restoreSaved: () async {},
    );
    expect(elsewhere.highlightMatchIndex([2, 9], searchComplete: false), isNull);
    expect(elsewhere.highlightMatchIndex([2, 9, 11], searchComplete: true), isNull);

    final user = PdfJumpCoordinator(explicitPage: 7, savedPage: 1);
    await user.restore(totalPages: 14, goTo: (_) async {}, restoreSaved: () async {});
    user.userNavigated();
    expect(user.highlightMatchIndex([7], searchComplete: true), isNull);

    final notReady = PdfJumpCoordinator(explicitPage: 7, savedPage: 1);
    expect(notReady.highlightMatchIndex([7], searchComplete: true), isNull);
  });
}
