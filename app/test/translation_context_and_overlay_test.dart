import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/ai/sse.dart';
import 'package:recording/ai/translation_service.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/translation_dialog.dart';

class _FakeDeepSeekClient extends DeepSeekClient {
  _FakeDeepSeekClient({
    required this.chunks,
    this.onRequest,
  });

  final List<String> chunks;
  final void Function(String systemPrompt, String userPrompt)? onRequest;

  @override
  Future<void> stream({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    String? systemPrompt,
    AiCancelToken? cancelToken,
  }) async {
    onRequest?.call(
      systemPrompt ?? '',
      messages.isEmpty ? '' : messages.last.content,
    );
    for (final chunk in chunks) {
      if (cancelToken?.isCancelled == true) break;
      onDelta(ChatDelta(content: chunk));
    }
  }

  @override
  void close() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Context-aware translation prompts & parsing', () {
    test('isShortContextualSelection distinguishes single words/phrases from clauses/sentences', () {
      expect(isShortContextualSelection('organic'), isTrue);
      expect(isShortContextualSelection('arrive'), isTrue);
      expect(isShortContextualSelection('pull requests'), isTrue);
      expect(isShortContextualSelection('feels organic,'), isTrue);
      expect(isShortContextualSelection('有生命力的'), isTrue);

      expect(
        isShortContextualSelection('code used to arrive a few pull requests'),
        isFalse,
      );
      expect(
        isShortContextualSelection('and it almost feels organic,'),
        isFalse,
      );
      expect(
        isShortContextualSelection('Hello world. Second sentence.'),
        isFalse,
      );
    });

    test('normalizeTranslationContext preserves <<<...>>> anchor and avoids partial word matches', () {
      const anchored =
          'Code grows continuously\nand it almost feels <<<organic>>>,\nlike a living system.';
      final kept = normalizeTranslationContext('organic', anchored);
      expect(kept, contains('<<<organic>>>'));
      expect(kept, contains('Code grows continuously'));
      expect(kept, contains('like a living system.'));

      // Plain context without markers should anchor the standalone word "in",
      // NOT the substring "in" inside "thinking".
      const plain = 'She kept thinking about it in class.';
      final autoAnchored = normalizeTranslationContext('in', plain);
      expect(autoAnchored, 'She kept thinking about it <<<in>>> class.');

      // Identical text without surrounding words produces null context.
      expect(normalizeTranslationContext('organic', 'organic'), isNull);
      expect(normalizeTranslationContext('organic', '<<<organic>>>'), isNull);
    });

    test('buildTranslationPrompts instructs context-bound translation for words and faithful clauses', () {
      final wordPrompts = buildTranslationPrompts(
        text: 'organic',
        context:
            'Now the codebase evolves continuously\nand it almost feels <<<organic>>>,\nlike a living system.',
        target: TranslationTarget.zh,
      );
      expect(wordPrompts.systemPrompt, contains('<<<...>>>'));
      expect(wordPrompts.systemPrompt, contains('严禁脱离上下文'));
      expect(wordPrompts.systemPrompt, contains('语境：'));
      expect(wordPrompts.userPrompt, contains('<<<organic>>>'));
      expect(wordPrompts.userPrompt, contains('待翻译词/短语'));

      final clausePrompts = buildTranslationPrompts(
        text: 'code used to arrive a few pull requests',
        context:
            '[3:45] <<<code used to arrive a few pull requests>>> at a time, and people reviewed every line.',
        target: TranslationTarget.zh,
      );
      expect(clausePrompts.systemPrompt, contains('忠实原文核心动词'));
      expect(clausePrompts.systemPrompt, contains('切勿把上下文的其他部分一起翻译出来'));
      expect(
        clausePrompts.userPrompt,
        contains('<<<code used to arrive a few pull requests>>> at a time'),
      );

      final noCtxPrompts = buildTranslationPrompts(
        text: 'organic',
        context: null,
        target: TranslationTarget.zh,
      );
      expect(noCtxPrompts.userPrompt, 'organic');
      expect(noCtxPrompts.systemPrompt, isNot(contains('语境：')));
    });

    test('parseTranslationResponse separates translation and context note cleanly without streaming flicker', () {
      final fullZh = parseTranslationResponse(
        '有生命力的\n语境：常见本义为“有机的”，此处形容系统像生命体一样自然生长。',
      );
      expect(fullZh.translation, '有生命力的');
      expect(
        fullZh.contextNote,
        '常见本义为“有机的”，此处形容系统像生命体一样自然生长。',
      );
      expect(fullZh.hasContextNote, isTrue);

      final fullEn = parseTranslationResponse(
        'arrive incrementally\nContext: Literally "arrive", used here for code landing in small PR batches.',
      );
      expect(fullEn.translation, 'arrive incrementally');
      expect(
        fullEn.contextNote,
        'Literally "arrive", used here for code landing in small PR batches.',
      );

      // Streaming mode suppresses half-emitted marker labels at line start.
      final partialMarker = parseTranslationResponse(
        '有生命力的\n语境',
        streaming: true,
      );
      expect(partialMarker.translation, '有生命力的');
      expect(partialMarker.contextNote, isEmpty);

      final partialEnMarker = parseTranslationResponse(
        'natural and alive\nCont',
        streaming: true,
      );
      expect(partialEnMarker.translation, 'natural and alive');
      expect(partialEnMarker.contextNote, isEmpty);

      // Strips stray markers or leading labels if emitted by a model.
      final messy = parseTranslationResponse('```\n译文：<<<陆续到来>>>\n```');
      expect(messy.translation, '陆续到来');
      expect(messy.contextNote, isEmpty);
    });

