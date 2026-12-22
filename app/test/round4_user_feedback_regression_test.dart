import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/mindmap/mindmap_models.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/settings/home_motto_pref.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/home_atelier_header.dart';
import 'package:recording/ui/home_motto_settings_page.dart';
import 'package:recording/ui/mindmap_canvas.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _TestSettings extends AppSettings {
  _TestSettings(String path) : super(vaultPath: path);
  @override
  Future<void> save() async {}
}

class _KeySecrets extends SecretStore {
  _KeySecrets(this.value);
  final String? value;
  @override
  Future<String?> read() async => value;
}

Widget _wrapZh(Widget child) => MaterialApp(
  locale: const Locale('zh'),
  supportedLocales: const [Locale('zh'), Locale('en')],
  localizationsDelegates: const [
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  theme: ThemeData.light(useMaterial3: true),
  home: child,
);

void main() {
  group('Round 4 User Feedback Regression Suite', () {
    testWidgets(
      '1) Multi-style clock gallery (5 styles), single-box auto-split paste & curated default presets',
      (tester) async {
        tester.view.physicalSize = const Size(430, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('r4-clock-'),
        ))!;
        addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));

        final repo = VaultRepository(DirectoryVaultFs(root));
        final settings = _TestSettings(root.path);
        final host = AppHost(
          library: LibraryController(repo),
          settings: settings,
          server: VaultServer(repo.fs),
          secrets: _KeySecrets(null),
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          onSettingsChanged: () async {},
        );
        addTearDown(host.dispose);

        await tester.pumpWidget(_wrapZh(HomeMottoSettingsPage(host: host)));
        await tester.pumpAndSettle();

        // All 5 clock styles render cleanly and switch immediately
        for (final style in homeClockStyles) {
          final card = find.byKey(ValueKey('clock-style-$style'));
          expect(card, findsOneWidget);
          await tester.tap(card);
          await tester.pumpAndSettle();
          expect(settings.homeMotto.clockStyle, style);
        }

        // Single text box auto-splits pasted prose; no separate 3-box inputs
        expect(find.byKey(const ValueKey('motto-phrase-input-0')), findsNothing);
        final input = find.byKey(const ValueKey('motto-text-input'));
        expect(input, findsOneWidget);

        // Tap a curated default preset chip -> updates text and phrases directly
        final presetChip = find.byKey(const ValueKey('motto-preset-2'));
        await tester.ensureVisible(presetChip);
        await tester.tap(presetChip);
        await tester.pumpAndSettle();
        expect(settings.homeMotto.phrases, ['日拱一卒', '功不唐捐']);

        // Paste an unpunctuated long Chinese sentence -> auto-splits into 2 balanced lines
        await tester.ensureVisible(input);
        await tester.enterText(input, '长风破浪会有时直挂云帆济沧海');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(settings.homeMotto.phrases.length, 2);

        // Render HomeAtelierHeader directly with each clock style without overflow
        for (final style in homeClockStyles) {
          await tester.pumpWidget(
            _wrapZh(
              Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 390,
                    child: HomeAtelierHeader(
                      pref: settings.homeMotto.copyWith(clockStyle: style),
                      fixedNow: DateTime(2026, 11, 24, 9, 50, 12),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      '2) MindMapCanvasView pans & zooms smoothly with zero unnecessary widget rebuilds on typical maps',
      (tester) async {
        tester.view.physicalSize = const Size(900, 680);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final doc = MindMapDocument(
          id: 'mm_perf',
          title: '性能优化脑图',
          bookPath: '',
          root: MindMapNode(
            id: 'root',
            title: '核心主题',
            children: [
              for (var i = 0; i < 6; i++)
                MindMapNode(
                  id: 'b_$i',
                  title: '分支 $i',
                  children: [
                    for (var j = 0; j < 6; j++)
                      MindMapNode(id: 'n_${i}_$j', title: '子节点 $i-$j'),
                  ],
                ),
            ],
          ),
          createdAt: '2026-11-24T00:00:00Z',
          updatedAt: '2026-11-24T00:00:00Z',
        );
        final layout = MindMapTreeLayout.compute(doc);
        final controller = TransformationController();
        addTearDown(controller.dispose);

        var parentBuilds = 0;
        await tester.pumpWidget(
          _wrapZh(
            Scaffold(
              body: Builder(
                builder: (context) {
                  parentBuilds++;
                  return MindMapCanvasView(
                    document: doc,
                    layout: layout,
                    selectedNodeId: null,
                    multiSelectedSiblingIds: const {},
                    linkingFromNodeId: null,
                    transformationController: controller,
                    onViewportChanged: () {},
                    onSelectNode: (_) {},
                    onToggleMultiSelectNode: (_) {},
                    onRenameNode: (_, _) {},
                    onToggleCollapse: (_) {},
                    onMoveNode: (_) {},
                    onDropDeckMaterial: (_, _) {},
                    onTapAnchor: (_) {},
                    onTapCrossLink: (_) {},
                    onTapSummaryGroup: (_) {},
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final buildsAfterMount = parentBuilds;

        // Simulate 20 rapid pan & zoom matrix updates
        for (var i = 1; i <= 20; i++) {
          final scale = 0.8 + i * 0.03;
          controller.value = Matrix4.identity()
            ..translateByDouble(-120.0 - i * 18.0, -80.0 - i * 12.0, 0.0, 1.0)
            ..scaleByDouble(scale, scale, 1.0, 1.0);
          await tester.pump(const Duration(milliseconds: 16));
        }

        expect(parentBuilds, buildsAfterMount);
        expect(find.byKey(const ValueKey('mindmap-pos-root')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '3) MindMap zoom (mouse wheel & zoom buttons, including below 100% and off-center) keeps focal scene point strictly stationary with zero drift',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final doc = MindMapDocument(
          id: 'mm_zoom_stability',
          title: '缩放稳定脑图',
          bookPath: '',
          root: MindMapNode(
            id: 'root',
            title: '核心主题',
            children: [
              for (var i = 0; i < 12; i++)
                MindMapNode(
                  id: 'b_$i',
                  title: '分支 $i',
                  children: [
                    for (var j = 0; j < 6; j++)
                      MindMapNode(id: 'n_${i}_$j', title: '节点 $i-$j'),
                  ],
                ),
            ],
          ),
          createdAt: '2026-11-28T00:00:00Z',
          updatedAt: '2026-11-28T00:00:00Z',
        );
        final layout = MindMapTreeLayout.compute(doc);
        final controller = TransformationController();
        addTearDown(controller.dispose);
        final canvasKey = GlobalKey<MindMapCanvasViewState>();

        await tester.pumpWidget(
          _wrapZh(
            Scaffold(
              body: MindMapCanvasView(
                key: canvasKey,
                document: doc,
                layout: layout,
                selectedNodeId: null,
                multiSelectedSiblingIds: const {},
                linkingFromNodeId: null,
                transformationController: controller,
                onViewportChanged: () {},
                onSelectNode: (_) {},
                onToggleMultiSelectNode: (_) {},
                onRenameNode: (_, _) {},
                onToggleCollapse: (_) {},
                onMoveNode: (_) {},
                onDropDeckMaterial: (_, _) {},
                onTapAnchor: (_) {},
                onTapCrossLink: (_) {},
                onTapSummaryGroup: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Center content at 100%, then pan far off-center to stress boundary behavior.
        canvasKey.currentState!.centerContent(const Size(1280, 820), scale: 0.9);
        await tester.pump();
        expect(controller.value.getMaxScaleOnAxis(), closeTo(0.9, 1e-6));
        expect(mindMapMatrixScale(controller.value), closeTo(0.9, 1e-6));

        // Repeatedly zoom out below 100% and back in via mindMapZoomAroundPoint (toolbar +/- path).
        const viewportCenter = Offset(640, 410);
        final sceneAtCenterBefore = controller.toScene(viewportCenter);
        for (var i = 0; i < 8; i++) {
          controller.value = mindMapZoomAroundPoint(
            controller.value,
            factor: 0.85,
            focalPoint: viewportCenter,
          );
          await tester.pump();
          expect(
            controller.value.getMaxScaleOnAxis(),
            closeTo(mindMapMatrixScale(controller.value), 1e-6),
          );
        }
        expect(mindMapMatrixScale(controller.value), closeTo(0.25, 1e-6));
        final sceneAtCenterZoomedOut = controller.toScene(viewportCenter);
        expect(
          (sceneAtCenterZoomedOut - sceneAtCenterBefore).distance,
          lessThan(0.01),
          reason: 'Zooming out to 25% must not drift the center focal point',
        );

        for (var i = 0; i < 12; i++) {
          controller.value = mindMapZoomAroundPoint(
            controller.value,
            factor: 1.18,
            focalPoint: viewportCenter,
          );
          await tester.pump();
        }
        expect(mindMapMatrixScale(controller.value), greaterThan(1.5));
        final sceneAtCenterZoomedIn = controller.toScene(viewportCenter);
        expect(
          (sceneAtCenterZoomedIn - sceneAtCenterBefore).distance,
          lessThan(0.01),
          reason: 'Zooming back in after 25% must not drift the focal point',
        );

        // Now test real mouse wheel PointerScrollEvent at an off-center cursor position,
        // even after panning far away from origin (where finite boundaryMargin used to pull the map).
        controller.value = mindMapTransformMatrix(tx: -4200, ty: -3100, scale: 1.0);
        await tester.pump();

        const cursor = Offset(320, 230);
        final positionedPointer = TestPointer(1, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(positionedPointer.hover(cursor));
        await tester.pump();
        final sceneUnderCursorStart = controller.toScene(cursor);
        final scaleBeforeWheel = mindMapMatrixScale(controller.value);

        for (var i = 0; i < 6; i++) {
          await tester.sendEventToBinding(
            positionedPointer.scroll(const Offset(0, 120)),
          );
          await tester.pump();
        }
        final scaleAfterWheelOut = mindMapMatrixScale(controller.value);
        expect(scaleAfterWheelOut, lessThan(scaleBeforeWheel));
        expect(scaleAfterWheelOut, lessThan(0.5));
        expect(
          controller.value.getMaxScaleOnAxis(),
          closeTo(scaleAfterWheelOut, 1e-6),
        );
        expect(
          (controller.toScene(cursor) - sceneUnderCursorStart).distance,
          lessThan(0.05),
          reason:
              'Mouse wheel zoom-out must anchor strictly at the cursor without drifting or boundary pull',
        );

        for (var i = 0; i < 6; i++) {
          await tester.sendEventToBinding(
            positionedPointer.scroll(const Offset(0, -120)),
          );
          await tester.pump();
        }
        expect(
          mindMapMatrixScale(controller.value),
          closeTo(scaleBeforeWheel, 0.02),
        );
        expect(
          (controller.toScene(cursor) - sceneUnderCursorStart).distance,
          lessThan(0.05),
          reason:
              'Mouse wheel zoom-in must return cleanly to the same scene point under cursor',
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
