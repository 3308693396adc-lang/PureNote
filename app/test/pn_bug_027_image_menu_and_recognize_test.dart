import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/ai/local_llm/llm_provider_router.dart';
import 'package:recording/markdown/html_codec.dart';
import 'package:recording/markdown/markdown_codec.dart';
import 'package:recording/model/document.dart';
import 'package:recording/scan/note_image_recognizer.dart';
import 'package:recording/scan/ocr_layout_formatter.dart';
import 'package:recording/scan/scan_service.dart';
import 'package:recording/scan/windows_image_clipboard.dart';
import 'package:recording/ui/image_recognize_dialog.dart';

OcrLineBox _box(
  String text, {
  required double l,
  required double t,
  required double r,
  required double b,
}) => OcrLineBox(text: text, left: l, top: t, right: r, bottom: b);

class _FakeScanService extends ScanService {
  _FakeScanService(this.ocrResult);

  final OcrText ocrResult;
  final List<Uint8List> savedPngs = [];
  final List<String> releasedPaths = [];
  var _seq = 0;

  @override
  Future<ScanImage> saveEdited(Uint8List bytes) async {
    savedPngs.add(bytes);
    final id = ++_seq;
    return ScanImage('fake-scan-$id.png', 100, 100, previewBytes: bytes);
  }

  @override
  Future<OcrText> recognize(ScanImage image, {bool latin = false}) async =>
      ocrResult;

  @override
  Future<void> release(ScanImage image) async {
    releasedPaths.add(image.path);
  }
}

