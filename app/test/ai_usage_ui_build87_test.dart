import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/ai_usage.dart';
import 'package:recording/ui/ai_usage_badge.dart';
import 'package:recording/ui/compact_more_menu.dart';

void main() {
  testWidgets(
    'menu initially shows four actions and scrolling reaches the last',
    (tester) async {
      var selected = -1;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CompactMoreMenu<int>(
              tooltip: 'More',
              onSelected: (value) => selected = value,
              itemBuilder: (_) => [
                for (var i = 0; i < 10; i++)
                  PopupMenuItem(value: i, child: Text('Action $i')),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      expect(find.text('Action 0').hitTestable(), findsOneWidget);
      expect(find.text('Action 3').hitTestable(), findsOneWidget);
      expect(find.text('Action 4').hitTestable(), findsNothing);
      await tester.drag(find.text('Action 2'), const Offset(0, -400));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Action 9').hitTestable());
      await tester.pumpAndSettle();
      expect(selected, 9);
    },
  );

  testWidgets('missing usage renders unknown, never a zero price', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: AiUsageBadge(usage: AiUsage(missing: 1))),
      ),
    );
    expect(find.textContaining('unavailable'), findsOneWidget);
    expect(find.textContaining('0.0000'), findsNothing);
  });
}
