import 'package:flutter/material.dart';

import '../ai/ai_preferences.dart';
import '../l10n/ui_text.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';
import 'components.dart';
import 'page_backdrop.dart';

class AiWritingSettingsPage extends StatefulWidget {
  const AiWritingSettingsPage({super.key, required this.host});
  final AppHost host;
  @override
  State<AiWritingSettingsPage> createState() => _AiWritingSettingsPageState();
}

class _AiWritingSettingsPageState extends State<AiWritingSettingsPage> {
  late String _style;
  late bool _agentTools;
  late final TextEditingController _custom;
  var _busy = false, _error = '';

  @override
  void initState() {
    super.initState();
    final settings = widget.host.settings;
    _agentTools = settings.aiAgentTools;
    _style = aiStyles.containsKey(settings.aiStyle)
        ? settings.aiStyle
        : 'balanced';
    _custom = TextEditingController(text: settings.aiCustomPrompt);
  }

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final settings = widget.host.settings;
    final previous = (
      settings.aiStyle,
      settings.aiCustomPrompt,
      settings.aiAgentTools,
    );
    setState(() => _busy = true);
    try {
      settings.aiStyle = _style;
      settings.aiCustomPrompt = _custom.text.trim();
      settings.aiAgentTools = _agentTools;
      await settings.save();
      await widget.host.onSettingsChanged();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: UiText('回答风格与提示词已保存')));
        Navigator.pop(context);
      }
    } catch (_) {
      settings.aiStyle = previous.$1;
      settings.aiCustomPrompt = previous.$2;
      settings.aiAgentTools = previous.$3;
      if (mounted) setState(() => _error = '设置未能保存，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _buildSettings(context);

  Widget _buildSettings(BuildContext context) {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return PopScope(
      canPop: !_busy,
      child: PageBackdrop(
        settings: widget.host.settings,
        slot: 'assistant',
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            flexibleSpace: const DesktopTitleBarDragRegion(),
            title: UiText(
              '回答风格与提示词',
              style: EditorialStyle.bookCoverTitle(context, size: 17),
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 14),
                child: Center(
                  child: FilledButton(
                    onPressed: _busy ? null : _save,
                    child: UiText(_busy ? '保存中' : '保存'),
                  ),
                ),
              ),
              const DesktopWindowControls(inAppBar: true),
            ],
          ),
          body: PureCenteredBody(
            maxWidth: RecordingStyle.innerPageMaxWidth,
            child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  LiquidCard(
                    radius: 16,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    child: SwitchListTile(
                      key: const ValueKey('ai-agent-tools-switch'),
                      value: _agentTools,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _agentTools = value),
                      secondary: IconBadge(
                        Icons.bolt_rounded,
                        size: 36,
                        color: scheme.primary,
                      ),
                      title: const Text(
                        '允许 AI 助手执行操作',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        '支持查询与读写书本和笔记；修改或删除已有内容前都会在聊天中请你确认。',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.45,
                          color: paper.inkMuted,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  LiquidCard(
                    radius: 16,
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        UiText(
                          'Editorial Voice & Tone',
                          style: EditorialStyle.eyebrow(context),
                        ),
                        const SizedBox(height: 4),
                        const PaperSectionHeader(
                          title: '通用对话与润色偏好',
                          icon: Icons.edit_note_rounded,
                        ),
                        const SizedBox(height: 6),
                        DropdownButtonFormField<String>(
                          key: ValueKey(_style),
                          initialValue: _style,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: uiLabel(context, '回答风格'),
                          ),
                          items: [
                            for (final entry in aiStyles.entries)
                              DropdownMenuItem(
                                value: entry.key,
                                child: UiText(entry.value),
                              ),
                          ],
                          onChanged: _busy
                              ? null
                              : (value) => setState(() => _style = value!),
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          key: const ValueKey('ai-custom-prompt'),
                          controller: _custom,
                          enabled: !_busy,
                          minLines: 3,
                          maxLines: 6,
                          maxLength: 4000,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.65,
                          ),
                          decoration: InputDecoration(
                            labelText: uiLabel(context, '自定义提示词'),
                            alignLabelWithHint: true,
                            hintText: uiLabel(
                              context,
                              '例如：使用简体中文，先给要点，尽量使用清单。',
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        UiText(
                          '应用于普通对话的后续请求，不改写已有回答。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: paper.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_error.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: UiText(
                        _error,
                        style: TextStyle(color: scheme.error),
                      ),
                    ),
                  const SizedBox(height: 18),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () {
                              setState(() {
                                _style = 'balanced';
                                _agentTools = true;
                              });
                              _custom.clear();
                            },
                      icon: const Icon(Icons.restart_alt_rounded, size: 17),
                      label: const UiText('恢复默认（保存后生效）'),
                    ),
                  ),
                ],
              ),
          ),
        ),
      ),
    );
  }
}