void main() {
  group('PN-BUG-027 · OCR table/text reconstruction & layout robustness', () {
    test('reconstructs real heart-failure comparison screenshot into heading, paragraph, and 3x7 editable Markdown table', () {
      // Normalized line coordinates captured from the real medical study note screenshot.
      final realLines = <OcrLineBox>[
        _box('六 、 左 心 衰 与 右 心 衰 的 区 别', l: 0.031, t: 0.044, r: 0.423, b: 0.096),
        _box('这 部 分 需 要 你 能 够 闭 卷 复 述 。', l: 0.031, t: 0.143, r: 0.364, b: 0.183),
        _box('对 比 项 目', l: 0.030, t: 0.272, r: 0.122, b: 0.307),
        _box('左 心 衰', l: 0.352, t: 0.272, r: 0.421, b: 0.307),
        _box('右 心 衰', l: 0.745, t: 0.272, r: 0.815, b: 0.307),
        _box('主 要 病 理 改 变', l: 0.030, t: 0.382, r: 0.172, b: 0.417),
        _box('肺 循 环 淤 血', l: 0.352, t: 0.382, r: 0.468, b: 0.417),
        _box('体 循 环 淤 血', l: 0.745, t: 0.382, r: 0.862, b: 0.417),
        _box('突 出 表 现', l: 0.031, t: 0.492, r: 0.124, b: 0.528),
        _box('呼 吸 困 难', l: 0.352, t: 0.494, r: 0.445, b: 0.528),
        _box('身 体 低 垂 部 位 水 肿', l: 0.746, t: 0.492, r: 0.933, b: 0.528),
        _box('肺 部 表 现', l: 0.030, t: 0.604, r: 0.124, b: 0.638),
        _box('湿 啰 音 、 咳 嗽 、 咳 痰', l: 0.352, t: 0.604, r: 0.565, b: 0.638),
        _box('单 纯 右 心 衰 通 常 不 突 出', l: 0.745, t: 0.604, r: 0.981, b: 0.638),
        _box('颈 静 脉', l: 0.030, t: 0.714, r: 0.100, b: 0.748),
        _box('可 无 明 显 异 常', l: 0.352, t: 0.714, r: 0.492, b: 0.749),
        _box('怒 张', l: 0.746, t: 0.714, r: 0.791, b: 0.748),
        _box('肝 脏', l: 0.030, t: 0.825, r: 0.076, b: 0.860),
        _box('可 无 明 显 异 常', l: 0.352, t: 0.825, r: 0.492, b: 0.860),
        _box('肝 大 、 压 痛', l: 0.745, t: 0.825, r: 0.862, b: 0.860),
        _box('消 化 系 统', l: 0.031, t: 0.935, r: 0.124, b: 0.970),
        _box('相 对 不 突 出', l: 0.352, t: 0.935, r: 0.468, b: 0.970),
        _box('腹 胀 、 食 欲 减 退', l: 0.745, t: 0.935, r: 0.911, b: 0.970),
      ];

      final doc = analyzeOcrLayout(realLines);
      expect(doc.tableCount, 1);
      expect(doc.headingCount, 1);
      expect(doc.markdown, contains('## 六、左心衰与右心衰的区别'));
      expect(doc.markdown, contains('这部分需要你能够闭卷复述。'));
      expect(doc.markdown, contains('| 对比项目 | 左心衰 | 右心衰 |'));
      expect(doc.markdown, contains('| 主要病理改变 | 肺循环淤血 | 体循环淤血 |'));
      expect(doc.markdown, contains('| 突出表现 | 呼吸困难 | 身体低垂部位水肿 |'));
      expect(doc.markdown, contains('| 肺部表现 | 湿啰音、咳嗽、咳痰 | 单纯右心衰通常不突出 |'));
      expect(doc.markdown, contains('| 消化系统 | 相对不突出 | 腹胀、食欲减退 |'));

      // Verify full round-trip into TipTap editor HTML and back to Markdown stays editable (not protected).
      final html = recognizedMarkdownToEditorHtml(doc.markdown);
      expect(html, contains('<h2>六、左心衰与右心衰的区别</h2>'));
      expect(html, contains('<table><tbody>'));
      final blocks = htmlToBlocks(html);
      final table = blocks.whereType<TableBlock>().single;
      expect(table.rows.length, 7);
      expect(table.rows.first.length, 3);
      final savedMd = writeMarkdown(blocks);
      final reparsed = parseMarkdown(savedMd);
      expect(reparsed.protected, isFalse);
      expect(reparsed.blocks.whereType<TableBlock>().length, 1);
    });

    test('preserves wide-spaced tables (~3.2x row gap) and merges wrapped multi-line cell continuations without splitting the table', () {
      final lines = <OcrLineBox>[
        // Row 0 (header, height = 0.030)
        _box('项目', l: 0.05, t: 0.06, r: 0.16, b: 0.09),
        _box('左心衰', l: 0.35, t: 0.06, r: 0.45, b: 0.09),
        _box('右心衰', l: 0.68, t: 0.06, r: 0.78, b: 0.09),
        // Row 1 (gap = 0.095 -> 3.17x row height)
        _box('常见病因', l: 0.05, t: 0.185, r: 0.18, b: 0.215),
        _box('冠心病、高血压', l: 0.35, t: 0.185, r: 0.56, b: 0.215),
        _box('肺源性心脏病及', l: 0.68, t: 0.185, r: 0.90, b: 0.215),
        // Wrapped continuation line inside column 3 (tight gap = 0.012)
        _box('先心病多见', l: 0.68, t: 0.227, r: 0.84, b: 0.257),
        // Row 2 (gap = 0.095 -> 3.17x row height)
        _box('体征特点', l: 0.05, t: 0.352, r: 0.18, b: 0.382),
        _box('肺底湿啰音', l: 0.35, t: 0.352, r: 0.52, b: 0.382),
        _box('下肢凹陷性水肿', l: 0.68, t: 0.352, r: 0.90, b: 0.382),
      ];

      final doc = analyzeOcrLayout(lines);
      expect(doc.tableCount, 1);
      expect(doc.markdown, contains('| 项目 | 左心衰 | 右心衰 |'));
      expect(doc.markdown, contains('| 常见病因 | 冠心病、高血压 | 肺源性心脏病及先心病多见 |'));
      expect(doc.markdown, contains('| 体征特点 | 肺底湿啰音 | 下肢凹陷性水肿 |'));
    });

    test('converts plain text & bullet list images into clean text without false tables', () {
      final lines = <OcrLineBox>[
        _box('临床复习要点', l: 0.38, t: 0.05, r: 0.62, b: 0.095),
        _box('• 多呈凹陷性水肿', l: 0.08, t: 0.15, r: 0.42, b: 0.175),
        _box('• 能活动的患者常晨轻暮重', l: 0.08, t: 0.195, r: 0.56, b: 0.22),
        _box('• 严重时可能出现全身水肿及胸腹水', l: 0.08, t: 0.24, r: 0.66, b: 0.265),
      ];

      final doc = analyzeOcrLayout(lines);
      expect(doc.tableCount, 0);
      expect(doc.listItemCount, 3);
      expect(doc.markdown, contains('# 临床复习要点'));
      expect(doc.markdown, contains('- 多呈凹陷性水肿'));
      expect(doc.markdown, contains('- 严重时可能出现全身水肿及胸腹水'));
      expect(doc.markdown, isNot(contains('| --- |')));
    });
  });

  group('PN-BUG-027 · NoteImageRecognizer offline & loopback AI tests', () {
    test('preprocess encodes JPEG attachment to valid PNG for ScanService and cleans up temporary files', () async {
      final rawImg = img.Image(width: 240, height: 160);
      img.fill(rawImg, color: img.ColorRgb8(245, 245, 245));
      final jpegBytes = Uint8List.fromList(img.encodeJpg(rawImg, quality: 90));

      final fakeScan = _FakeScanService(
        OcrText(
          '标题\n正文段落',
          'Mock Local OCR',
          lines: [
            _box('心衰笔记', l: 0.35, t: 0.06, r: 0.65, b: 0.12),
            _box('左心衰以肺循环淤血为主。', l: 0.08, t: 0.20, r: 0.72, b: 0.24),
          ],
        ),
      );
      final recognizer = NoteImageRecognizer(scanService: fakeScan);
      final result = await recognizer.recognizeOffline(jpegBytes);

      expect(fakeScan.savedPngs.length, 1);
      final png = fakeScan.savedPngs.single;
      // Verify PNG signature magic bytes.
      expect(png.sublist(0, 8), [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
      expect(fakeScan.releasedPaths, ['fake-scan-1.png']);
      expect(result.engineLabel, 'Mock Local OCR');
      expect(result.markdown, contains('心衰笔记'));
      expect(result.markdown, contains('左心衰以肺循环淤血为主。'));
      expect(result.usedAi, isFalse);
    });

    test('real loopback TCP HttpServer verifies Vision AI & Text AI Polish requests, payloads, SSE parsing and H4-to-H3 sanitization', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);
      final capturedRequests = <({String method, String path, String auth, Map<String, dynamic> body})>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      server.listen((req) async {
        final rawBody = await utf8.decoder.bind(req).join();
        final decoded = jsonDecode(rawBody) as Map<String, dynamic>;
        capturedRequests.add((
          method: req.method,
          path: req.uri.path,
          auth: req.headers.value(HttpHeaders.authorizationHeader) ?? '',
          body: decoded,
        ));
        final messages = decoded['messages'] as List<dynamic>;
        final userMsg = messages.last as Map<String, dynamic>;
        final isVision = userMsg['content'] is List;
        final reply = isVision
            ? '```markdown\n#### 左心衰与右心衰\n\n| 项目 | 左心衰 | 右心衰 |\n| --- | --- | --- |\n| 肺部 | 湿啰音 | 不突出 |\n```'
            : '## 六、左心衰与右心衰的区别\n\n| 对比项目 | 左心衰 | 右心衰 |\n| --- | --- | --- |\n| 肺部表现 | 湿啰音、咳嗽、咳痰 | 单纯右心衰通常不突出 |';

        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
        req.response.write(
          'data: ${jsonEncode({'choices': [{'delta': {'content': reply}}]})}\n\n',
        );
        req.response.write('data: [DONE]\n\n');
        await req.response.close();
      });

      final baseUrl = 'http://127.0.0.1:${server.port}/v1';
      final sampleImg = img.Image(width: 64, height: 64);
      img.fill(sampleImg, color: img.ColorRgb8(255, 255, 255));
      final pngBytes = Uint8List.fromList(img.encodePng(sampleImg));

      final recognizer = NoteImageRecognizer(
        llmRouter: LlmProviderRouter(cloudClientFactory: DeepSeekClient.new),
        visionClientFactory: DeepSeekClient.new,
      );

      final visionProgress = <String>[];
      final visionRes = await recognizer.recognizeWithVisionAi(
        imageBytes: pngBytes,
        baseUrl: baseUrl,
        apiKey: 'sk-test-pn027-secret',
        model: 'gpt-4o-mini',
        onProgress: visionProgress.add,
      );
      expect(visionProgress, isNotEmpty);
      expect(visionRes.usedAi, isTrue);
      expect(visionRes.tableCount, 1);
      expect(visionRes.headingCount, 1);
      // Verify outer ```markdown fence stripped and H4 downgraded to H3 (editable without protected mode).
      expect(visionRes.markdown, isNot(contains('```')));
      expect(visionRes.markdown, startsWith('### 左心衰与右心衰'));
      expect(visionRes.markdown, contains('| 肺部 | 湿啰音 | 不突出 |'));
      expect(parseMarkdown(visionRes.markdown).protected, isFalse);

      final polishRes = await recognizer.polishOcrWithAi(
        ocrMarkdown: '## 六、左心衰与右心衰的区别 賣賣賣\n\n| 对比项目 | 左心衰 | 右心衰 |\n| --- | --- | --- |\n| 肺部表现 | 湿哕音、咳嗽、咳痰 | 单纯右心衰通常不突出 |',
        plainText: '六、左心衰与右心衰的区别',
        providerModelId: 'deepseek_cloud',
        cloudBaseUrl: baseUrl,
        cloudApiKey: 'sk-test-pn027-secret',
        cloudModelName: 'deepseek-chat',
      );
      expect(polishRes.usedAi, isTrue);
      expect(polishRes.tableCount, 1);
      expect(polishRes.markdown, contains('湿啰音、咳嗽、咳痰'));
      expect(polishRes.markdown, isNot(contains('賣賣賣')));

      expect(capturedRequests.length, 2);
      expect(capturedRequests[0].method, 'POST');
      expect(capturedRequests[0].path, '/v1/chat/completions');
      expect(capturedRequests[0].auth, 'Bearer sk-test-pn027-secret');
      final visionContent = (capturedRequests[0].body['messages'] as List).last['content'] as List;
      expect(visionContent.any((p) => p is Map && p['type'] == 'image_url'), isTrue);

      expect(capturedRequests[1].method, 'POST');
      expect(capturedRequests[1].path, '/v1/chat/completions');
      expect(capturedRequests[1].auth, 'Bearer sk-test-pn027-secret');
      expect(
        ((capturedRequests[1].body['messages'] as List).last['content'] as String),
        contains('湿哕音'),
      );
    });

    test('supportsVisionRecognitionModel detects common multimodal models and rejects plain text models', () {
      expect(supportsVisionRecognitionModel('https://api.deepseek.com', 'deepseek-flash'), isTrue);
      expect(supportsVisionRecognitionModel('https://api.openai.com/v1', 'gpt-4o'), isTrue);
      expect(supportsVisionRecognitionModel('https://openrouter.ai/api/v1', 'qwen2.5-vl-72b'), isTrue);
      expect(supportsVisionRecognitionModel('https://api.deepseek.com', 'deepseek-chat'), isFalse);
      expect(supportsVisionRecognitionModel('not-a-url', 'gpt-4o'), isFalse);
    });
  });

  group('PN-BUG-027 · ImageRecognizeDialog widget & Windows clipboard encoding', () {
    final testPng = Uint8List.fromList(
      img.encodePng(img.Image(width: 80, height: 60)),
    );

    testWidgets('auto-recognizes image, previews table, toggles edit/plain modes, and returns replace or insertBelow', (tester) async {
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeScan = _FakeScanService(
        OcrText(
          '对比项目 左心衰 右心衰\n主要病理改变 肺循环淤血 体循环淤血',
          'Mock Local OCR',
          lines: [
            _box('对比项目', l: 0.04, t: 0.10, r: 0.20, b: 0.15),
            _box('左心衰', l: 0.38, t: 0.10, r: 0.50, b: 0.15),
            _box('右心衰', l: 0.72, t: 0.10, r: 0.84, b: 0.15),
            _box('主要病理改变', l: 0.04, t: 0.24, r: 0.24, b: 0.29),
            _box('肺循环淤血', l: 0.38, t: 0.24, r: 0.56, b: 0.29),
            _box('体循环淤血', l: 0.72, t: 0.24, r: 0.90, b: 0.29),
          ],
        ),
      );

      ImageRecognizeDialogResult? captured;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () async {
                    captured = await showDialog<ImageRecognizeDialogResult>(
                      context: context,
                      builder: (_) => ImageRecognizeDialog(
                        imageBytes: testPng,
                        recognizer: NoteImageRecognizer(scanService: fakeScan),
                      ),
                    );
                  },
                  child: const Text('OPEN'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pumpAndSettle();

      // Auto-recognized table preview & badge should appear immediately.
      expect(find.text('表格 ×1'), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-markdown-table')), findsOneWidget);

      // Switch to Edit tab and verify Markdown table is editable.
      await tester.tap(find.byKey(const ValueKey('image-recognize-edit-tab')));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('image-recognize-editor-field')),
      );
      expect(field.controller!.text, contains('| 对比项目 | 左心衰 | 右心衰 |'));

      // Toggle to Plain Text and back to Structured.
      await tester.tap(find.byKey(const ValueKey('image-recognize-plain-chip')));
      await tester.pumpAndSettle();
      expect(field.controller!.text, isNot(contains('| --- |')));
      await tester.tap(find.byKey(const ValueKey('image-recognize-structured-chip')));
      await tester.pumpAndSettle();
      expect(field.controller!.text, contains('| 对比项目 | 左心衰 | 右心衰 |'));

      // Click Replace Image and verify returned payload.
      await tester.tap(find.byKey(const ValueKey('image-recognize-replace-btn')));
      await tester.pumpAndSettle();
      expect(captured, isNotNull);
      expect(captured!.mode, ImageRecognizeApplyMode.replaceImage);
      expect(captured!.markdown, contains('| 主要病理改变 | 肺循环淤血 | 体循环淤血 |'));

      // Reopen and click Insert Below.
      await tester.tap(find.text('OPEN'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('image-recognize-insert-below-btn')));
      await tester.pumpAndSettle();
      expect(captured!.mode, ImageRecognizeApplyMode.insertBelow);
      expect(tester.takeException(), isNull);
    });

    test('encodeImageToWindowsClipboardPayloadSync builds valid 32-bit bottom-up DIB and PNG payloads', () {
      final canvas = img.Image(width: 4, height: 3, numChannels: 4);
      // Top-left pixel (x=0, y=0) = opaque red (255, 0, 0, 255)
      canvas.setPixelRgba(0, 0, 255, 0, 0, 255);
      // Bottom-left pixel (x=0, y=2) = transparent -> should composite to white (255, 255, 255)
      canvas.setPixelRgba(0, 2, 0, 0, 0, 0);
      final srcPng = Uint8List.fromList(img.encodePng(canvas));

      final payload = encodeImageToWindowsClipboardPayloadSync(srcPng);
      expect(payload.width, 4);
      expect(payload.height, 3);
      expect(payload.dibBytes.length, 40 + 4 * 3 * 4);
      final hdr = ByteData.sublistView(payload.dibBytes, 0, 40);
      expect(hdr.getUint32(0, Endian.little), 40); // biSize
      expect(hdr.getInt32(4, Endian.little), 4); // biWidth
      expect(hdr.getInt32(8, Endian.little), 3); // biHeight (positive bottom-up)
      expect(hdr.getUint16(12, Endian.little), 1); // biPlanes
      expect(hdr.getUint16(14, Endian.little), 32); // biBitCount
      expect(hdr.getUint32(16, Endian.little), 0); // BI_RGB
      // Bottom-up row 0 corresponds to y=2 (transparent -> white BGRA)
      expect(payload.dibBytes.sublist(40, 44), [255, 255, 255, 255]);
      // Bottom-up last row (row 2) corresponds to y=0 (opaque red -> BGRA 0, 0, 255, 255)
      final topLeftOffset = 40 + 2 * 4 * 4;
      expect(payload.dibBytes.sublist(topLeftOffset, topLeftOffset + 4), [0, 0, 255, 255]);
      // PNG format payload keeps PNG magic signature.
      expect(payload.pngBytes.sublist(0, 4), [0x89, 0x50, 0x4e, 0x47]);
    });

    test('note_editor_page _imageActions no longer opens a bottom sheet and wires in-place menu & replace handlers', () {
      final src = File('lib/ui/note_editor_page.dart').readAsStringSync();
      final start = src.indexOf('Future<void> _imageActions(');
      final end = src.indexOf('Future<void> _save({', start);
      expect(start, greaterThan(0));
      expect(end, greaterThan(start));
      final section = src.substring(start, end);
      expect(section, isNot(contains('showModalBottomSheet')));
      expect(section, contains('copyImageToWindowsClipboard'));
      expect(section, contains('ImageRecognizeDialog'));
      expect(section, contains('replaceImageWithHtml'));
      expect(section, contains('insertHtmlAfterImage'));
      expect(src, contains("if (action == 'menu')"));
    });
  });
}
