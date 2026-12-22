import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/l10n/ui_text.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/ai_markdown.dart';
import 'package:recording/ui/components.dart';

void main() {
  test(
    'language and effect preferences round-trip and preserve unknown fields',
    () {
      final old = AppSettings.fromJson({
        'futureField': {'kept': true},
      });
      expect(old.language, 'system');
      expect(old.glassEffects, 'light');
      old.language = 'zh';
      old.glassEffects = 'reduced';
      final restored = AppSettings.fromJson(old.toJson());
      expect(restored.language, 'zh');
      expect(restored.glassEffects, 'reduced');
      expect(restored.toJson()['futureField'], {'kept': true});
      final future = AppSettings.fromJson({
        'language': 'future',
        'glassEffects': 'future',
      });
      expect(future.toJson()['language'], 'future');
      expect(future.toJson()['glassEffects'], 'future');
      restored.lowMemoryDevice = true;
      expect(restored.effectiveGlassEffects, 'reduced');
      expect(restored.toJson().containsKey('lowMemoryDevice'), isFalse);
    },
  );

  testWidgets('locale updates UI labels without translating user content', (
    tester,
  ) async {
    Widget page(Locale locale) => MaterialApp(
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const Scaffold(
        body: Column(
          children: [
            UiText('Settings'),
            Text('Settings'),
            UiText('Recent'),
            UiText('Favorites'),
            UiText('Search'),
          ],
        ),
      ),
    );
    await tester.pumpWidget(page(const Locale('en')));
    expect(find.text('Settings'), findsNWidgets(2));
    await tester.pumpWidget(page(const Locale('zh', 'CN')));
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('最近'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('搜索'), findsOneWidget);
  });

  testWidgets('action sheets preserve names while translating marked labels', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('zh', 'CN'),
        supportedLocales: [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: ActionSheet<String>(
            title: 'Example',
            actions: [
              RecordingAction(
                'system',
                Icons.settings,
                'Settings',
                localizeTitle: true,
              ),
              RecordingAction('user', Icons.folder, 'Settings'),
            ],
          ),
        ),
      ),
    );
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('glass modes and reduced-motion preference control blur', (
    tester,
  ) async {
    Widget page(String mode, {bool reducedMotion = false}) => MaterialApp(
      theme: recordingTheme(Brightness.light, glassEffects: mode),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reducedMotion),
        child: const Scaffold(body: GlassSurface(child: Text('Content'))),
      ),
    );
    await tester.pumpWidget(page('full'));
    expect(find.byType(BackdropFilter), findsOneWidget);
    await tester.pumpWidget(page('light'));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
    await tester.pumpWidget(page('reduced'));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);
    await tester.pumpWidget(page('full', reducedMotion: true));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets(
    'AI Markdown renders formatting and does not load remote images',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AiMarkdown(
                '# Heading\n\n**bold** and *italic*\n\n- item\n\n> quote\n\n```dart\nprint(1);\n```\n\n![diagram](https://example.invalid/pixel.png)',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final rendered = [
        ...tester
            .widgetList<RichText>(find.byType(RichText))
            .map((e) => e.text.toPlainText()),
        ...tester
            .widgetList<SelectableText>(find.byType(SelectableText))
            .map((e) => e.data ?? e.textSpan?.toPlainText() ?? ''),
      ].join('\n');
      for (final word in [
        'Heading',
        'bold',
        'italic',
        'item',
        'quote',
        'print(1);',
      ]) {
        expect(rendered, contains(word));
      }
      expect(rendered, isNot(contains('**bold**')));
      expect(
        find.byWidgetPredicate((w) => w is Image && w.image is NetworkImage),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
