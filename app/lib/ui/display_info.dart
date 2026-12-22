import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/ui_text.dart';
import '../theme/app_theme.dart';
import 'components.dart';

class DisplayInfoTile extends StatefulWidget {
  const DisplayInfoTile({super.key});
  @override
  State<DisplayInfoTile> createState() => _DisplayInfoTileState();
}

class _DisplayInfoTileState extends State<DisplayInfoTile> {
  late final Future<String> value = _read();
  Future<String> _read() async {
    final actual = PlatformDispatcher.instance.views.first.display.refreshRate;
    if (Platform.isAndroid) {
      try {
        final raw = await const MethodChannel('app.recording/system')
            .invokeMapMethod<String, dynamic>('displayInfo');
        if (raw != null) {
          final current = (raw['currentHz'] as num).toDouble();
          final modes = (raw['supportedHz'] as List)
              .cast<num>()
              .map((v) => '${v.round()}')
              .toSet()
              .join(' / ');
          return "Current: ${current.round()} Hz · System supports: $modes Hz";
        }
      } catch (_) {
        /* keep the engine-reported display mode */
      }
    }
    return actual > 0
        ? "Current: ${actual.round()} Hz · Follows system display mode"
        : "System display mode is unavailable";
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    return FutureBuilder<String>(
      future: value,
      builder: (_, state) => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        leading: const IconBadge(Icons.speed_outlined),
        title: const UiText("Display Refresh Rate"),
        subtitle: UiText(
          state.data ?? "Reading system display mode",
          style: EditorialStyle.tabular(
            Theme.of(context).textTheme.bodySmall?.copyWith(
              color: paper.inkMuted,
            ),
          ),
        ),
      ),
    );
  }
}
