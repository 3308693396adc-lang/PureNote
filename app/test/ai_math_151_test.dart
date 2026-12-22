import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ui/ai_markdown.dart';

const examples = r'''
# 数学解答 Mathematics
中文与 $a^2+b^2=c^2$ 混排。

$$ \frac{(\sqrt{5}-1)^3}{\sqrt{5}+1} $$

$$ a^2+b^2=(a+b)^2-2ab $$

$$
\frac{a+b}{c}
$$

$$
\sqrt{5},\quad \frac{1}{2},\quad x^2,\quad x_i,\quad \alpha+\beta
$$

$$
\begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}
$$

| 公式 | Explanation |
| --- | --- |
| $x_i^2$ | **平方** and *power* |

## English grammar
1. **Subject** + verb.
2. Use *an* before a vowel sound.

### 医学知识（渲染测试文本）
> 这是用于验证排版的示例。

- paragraph 中文 English
- second item

```bash
echo "$HOME costs $5"
```
Inline code: `$not_math$`.
''';

void main() {
  testWidgets('real screenshot formulas, matrices, tables and code render', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: RepaintBoundary(
              key: key,
              child: const Padding(
                padding: EdgeInsets.all(20),
                child: AiMarkdown(examples),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Math), findsNWidgets(7));
    expect(find.textContaining(r'\frac'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final picture = await boundary.toImage();
      final data = await picture.toByteData(format: ui.ImageByteFormat.png);
      final path = Platform.environment['RECORDING_QA_SCREENSHOT'];
      if (path != null) {
        await File(path).writeAsBytes(data!.buffer.asUint8List());
      }
      picture.dispose();
    });
  });
  testWidgets(
    'unfinished or invalid formulas preserve source without crashes',
    (tester) async {
      for (final input in [
        r'中文 $x',
        '\$\$\n\\frac{1}{',
        r'$\notARealCommand{abc}$',
        r'`$not_math$`',
        r'Prices are $5 and $10.',
        '```\n\$x\$\n```',
      ]) {
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: AiMarkdown(input))),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: input);
        if (input.contains('not_math') || input.contains('```') || input.startsWith('Prices')) {
          expect(find.byType(Math), findsNothing);
        }
      }
    },
  );
  testWidgets('long answer remains renderable and final formula complete', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AiMarkdown(
              '${List.filled(80, 'Paragraph 中文 English **bold**.').join('\n\n')}\n\n\$x^2\$',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Math), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