    test('TranslationService isolates cache entries by surrounding context', () async {
      var calls = 0;
      final capturedUserPrompts = <String>[];
      final service = TranslationService(
        clientFactory: () {
          calls++;
          return _FakeDeepSeekClient(
            chunks: calls == 1
                ? ['有机的\n语境：此处指无农药种植的有机蔬果。']
                : ['有生命力的\n语境：此处形容代码像生命体一样自然生长。'],
            onRequest: (_, userPrompt) => capturedUserPrompts.add(userPrompt),
          );
        },
      );

      final r1 = await service.translateStream(
        text: 'organic',
        context: 'We bought <<<organic>>> vegetables from the local farm.',
        baseUrl: 'https://api.deepseek.com',
        apiKey: 'sk-test-key',
        model: 'deepseek-chat',
        onProgress: (_) {},
      );
      final r2 = await service.translateStream(
        text: 'organic',
        context: 'The codebase evolves and it almost feels <<<organic>>>.',
        baseUrl: 'https://api.deepseek.com',
        apiKey: 'sk-test-key',
        model: 'deepseek-chat',
        onProgress: (_) {},
      );

      expect(calls, 2);
      expect(capturedUserPrompts, hasLength(2));
      expect(capturedUserPrompts[0], contains('<<<organic>>> vegetables'));
      expect(capturedUserPrompts[1], contains('almost feels <<<organic>>>'));
      expect(parseTranslationResponse(r1).translation, '有机的');
      expect(parseTranslationResponse(r2).translation, '有生命力的');

      // Re-translating with the same context hits cache.
      final r2Cached = await service.translateStream(
        text: 'organic',
        context: 'The codebase evolves and it almost feels <<<organic>>>.',
        baseUrl: 'https://api.deepseek.com',
        apiKey: 'sk-test-key',
        model: 'deepseek-chat',
        onProgress: (_) {},
      );
      expect(calls, 2);
      expect(r2Cached, r2);
    });
  });

  group('Selection translation dialog layout & actions', () {
    testWidgets(
      'displays context badge + nuance note, uses clean translation for Replace, includes note for Annotation, and lays out buttons horizontally on narrow phone screens',
      (tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        String? replacedPayload;
        String? annotatedPayload;
        final service = TranslationService(
          clientFactory: () => _FakeDeepSeekClient(
            chunks: const [
              '有生命力的\n',
              '语境：本义“有机的”，此处形容系统自然演进。',
            ],
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      showSelectionTranslationDialog(
                        context: context,
                        sourceText: 'organic',
                        surroundingContext:
                            'and it almost feels <<<organic>>>, like a living system.',
                        baseUrl: 'https://api.deepseek.com',
                        apiKey: 'sk-test-key',
                        model: 'deepseek-chat',
                        service: service,
                        onReplace: (value) async {
                          replacedPayload = value;
                          return true;
                        },
                        onSaveAsAnnotation: (value) async {
                          annotatedPayload = value;
                          return true;
                        },
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('translate-context-badge')),
          findsOneWidget,
        );
        expect(find.text('有生命力的'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('translate-context-note')),
          findsOneWidget,
        );
        expect(find.textContaining('本义“有机的”'), findsOneWidget);

        // Verify compact phone action buttons sit on 2 balanced horizontal rows
        // rather than 4 vertically stacked right-aligned buttons.
        final copyRect = tester.getRect(
          find.byKey(const ValueKey('translate-copy-btn')),
        );
        final replaceRect = tester.getRect(
          find.byKey(const ValueKey('translate-replace-btn')),
        );
        final saveRect = tester.getRect(
          find.byKey(const ValueKey('translate-save-annotation-btn')),
        );
        expect((copyRect.center.dy - replaceRect.center.dy).abs(), lessThan(4));
        expect(replaceRect.left, greaterThan(copyRect.right - 1));
        expect(saveRect.top, greaterThan(copyRect.bottom - 1));

        // Replace passes ONLY the clean translation (never the context note).
        await tester.tap(find.byKey(const ValueKey('translate-replace-btn')));
        await tester.pumpAndSettle();
        expect(replacedPayload, '有生命力的');

        // Reopen and verify Save as Annotation includes the helpful context note.
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('translate-save-annotation-btn')),
        );
        await tester.pumpAndSettle();
        expect(
          annotatedPayload,
          '有生命力的\n语境：本义“有机的”，此处形容系统自然演进。',
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
