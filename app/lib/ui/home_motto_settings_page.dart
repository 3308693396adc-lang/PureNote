import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../settings/home_motto_pref.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';
import 'components.dart';
import 'home_atelier_header.dart';
import 'page_backdrop.dart';

/// Streamlined customization studio for the home page clock style & motto.
class HomeMottoSettingsPage extends StatefulWidget {
  const HomeMottoSettingsPage({super.key, required this.host});

  final AppHost host;

  @override
  State<HomeMottoSettingsPage> createState() => _HomeMottoSettingsPageState();
}

class _HomeMottoSettingsPageState extends State<HomeMottoSettingsPage> {
  late HomeMottoPref _pref;
  late TextEditingController _textController;
  Timer? _saveDebounce;
  var _dirty = false;
  var _presetCursor = 0;

  @override
  void initState() {
    super.initState();
    _pref = widget.host.settings.homeMotto.normalized();
    _textController = TextEditingController(text: _pref.displayText);
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    if (_dirty) {
      final finalPref = _pref.withAutoParsedText(_textController.text);
      widget.host.settings.homeMotto = finalPref;
      unawaited(_persistPref(finalPref));
    }
    _textController.dispose();
    super.dispose();
  }

  Future<void> _persistPref(HomeMottoPref pref) async {
    widget.host.settings.homeMotto = pref;
    await widget.host.settings.save();
    await widget.host.onSettingsChanged();
  }

