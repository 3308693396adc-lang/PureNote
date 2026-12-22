import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/desktop_library.dart';
import 'package:recording/ui/desktop_motion.dart';
import 'package:recording/ui/desktop_workspace.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

double _dampingRatio(SpringDescription spring) =>
    spring.damping / (2.0 * math.sqrt(spring.mass * spring.stiffness));

double _maxCurveValue(Curve curve, {int samples = 200}) {
  var peak = 0.0;
  for (var i = 0; i <= samples; i++) {
    final t = i / samples;
    final v = curve.transform(t);
    if (v > peak) peak = v;
  }
  return peak;
}

bool _isHarshOpaqueWhite(Color color) =>
    color.r >= 0.98 && color.g >= 0.98 && color.b >= 0.98 && color.a >= 0.65;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  group('PN-BUG-029 Restrained spring physics & curve overshoot bounds', () {
    test('LiquidSpring descriptions are cleanly damped (zeta >= 0.80)', () {
      for (final entry in <(String, SpringDescription)>[
        ('snappy', LiquidSpring.snappy),
        ('bouncy', LiquidSpring.bouncy),
        ('drawer', LiquidSpring.drawer),
        ('gentle', LiquidSpring.gentle),
      ]) {
        final zeta = _dampingRatio(entry.$2);
        expect(
          zeta,
          greaterThanOrEqualTo(0.80),
          reason: 'LiquidSpring.${entry.$1} damping ratio $zeta is too bouncy',
        );
      }
    });

    test('DesktopMotion.springSidebar has strictly zero overshoot and other curves stay restrained', () {
      var prev = 0.0;
      for (var i = 0; i <= 100; i++) {
        final t = i / 100.0;
        final v = DesktopMotion.springSidebar.transform(t);
        expect(
          v,
          lessThanOrEqualTo(1.0 + 1e-6),
          reason: 'springSidebar overshot at t=$t: $v',
        );
        expect(
          v,
          greaterThanOrEqualTo(prev - 1e-6),
          reason: 'springSidebar must stay monotonic without bounce-back',
        );
        prev = v;
      }

      expect(_maxCurveValue(DesktopMotion.springElastic), lessThanOrEqualTo(1.05));
      expect(_maxCurveValue(DesktopMotion.springPop), lessThanOrEqualTo(1.08));
      expect(_maxCurveValue(LiquidCurves.springSettle), lessThanOrEqualTo(1.05));
      expect(
        const SpringPressScale(child: SizedBox()).pressedScale,
        greaterThanOrEqualTo(0.965),
      );
    });

    testWidgets('SpringPressScale settles crisply with restrained press compression', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: SpringPressScale(
                child: SizedBox(
                  key: ValueKey('spring-press-target'),
                  width: 120,
                  height: 44,
                ),
              ),
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('spring-press-target'))),
      );
      await tester.pump(const Duration(milliseconds: 90));
      await gesture.up();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 24));
        final transform = tester.widget<Transform>(
          find.descendant(
            of: find.byType(SpringPressScale),
            matching: find.byType(Transform),
          ),
        );
        final scaleX = transform.transform.getMaxScaleOnAxis();
        expect(scaleX, greaterThanOrEqualTo(0.92));
        expect(scaleX, lessThanOrEqualTo(1.02));
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('PN-BUG-029 Sidebar smoothness & harsh white rim elimination', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn-bug-029-workspace-');
      repo = VaultRepository(DirectoryVaultFs(root));
      await repo.init();
      await repo.createNotebook('大三上');
      await repo.createNotebook('成人护理学', parent: '大三上');
      await repo.createNote('大三上/成人护理学', title: '心力衰竭');
      library = LibraryController(repo);
      await library.refresh();
    });

    tearDown(() async {
      library.dispose();
      await root.delete(recursive: true);
    });

    testWidgets(
      'Sidebar collapse/expand avoids SaveLayer crossfade, toolbar LayoutBuilder rebuilds, stage WaterDropRimPainter, and overshoot',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 720));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final seenStageWidths = <double>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: recordingTheme(
              Brightness.light,
              accent: 'custom',
              accentHex: '#EC4899',
            ),
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Scaffold(
              body: DesktopWorkspace(
                library: library,
                actions: (search: () {}, assistant: () {}),
                onImport: () {},
                onSettings: () {},
                wrapDrop: ({
                  required String targetPath,
                  required Widget child,
                  Key? dropKey,
                  bool promptBookForRootNote = false,
                }) => KeyedSubtree(key: dropKey, child: child),
                child: LayoutBuilder(
                  builder: (_, constraints) {
                    seenStageWidths.add(constraints.maxWidth);
                    return Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          DesktopShelfActions(
                            grid: true,
                            compact: false,
                            onChange: (_) {},
                            onRefresh: () {},
                            onCreate: () {},
                          ),
                          const SizedBox(height: 12),
                          LiquidGlassButton(
                            key: const ValueKey('pn029-primary-glass-btn'),
                            variant: LiquidGlassVariant.primary,
                            label: '替换图片',
                            onPressed: () {},
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Toolbar must not embed a LayoutBuilder that rebuilds on every sidebar frame.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('desktop-toolbar')),
            matching: find.byType(LayoutBuilder),
          ),
          findsNothing,
        );

        // 2. Sidebar uses a single OverflowBox + RepaintBoundary (no dual AnimatedOpacity Stack).
        final sidebarFinder = find.byKey(const ValueKey('desktop-sidebar'));
        expect(
          find.descendant(
            of: sidebarFinder,
            matching: find.byType(OverflowBox),
          ),
          findsOneWidget,
        );

        // 3. Primary buttons must mark WaterDropRimPainter.isPrimary == true (no white ring).
        for (final primaryKey in const [
          ValueKey('desktop-new-book'),
          ValueKey('pn029-primary-glass-btn'),
        ]) {
          final paintWidget = tester.widget<CustomPaint>(
            find.descendant(
              of: find.byKey(primaryKey),
              matching: find.byWidgetPredicate(
                (w) => w is CustomPaint && w.foregroundPainter is WaterDropRimPainter,
              ),
            ),
          );
          final painter = paintWidget.foregroundPainter! as WaterDropRimPainter;
          expect(
            painter.isPrimary,
            isTrue,
            reason: '$primaryKey must use primary top-sheen rim without outer white ring',
          );
        }

        // 4. Stage container uses a subtle single border (no full-screen WaterDropRimPainter
        //    and no harsh opaque white border anywhere on stage/search/nav/view pill).
        final stageClip = find.byWidgetPredicate(
          (w) =>
              w is ClipRRect &&
              w.borderRadius == BorderRadius.circular(26.0),
        );
        expect(stageClip, findsOneWidget);
        expect(
          find.ancestor(
            of: stageClip,
            matching: find.byWidgetPredicate(
              (w) => w is CustomPaint && w.foregroundPainter is WaterDropRimPainter,
            ),
          ),
          findsNothing,
        );

        // Verify no harsh opaque white BoxDecoration borders remain on key surfaces.
        for (final scope in <Finder>[
          find.byKey(const ValueKey('top-search-btn')),
          find.byKey(const ValueKey('desktop-workspace-spring-pill')),
          find.byKey(const ValueKey('desktop-library-actions')),
        ]) {
          for (final element in find
              .descendant(
                of: scope,
                matching: find.byType(DecoratedBox),
                matchRoot: true,
              )
              .evaluate()) {
            final deco = (element.widget as DecoratedBox).decoration;
            if (deco is BoxDecoration && deco.border is Border) {
              final border = deco.border! as Border;
              expect(
                _isHarshOpaqueWhite(border.top.color),
                isFalse,
                reason: 'Harsh opaque white border found inside $scope: ${border.top.color}',
              );
            }
          }
        }

        // Verify non-primary WaterDropRimPainters never receive opaque white as refractColor.
        for (final element in find
            .byWidgetPredicate(
              (w) => w is CustomPaint && w.foregroundPainter is WaterDropRimPainter,
            )
            .evaluate()) {
          final painter =
              (element.widget as CustomPaint).foregroundPainter! as WaterDropRimPainter;
          if (!painter.isPrimary && painter.refractColor != null) {
            expect(
              _isHarshOpaqueWhite(painter.refractColor!),
              isFalse,
              reason: 'Non-primary WaterDropRimPainter received harsh white refractColor',
            );
          }
        }

        // 5. Collapse sidebar: verify zero overshoot, zero mid-flight relayout churn,
        //    and clean settle to 68px rail width.
        final expandedWidth = tester.getSize(sidebarFinder).width;
        expect(expandedWidth, greaterThan(190.0));
        seenStageWidths.clear();

        await tester.tap(find.byKey(const ValueKey('desktop-toggle-sidebar')));
        await tester.pump();
        var sawIntermediate = false;
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 28));
          final w = tester.getSize(sidebarFinder).width;
          expect(w, greaterThanOrEqualTo(68.0 - 0.5));
          expect(w, lessThanOrEqualTo(expandedWidth + 0.5));
          if (w > 68.5 && w < expandedWidth - 0.5) sawIntermediate = true;
          expect(find.byKey(const ValueKey('desktop-toggle-sidebar')), findsOneWidget);
        }
        await tester.pumpAndSettle();

        expect(sawIntermediate, isTrue);
        expect(tester.getSize(sidebarFinder).width, closeTo(68.0, 0.5));
        expect(
          seenStageWidths.map((w) => w.round()).toSet().length,
          lessThanOrEqualTo(2),
          reason: 'Stage content must stay frozen during collapse flight ($seenStageWidths)',
        );

        // 6. Expand sidebar back: verify zero overshoot and clean settle.
        seenStageWidths.clear();
        await tester.tap(find.byKey(const ValueKey('desktop-toggle-sidebar')));
        await tester.pump();
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 28));
          final w = tester.getSize(sidebarFinder).width;
          expect(w, greaterThanOrEqualTo(68.0 - 0.5));
          expect(w, lessThanOrEqualTo(expandedWidth + 0.5));
        }
        await tester.pumpAndSettle();

        expect(tester.getSize(sidebarFinder).width, closeTo(expandedWidth, 0.5));
        expect(
          seenStageWidths.map((w) => w.round()).toSet().length,
          lessThanOrEqualTo(2),
          reason: 'Stage content must stay frozen during expand flight ($seenStageWidths)',
        );
        expect(tester.takeException(), isNull);
      },
      variant: windows,
    );
  });
}
