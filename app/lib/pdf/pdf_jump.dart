import 'dart:async';

/// Moves the viewer to a page. Implementations call the PDF controller.
typedef PdfGoToPage = Future<void> Function(int page);

/// Decides which page the PDF reader shows when several sources compete for
/// it (P0-3).
///
/// Competing sources are: an explicit jump (an AI citation, a page link or a
/// later external request), the saved reading position, page-change events
/// the viewer emits while it lays out the document, and the asynchronous
/// highlight search, which by default scrolls to the *first* textual match
/// anywhere in the document.
///
/// Rules:
/// * An explicit target always beats the saved reading position.
/// * Viewer page events are ignored until the initial restore has finished
///   and while a jump is being applied, so layout noise cannot overwrite the
///   target.
/// * Jumps are applied one at a time in request order, and only the latest
///   request is executed: rapid clicks end on the last page clicked.
/// * The highlight search may only move the viewport to a match on the
///   explicit target page.
class PdfJumpCoordinator {
  PdfJumpCoordinator({int? explicitPage, required int savedPage})
    : _explicit = explicitPage != null && explicitPage > 0 ? explicitPage : null,
      _saved = savedPage < 1 ? 1 : savedPage,
      _current = explicitPage != null && explicitPage > 0
          ? explicitPage
          : (savedPage < 1 ? 1 : savedPage);

  int? _explicit;
  final int _saved;
  int _current;
  int _seq = 0;
  int _applying = 0;
  bool _restored = false;
  Future<void> _chain = Future<void>.value();

  bool get restored => _restored;
  bool get hasExplicitTarget => _explicit != null;
  int? get explicitTarget => _explicit;

  /// The page the reader believes it shows.
  int get currentPage => _current;

  static int _clamp(int page, int total) {
    final max = total < 1 ? 1 : total;
    return page.clamp(1, max);
  }

  /// Page the first restore must show for a document of [totalPages].
  int initialTarget(int totalPages) =>
      _clamp(_explicit ?? _saved, totalPages);

  /// Applies the initial position once page sizes are known. With an explicit
  /// target the viewer goes exactly there; otherwise [restoreSaved] restores
  /// the saved view (position and zoom). A jump requested while restoring
  /// is applied right after it.
  Future<void> restore({
    required int totalPages,
    required PdfGoToPage goTo,
    required Future<void> Function() restoreSaved,
  }) async {
    if (_restored) return;
    final seq = _seq;
    _applying++;
    try {
      if (_explicit != null) {
        final target = initialTarget(totalPages);
        await goTo(target);
        _current = target;
      } else {
        await restoreSaved();
        _current = initialTarget(totalPages);
      }
    } finally {
      _applying--;
    }
    _restored = true;
    if (seq != _seq && _explicit != null) {
      // A newer request arrived during the restore.
      await jumpTo(_explicit!, totalPages: totalPages, goTo: goTo);
    }
  }

  /// Requests a jump. Returns true if this request was the one applied.
  ///
  /// Before the initial restore the request only replaces the target that the
  /// restore will use.
  Future<bool> jumpTo(
    int page, {
    required int totalPages,
    required PdfGoToPage goTo,
  }) {
    final target = _clamp(page, totalPages);
    final token = ++_seq;
    _explicit = target;
    if (!_restored) return Future<bool>.value(false);
    final done = Completer<bool>();
    _applying++;
    _chain = _chain.then((_) async {
      try {
        if (token != _seq) {
          done.complete(false);
          return;
        }
        await goTo(target);
        if (token == _seq) _current = target;
        done.complete(token == _seq);
      } catch (error, stack) {
        done.completeError(error, stack);
      } finally {
        _applying--;
      }
    });
    return done.future;
  }

  /// Viewer reported [page]. Returns false when the event must be ignored.
  bool acceptViewerPage(int? page) {
    if (page == null || page < 1) return false;
    if (!_restored || _applying > 0) return false;
    _current = page;
    return true;
  }

  /// The user moved the view (scroll, outline, bookmark): from now on the
  /// highlight search must not pull the view back.
  void userNavigated() {
    _highlightDone = true;
  }

  bool _highlightDone = false;

  /// Index of the highlight match that may move the viewport, or null.
  ///
  /// [matchPages] are the page numbers of the matches found so far, in
  /// document order; [searchComplete] tells whether the search has finished.
  int? highlightMatchIndex(List<int> matchPages, {required bool searchComplete}) {
    if (_highlightDone || !_restored) return null;
    final target = _explicit;
    if (target == null) {
      if (matchPages.isEmpty) return null;
      _highlightDone = true;
      return 0;
    }
    final index = matchPages.indexOf(target);
    if (index >= 0) {
      _highlightDone = true;
      return index;
    }
    // Matches are reported in page order; once the search is past the target
    // page (or finished) there will be no match on it.
    if (searchComplete || matchPages.any((page) => page > target)) {
      _highlightDone = true;
    }
    return null;
  }
}
