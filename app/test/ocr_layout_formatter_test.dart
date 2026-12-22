import 'package:flutter_test/flutter_test.dart';
import 'package:recording/scan/ocr_layout_formatter.dart';
import 'package:recording/scan/scan_service.dart';

OcrLineBox _line(
  String text, {
  required double left,
  required double top,
  required double right,
  required double bottom,
}) {
  return OcrLineBox(
    text: text,
    left: left,
    top: top,
    right: right,
    bottom: bottom,
  );
}

void main() {
  group('Offline OCR layout & format reconstruction', () {
    test('reconstructs exam paper headings, divider, watermark split, numbered items and hanging-indent continuations', () {
      final boxes = <OcrLineBox>[
        // Centered large exam title
        _line('试 题 册', left: 0.42, top: 0.05, right: 0.58, bottom: 0.095),
        // Decorative star divider
        _line(
          '☆☆☆☆☆☆☆☆☆☆☆☆☆☆☆☆☆☆☆☆☆☆☆☆☆',
          left: 0.14,
          top: 0.13,
          right: 0.86,
          bottom: 0.152,
        ),
        // Centered subheading + right faint watermark on same visual line
        _line('敬告考生', left: 0.43, top: 0.19, right: 0.57, bottom: 0.228),
        _line('公众号【语听颖想说】', left: 0.62, top: 0.195, right: 0.85, bottom: 0.224),
        // Section heading 1
        _line(
          '一、在答题前，请认真完成以下内容：',
          left: 0.15,
          top: 0.27,
          right: 0.55,
          bottom: 0.295,
        ),
        // Numbered item 1 with wrapped hanging-indent continuation
        _line(
          '1. 请检查试题册背面条形码粘贴条、答题卡的印刷质量，如有问题及时向监考员反映，',
          left: 0.15,
          top: 0.31,
          right: 0.85,
          bottom: 0.332,
        ),
        _line(
          '确认无误后完成以下两点要求。',
          left: 0.185,
          top: 0.34,
          right: 0.46,
          bottom: 0.362,
        ),
        // Numbered item 2 with wrapped hanging-indent continuation
        _line(
          '2. 请将试题册背面条形码粘贴条揭下后粘贴在答题卡1的条形码粘贴框内，并将姓名和',
          left: 0.15,
          top: 0.375,
          right: 0.85,
          bottom: 0.397,
        ),
        _line(
          '准考证号填写在试题册背面相应位置。',
          left: 0.185,
          top: 0.405,
          right: 0.52,
          bottom: 0.427,
        ),
        // Section heading 2
        _line(
          '二、在考试过程中，请注意以下内容：',
          left: 0.15,
          top: 0.46,
          right: 0.56,
          bottom: 0.485,
        ),
        _line(
          '1. 所有题目必须在答题卡上规定位置作答。',
          left: 0.15,
          top: 0.50,
          right: 0.62,
          bottom: 0.522,
        ),
      ];

      final doc = analyzeOcrLayout(boxes);
      expect(doc.hasRichStructure, isTrue);
      expect(doc.headingCount, greaterThanOrEqualTo(3));
      expect(doc.listItemCount, 3);

      // Centered large title -> H1; decorative stars -> horizontal rule
      expect(doc.markdown, contains('# 试题册'));
      expect(doc.markdown, contains('\n---\n'));
      expect(doc.markdown, contains('## 敬告考生'));
      // Section headings -> H3 under H1/H2
      expect(doc.markdown, contains('### 一、在答题前，请认真完成以下内容：'));
      expect(doc.markdown, contains('### 二、在考试过程中，请注意以下内容：'));
      // Hanging-indent continuation merged cleanly without stray Chinese spacing
      expect(
        doc.markdown,
        contains(
          '1. 请检查试题册背面条形码粘贴条、答题卡的印刷质量，如有问题及时向监考员反映，确认无误后完成以下两点要求。',
        ),
      );
      expect(
        doc.markdown,
        contains(
          '2. 请将试题册背面条形码粘贴条揭下后粘贴在答题卡1的条形码粘贴框内，并将姓名和准考证号填写在试题册背面相应位置。',
        ),
      );
    });

    test('reconstructs bullet lists, task checklists, nested indentation, and preserves decimal numbers like 11.30', () {
      final boxes = <OcrLineBox>[
        _line('Words', left: 0.10, top: 0.06, right: 0.25, bottom: 0.102),
        _line(
          '• conspicuous = obvious adj.显而易见的',
          left: 0.10,
          top: 0.14,
          right: 0.58,
          bottom: 0.162,
        ),
        _line(
          '• indispensable = necessary adj.必不可少的',
          left: 0.10,
          top: 0.18,
          right: 0.62,
          bottom: 0.202,
        ),
        _line(
          '- nested note for review',
          left: 0.16,
          top: 0.22,
          right: 0.48,
          bottom: 0.242,
        ),
        _line(
          '☐ Review listening section',
          left: 0.10,
          top: 0.26,
          right: 0.45,
          bottom: 0.282,
        ),
        _line(
          '☑ Finish vocabulary list',
          left: 0.10,
          top: 0.30,
          right: 0.44,
          bottom: 0.322,
        ),
        // Date/decimal line must NOT be turned into an ordered list item!
        _line('11.30', left: 0.10, top: 0.36, right: 0.17, bottom: 0.382),
      ];

      final doc = analyzeOcrLayout(boxes);
      expect(doc.markdown, contains('# Words'));
      expect(doc.markdown, contains('- conspicuous = obvious adj.显而易见的'));
      expect(doc.markdown, contains('- indispensable = necessary adj.必不可少的'));
      expect(doc.markdown, contains('  - nested note for review'));
      expect(doc.markdown, contains('- [ ] Review listening section'));
      expect(doc.markdown, contains('- [x] Finish vocabulary list'));
      expect(doc.markdown, contains('\n11.30'));
      expect(doc.markdown, isNot(contains('11. 30')));
    });

    test('splits inline multiple-choice options cleanly without misdetecting them as a table', () {
      final boxes = <OcrLineBox>[
        _line(
          '12. Which statement is true according to the passage?',
          left: 0.12,
          top: 0.12,
          right: 0.78,
          bottom: 0.142,
        ),
        _line(
          'A. It reduces cost.   B. It saves energy.',
          left: 0.14,
          top: 0.16,
          right: 0.76,
          bottom: 0.182,
        ),
        _line(
          'C. It improves safety.   D. It speeds up delivery.',
          left: 0.14,
          top: 0.20,
          right: 0.80,
          bottom: 0.222,
        ),
      ];

      final doc = analyzeOcrLayout(boxes);
      expect(doc.tableCount, 0);
      expect(doc.markdown, contains('12. Which statement is true according to the passage?'));
      expect(doc.markdown, contains('- **A.** It reduces cost.'));
      expect(doc.markdown, contains('- **B.** It saves energy.'));
      expect(doc.markdown, contains('- **C.** It improves safety.'));
      expect(doc.markdown, contains('- **D.** It speeds up delivery.'));
    });

    test('detects multi-column tables and formats them as Markdown tables', () {
      final boxes = <OcrLineBox>[
        _line('成绩统计表', left: 0.40, top: 0.06, right: 0.60, bottom: 0.10),
        // Row 0 (header)
        _line('科目', left: 0.12, top: 0.16, right: 0.22, bottom: 0.184),
        _line('满分', left: 0.42, top: 0.16, right: 0.52, bottom: 0.184),
        _line('得分', left: 0.72, top: 0.16, right: 0.82, bottom: 0.184),
        // Row 1
        _line('听力', left: 0.12, top: 0.21, right: 0.22, bottom: 0.234),
        _line('248.5', left: 0.42, top: 0.21, right: 0.54, bottom: 0.234),
        _line('210', left: 0.72, top: 0.21, right: 0.80, bottom: 0.234),
        // Row 2
        _line('阅读', left: 0.12, top: 0.26, right: 0.22, bottom: 0.284),
        _line('248.5', left: 0.42, top: 0.26, right: 0.54, bottom: 0.284),
        _line('225', left: 0.72, top: 0.26, right: 0.80, bottom: 0.284),
      ];

      final doc = analyzeOcrLayout(boxes);
      expect(doc.tableCount, 1);
      expect(doc.markdown, contains('| 科目 | 满分 | 得分 |'));
      expect(doc.markdown, contains('| --- | --- | --- |'));
      expect(doc.markdown, contains('| 听力 | 248.5 | 210 |'));
      expect(doc.markdown, contains('| 阅读 | 248.5 | 225 |'));
    });

    test('merges wrapped English paragraphs with hyphenation repair and splits indented new paragraphs', () {
      final boxes = <OcrLineBox>[
        _line(
          'Modern distributed systems rely on fault-toler-',
          left: 0.12,
          top: 0.12,
          right: 0.86,
          bottom: 0.142,
        ),
        _line(
          'ant replication protocols to preserve durability.',
          left: 0.12,
          top: 0.152,
          right: 0.72,
          bottom: 0.174,
        ),
        // First-line indent indicates a new paragraph
        _line(
          'However, consensus adds latency under cross-region links.',
          left: 0.19,
          top: 0.19,
          right: 0.86,
          bottom: 0.212,
        ),
      ];

      final doc = analyzeOcrLayout(boxes);
      expect(
        doc.markdown,
        contains(
          'Modern distributed systems rely on fault-tolerant replication protocols to preserve durability.',
        ),
      );
      expect(
        doc.markdown,
        contains('\n\nHowever, consensus adds latency under cross-region links.'),
      );
    });
  });
}
