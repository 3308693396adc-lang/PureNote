import 'package:pdfrx/pdfrx.dart';

class ReaderOutlineEntry {
  const ReaderOutlineEntry({
    required this.title,
    this.page,
    this.destination,
    this.children = const [],
  });
  final String title;
  final int? page;
  final PdfDest? destination;
  final List<ReaderOutlineEntry> children;

  Map<String, dynamic> toJson() => {
    'title': title,
    'page': page,
    'children': [for (final entry in children) entry.toJson()],
  };
  static ReaderOutlineEntry? fromJson(Object? raw, int pages, {int depth = 0}) {
    if (raw is! Map || raw['title'] is! String || depth > 12) return null;
    final page = raw['page'];
    if (page != null && (page is! int || page < 1 || page > pages)) return null;
    return ReaderOutlineEntry(
      title: raw['title'] as String,
      page: page as int?,
      children: [
        for (final entry
            in raw['children'] is List ? raw['children'] as List : const [])
          ?ReaderOutlineEntry.fromJson(entry, pages, depth: depth + 1),
      ],
    );
  }
}

List<ReaderOutlineEntry> embeddedReaderOutline(
  List<PdfOutlineNode> nodes,
  int pages, {
  int depth = 0,
}) {
  if (depth > 12) return const [];
  return [
    for (final node in nodes.take(2000))
      ReaderOutlineEntry(
        title: node.title.trim().isEmpty ? 'Untitled section' : node.title,
        page:
            node.dest != null &&
                node.dest!.pageNumber >= 1 &&
                node.dest!.pageNumber <= pages
            ? node.dest!.pageNumber
            : null,
        destination: node.dest,
        children: embeddedReaderOutline(node.children, pages, depth: depth + 1),
      ),
  ];
}

class ReaderOutlineResult {
  const ReaderOutlineResult(this.entries, this.message);
  final List<ReaderOutlineEntry> entries;
  final String message;
}

/// Reads only explicitly sampled pages. It never invents chapter ranges or
/// assumes printed page numbers equal physical PDF page numbers.
Future<ReaderOutlineResult> generateReaderOutline(
  PdfDocument document, {
  Future<String> Function(int page)? ocr,
  int maxSamplePages = 16,
  bool Function()? isCancelled,
  void Function(int page, int total)? onProgress,
}) async {
  final total = document.pages.length < maxSamplePages
      ? document.pages.length
      : maxSamplePages;
  final samples = <int, String>{};
  final ocrPages = <int>{};
  for (var index = 0; index < total; index++) {
    if (isCancelled?.call() == true) {
      throw StateError('Contents generation cancelled');
    }
    var text = (await document.pages[index].loadText())?.fullText.trim() ?? '';
    if (text.length < 12 && ocr != null) {
      text = await ocr(index + 1);
      ocrPages.add(index + 1);
    }
    samples[index + 1] = text;
    onProgress?.call(index + 1, total);
  }
  return outlineFromSampledText(
    samples,
    document.pages.length,
    ocrPages: ocrPages,
  );
}

ReaderOutlineResult outlineFromSampledText(
  Map<int, String> samples,
  int totalPages, {
  Set<int> ocrPages = const {},
}) {
  final direct = <ReaderOutlineEntry>[];
  final seenHeadings = <String>{};
  final headings = RegExp(
    r'^(?:(?:chapter|part|unit|section)\s+(?:\d+|[ivxlc]+)\b|第[一二三四五六七八九十百零〇\d]+[章节篇部]).{0,100}$',
    caseSensitive: false,
  );
  final footerOffsets = <int, int>{};
  for (final sample in samples.entries) {
    final lines = sample.value
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    for (final line in lines.take(6)) {
      final contentsPage = RegExp(
        r'目\s*录|\bcontents\b',
        caseSensitive: false,
      ).hasMatch(sample.value);
      final listRow = RegExp(r'[.·…‥]{2,}.*\d{1,4}\s*$').hasMatch(line);
      final key = line.replaceAll(RegExp(r'\s+'), '').toLowerCase();
      if (!contentsPage &&
          !listRow &&
          headings.hasMatch(line) &&
          seenHeadings.add(key)) {
        direct.add(ReaderOutlineEntry(title: line, page: sample.key));
        break;
      }
    }
    if (lines.isEmpty) continue;
    final footer = RegExp(r'^[\[\]()\-\s]*(\d{1,4})[\[\]()\-\s]*$')
        .firstMatch(lines.last);
    if (footer != null) {
      final printed = int.parse(footer[1]!);
      if (printed > 0 && printed <= sample.key) {
        final offset = sample.key - printed;
        footerOffsets.update(offset, (n) => n + 1, ifAbsent: () => 1);
      }
    }
  }
  final ranked = footerOffsets.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final offset =
      ranked.isNotEmpty &&
          ranked.first.value >= 3 &&
          (ranked.length == 1 || ranked.first.value >= 2 * ranked[1].value)
      ? ranked.first.key
      : null;
  final recovered = <ReaderOutlineEntry>[];
  if (offset != null) {
    for (final sample in samples.entries) {
      // OCR can drop a digit in a printed contents row. Footer agreement alone
      // cannot validate that destination. OCR contributes actual sampled page
      // headings only; distant printed destinations require a text layer.
      if (ocrPages.contains(sample.key)) continue;
      final text = sample.value;
      if (!RegExp(r'目\s*录|\bcontents\b', caseSensitive: false).hasMatch(text)) {
        continue;
      }
      for (final line in text.split('\n')) {
        final match = RegExp(r'^(.{3,100}?)(?:[.·…‥]{2,}|\s+)(\d{1,4})\s*$')
            .firstMatch(line.trim());
        if (match == null) continue;
        final title = match[1]!.replaceAll(RegExp(r'[.·…‥\s]+$'), '').trim();
        final page = int.parse(match[2]!) + offset;
        if (title.length < 3 ||
            page < 1 ||
            page > totalPages ||
            RegExp(r'^\d+$').hasMatch(title)) {
          continue;
        }
        if (!recovered.any((e) => e.page == page && e.title == title)) {
          recovered.add(ReaderOutlineEntry(title: title, page: page));
        }
      }
    }
  }
  final entries = recovered.length >= 2 ? recovered : direct;
  return ReaderOutlineResult(
    entries,
    entries.isEmpty
        ? 'No reliable chapter titles or page mapping were found in the sampled pages. No chapters were invented. You can add bookmarks manually.'
        : 'Generated from ${samples.length} sampled pages. Verify the titles and page destinations before using them.',
  );
}