  void _scheduleTextSave(String value) {
    _dirty = true;
    final next = _pref.withAutoParsedText(value);
    setState(() => _pref = next);
    widget.host.settings.homeMotto = next;
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 220), () {
      _dirty = false;
      unawaited(_persistPref(_pref.withAutoParsedText(_textController.text)));
    });
  }

  void _commitImmediate(HomeMottoPref next) {
    _saveDebounce?.cancel();
    _dirty = false;
    final normalized = next.normalized();
    setState(() => _pref = normalized);
    unawaited(_persistPref(normalized));
  }

  void _applyQuoteText(String text) {
    _saveDebounce?.cancel();
    _dirty = false;
    _textController.text = text;
    _textController.selection = TextSelection.collapsed(offset: text.length);
    final next = _pref.withAutoParsedText(text);
    setState(() => _pref = next);
    unawaited(_persistPref(next));
  }

  Future<void> _pasteFromClipboard() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = (data?.text ?? '').trim();
    if (!mounted) return;
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(zh ? '剪贴板里还没有文字' : 'Clipboard is empty'),
        ),
      );
      return;
    }
    _applyQuoteText(text);
  }

  void _cyclePreset(bool zh) {
    final current = _textController.text.trim();
    for (var step = 1; step <= homeMottoPresets.length; step++) {
      final idx = (_presetCursor + step) % homeMottoPresets.length;
      final candidate = homeMottoPresets[idx].text(chinese: zh);
      if (candidate != current) {
        _presetCursor = idx;
        _applyQuoteText(candidate);
        return;
      }
    }
  }

  void _resetDefault() {
    _saveDebounce?.cancel();
    _dirty = false;
    const def = HomeMottoPref();
    _textController.text = def.displayText;
    _textController.selection = TextSelection.collapsed(
      offset: _textController.text.length,
    );
    setState(() => _pref = def);
    unawaited(_persistPref(def));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final previewPref = _pref.normalized();
    final sampleClockTime = DateTime(2026, 11, 24, 10, 10, 32);

    return PageBackdrop(
      slot: 'records',
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          flexibleSpace: const DesktopTitleBarDragRegion(),
          title: Text(zh ? '首页时钟与话语' : 'Home Clock & Quote'),
          actions: [
            TextButton.icon(
              key: const ValueKey('motto-reset-btn'),
              onPressed: _resetDefault,
              icon: const Icon(Icons.restart_alt_rounded, size: 17),
              label: Text(zh ? '恢复默认' : 'Reset'),
            ),
            const SizedBox(width: 6),
            const DesktopWindowControls(inAppBar: true),
          ],
        ),
        body: PureCenteredBody(
          maxWidth: RecordingStyle.innerPageMaxWidth,
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 36),
            children: [
              // 1. Live Preview Card
              LiquidCard(
                key: const ValueKey('motto-preview-card'),
                radius: 20,
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            zh ? '实时效果预览' : 'LIVE PREVIEW',
                            style: EditorialStyle.eyebrow(context).copyWith(
                              fontSize: 10.5,
                              color: paper.inkSubtle,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            '${HomeMottoPref.clockStyleLabel(previewPref.clockStyle, chinese: zh)} · ${previewPref.layoutLabel(chinese: zh)}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: paper.canvas,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        child: HomeAtelierHeader(
                          pref: previewPref,
                          compactPreview: true,
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 18),

                // 2. Clock Style Gallery (5 visual clock faces)
                SettingsSection(
                  title: zh ? '钟表款式' : 'Clock Style',
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                      child: LayoutBuilder(
                        builder: (context, box) {
                          final cols = box.maxWidth >= 520 ? 5 : (box.maxWidth >= 340 ? 3 : 2);
                          final cardW = (box.maxWidth - (cols - 1) * 10) / cols;
                          return Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              for (final styleId in homeClockStyles)
                                SizedBox(
                                  width: cardW,
                                  child: _ClockStyleOptionCard(
                                    key: ValueKey('clock-style-$styleId'),
                                    styleId: styleId,
                                    label: HomeMottoPref.clockStyleLabel(
                                      styleId,
                                      chinese: zh,
                                    ),
                                    sampleTime: sampleClockTime,
                                    selected: previewPref.clockStyle == styleId,
                                    dark: dark,
                                    onTap: () => _commitImmediate(
                                      _pref.copyWith(clockStyle: styleId),
                                    ),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                ),

                // 3. Single-box Smart Quote Input + Curated Default Presets
                SettingsSection(
                  title: zh ? '首页话语' : 'Home Quote',
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            zh
                                ? '直接输入或粘贴一整句话，会自动帮你断句排版；也可以直接选下面的默认精选话语。'
                                : 'Type or paste any sentence and it formats automatically, or tap a curated preset below.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: paper.inkMuted,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            key: const ValueKey('motto-text-input'),
                            controller: _textController,
                            maxLines: 2,
                            minLines: 1,
                            maxLength: HomeMottoPref.maxRawTextChars,
                            decoration: InputDecoration(
                              isDense: true,
                              counterText: '',
                              hintText: zh
                                  ? '粘贴或输入你想放在首页的话…'
                                  : 'Paste or type a quote for your home header...',
                              suffixIcon: _textController.text.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: zh ? '清空' : 'Clear',
                                      icon: const Icon(
                                        Icons.close_rounded,
                                        size: 18,
                                      ),
                                      onPressed: () {
                                        _textController.clear();
                                        _scheduleTextSave('');
                                      },
                                    ),
                            ),
                            onChanged: _scheduleTextSave,
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                key: const ValueKey('motto-paste-btn'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: _pasteFromClipboard,
                                icon: const Icon(
                                  Icons.content_paste_rounded,
                                  size: 16,
                                ),
                                label: Text(zh ? '一键粘贴' : 'Paste'),
                              ),
                              OutlinedButton.icon(
                                key: const ValueKey('motto-random-preset-btn'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: () => _cyclePreset(zh),
                                icon: const Icon(
                                  Icons.auto_awesome_rounded,
                                  size: 16,
                                ),
                                label: Text(zh ? '换一句' : 'Surprise Me'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Text(
                            zh ? '默认精选话语（点击即用）' : 'Curated Presets',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: paper.inkMuted,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (var i = 0; i < homeMottoPresets.length; i++)
                                () {
                                  final presetText = homeMottoPresets[i].text(
                                    chinese: zh,
                                  );
                                  final selected =
                                      _textController.text.trim() == presetText;
                                  return ChoiceChip(
                                    key: ValueKey('motto-preset-$i'),
                                    label: Text(
                                      presetText,
                                      style: const TextStyle(fontSize: 12.2),
                                    ),
                                    selected: selected,
                                    visualDensity: VisualDensity.compact,
                                    onSelected: (_) {
                                      _presetCursor = i;
                                      _applyQuoteText(presetText);
                                    },
                                  );
                                }(),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),

                // 4. Concise Layout & Font Style
                SettingsSection(
                  title: zh ? '排版与字体' : 'Layout & Font',
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final item in [
                                (
                                  id: 'mixed',
                                  label: zh ? '横竖混排' : 'Mixed',
                                  icon: Icons.dashboard_customize_outlined,
                                ),
                                (
                                  id: 'horizontal',
                                  label: zh ? '优雅横排' : 'Horizontal',
                                  icon: Icons.format_align_left_rounded,
                                ),
                                (
                                  id: 'vertical',
                                  label: zh ? '书卷竖排' : 'Vertical',
                                  icon: Icons.view_week_outlined,
                                ),
                              ])
                                ChoiceChip(
                                  key: ValueKey('motto-layout-${item.id}'),
                                  avatar: Icon(item.icon, size: 16),
                                  label: Text(item.label),
                                  selected: previewPref.layout == item.id,
                                  onSelected: (_) => _commitImmediate(
                                    _pref.copyWith(layout: item.id),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          LayoutBuilder(
                            builder: (context, box) {
                              final cols = box.maxWidth >= 460 ? 2 : 1;
                              final cardW = cols == 2
                                  ? (box.maxWidth - 10) / 2
                                  : box.maxWidth;
                              final fontOptions = [
                                (
                                  id: 'serif',
                                  title: zh ? '现代宋体' : 'Modern Serif',
                                  desc: zh ? '书卷优雅' : 'Editorial serif',
                                ),
                                (
                                  id: 'handwriting',
                                  title: zh ? '清秀手写' : 'Handwriting',
                                  desc: zh ? '温润仿宋' : 'Handwritten grace',
                                ),
                                (
                                  id: 'calligraphy',
                                  title: zh ? '书卷行楷' : 'Calligraphy',
                                  desc: zh ? '灵动艺术' : 'Brush script',
                                ),
                                (
                                  id: 'sans',
                                  title: zh ? '极简无衬线' : 'Minimal Sans',
                                  desc: zh ? '干净利落' : 'Clean modern',
                                ),
                              ];
                              return Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                children: [
                                  for (final item in fontOptions)
                                    SizedBox(
                                      width: cardW,
                                      child: _FontStyleOptionCard(
                                        key: ValueKey('motto-font-${item.id}'),
                                        fontId: item.id,
                                        title: item.title,
                                        subtitle: item.desc,
                                        sampleText: previewPref
                                            .phrases[previewPref.primaryIndex],
                                        selected:
                                            previewPref.fontStyle == item.id,
                                        dark: dark,
                                        onTap: () => _commitImmediate(
                                          _pref.copyWith(fontStyle: item.id),
                                        ),
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),

                // 5. Optional Advanced Sliders (collapsed by default to stay clean)
                SettingsSection(
                  title: zh ? '高级微调' : 'Fine-Tuning',
                  children: [
                    Theme(
                      data: theme.copyWith(dividerColor: Colors.transparent),
                      child: ExpansionTile(
                        key: const ValueKey('motto-advanced-tile'),
                        tilePadding: const EdgeInsets.symmetric(horizontal: 16),
                        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                        title: Text(
                          zh ? '展开字号、错落与墨色微调' : 'Size, scatter & ink tone',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: paper.inkMuted,
                          ),
                        ),
                        children: [
                          _SliderRow(
                            label: zh ? '整体缩放比例' : 'Overall Scale',
                            valueLabel: previewPref.scale <= 0.90
                                ? (zh ? '紧凑' : 'Compact')
                                : previewPref.scale >= 1.02
                                ? (zh ? '偏大' : 'Large')
                                : (zh ? '适中' : 'Balanced'),
                            child: Slider(
                              key: const ValueKey('motto-scale-slider'),
                              value: previewPref.scale.clamp(0.82, 1.08),
                              min: 0.82,
                              max: 1.08,
                              divisions: 13,
                              onChanged: (value) => _commitImmediate(
                                _pref.copyWith(scale: value),
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          _SliderRow(
                            label: zh ? '错落偏移程度' : 'Scatter Offset',
                            valueLabel: '${(previewPref.scatter * 100).round()}%',
                            child: Slider(
                              key: const ValueKey('motto-scatter-slider'),
                              value: previewPref.scatter.clamp(0.0, 1.0),
                              min: 0.0,
                              max: 1.0,
                              divisions: 20,
                              onChanged: (value) => _commitImmediate(
                                _pref.copyWith(scatter: value),
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          _SliderRow(
                            label: zh ? '墨色深浅' : 'Ink Opacity',
                            valueLabel:
                                '${(previewPref.inkOpacity * 100).round()}%',
                            child: Slider(
                              key: const ValueKey('motto-opacity-slider'),
                              value: previewPref.inkOpacity.clamp(0.45, 1.0),
                              min: 0.45,
                              max: 1.0,
                              divisions: 11,
                              onChanged: (value) => _commitImmediate(
                                _pref.copyWith(inkOpacity: value),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
  }
}

class _ClockStyleOptionCard extends StatelessWidget {
  const _ClockStyleOptionCard({
    super.key,
    required this.styleId,
    required this.label,
    required this.sampleTime,
    required this.selected,
    required this.dark,
    required this.onTap,
  });

  final String styleId;
  final String label;
  final DateTime sampleTime;
  final bool selected;
  final bool dark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final scheme = theme.colorScheme;

    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: dark ? 0.18 : 0.09)
          : paper.canvas.withValues(alpha: 0.72),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? scheme.primary : paper.listDividerSoft,
          width: selected ? 1.5 : 1.0,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 11),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 54,
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: ModernMinimalClock(
                      time: sampleTime,
                      size: 52,
                      style: styleId,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: selected ? scheme.primary : paper.ink,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 3),
                    Icon(
                      Icons.check_circle_rounded,
                      size: 13.5,
                      color: scheme.primary,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueLabel,
    required this.child,
  });

  final String label;
  final String valueLabel;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            Text(
              valueLabel,
              style: EditorialStyle.tabular(
                Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: paper.inkMuted,
                ),
              ),
            ),
          ],
        ),
        child,
      ],
    );
  }
}

class _FontStyleOptionCard extends StatelessWidget {
  const _FontStyleOptionCard({
    super.key,
    required this.fontId,
    required this.title,
    required this.subtitle,
    required this.sampleText,
    required this.selected,
    required this.dark,
    required this.onTap,
  });

  final String fontId;
  final String title;
  final String subtitle;
  final String sampleText;
  final bool selected;
  final bool dark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final scheme = theme.colorScheme;

    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: dark ? 0.18 : 0.08)
          : paper.canvas.withValues(alpha: 0.72),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? scheme.primary : paper.listDividerSoft,
          width: selected ? 1.4 : 1.0,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      sampleText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: HomeMottoPref.resolveTextStyle(
                        fontStyle: fontId,
                        fontSize: 17,
                        color: paper.ink,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.0,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$title · $subtitle',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: selected ? scheme.primary : paper.inkMuted,
                        fontSize: 11.8,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 8),
                Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: scheme.primary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
