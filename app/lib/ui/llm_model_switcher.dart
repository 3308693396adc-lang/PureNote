import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ai/agents/agent_models.dart';
import '../ai/local_llm/llm_model_registry.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'ai_brand_icon.dart';

/// One minimal row inside a floating liquid-glass popover menu.
@immutable
class FloatingGlassMenuItem<T> {
  const FloatingGlassMenuItem({
    required this.value,
    required this.label,
    this.itemKey,
    this.leading,
    this.trailing,
    this.selected = false,
  });

  final T value;
  final String label;
  final Key? itemKey;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
}

/// Displays a lightweight floating liquid-glass menu anchored cleanly above
/// (or below when space is tighter) [anchorContext], with zero bottom-sheet
/// bulk, nested cards, or redundant descriptions.
Future<T?> showLiquidGlassPopoverMenu<T>({
  required BuildContext anchorContext,
  required List<FloatingGlassMenuItem<T>> items,
  Key? menuKey,
  String? emptyMessage,
  double minWidth = 152,
  double maxWidth = 256,
}) {
  final box = anchorContext.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return Future.value(null);
  final navigator = Navigator.of(anchorContext, rootNavigator: false);
  final overlayBox = navigator.overlay?.context.findRenderObject() as RenderBox?;
  final origin = box.localToGlobal(Offset.zero, ancestor: overlayBox);
  final anchorRect = origin & box.size;

  return navigator.push<T>(
    _LiquidGlassPopoverRoute<T>(
      anchorRect: anchorRect,
      items: items,
      menuKey: menuKey,
      emptyMessage: emptyMessage,
      minWidth: minWidth,
      maxWidth: maxWidth,
    ),
  );
}

class _LiquidGlassPopoverRoute<T> extends PopupRoute<T> {
  _LiquidGlassPopoverRoute({
    required this.anchorRect,
    required this.items,
    this.menuKey,
    this.emptyMessage,
    required this.minWidth,
    required this.maxWidth,
  });

  final Rect anchorRect;
  final List<FloatingGlassMenuItem<T>> items;
  final Key? menuKey;
  final String? emptyMessage;
  final double minWidth;
  final double maxWidth;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 175);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final media = MediaQuery.of(context);
    final screen = media.size;
    final pad = media.padding;
    const margin = 12.0;
    const gap = 8.0;

    final estimatedHeight = items.isEmpty
        ? 56.0
        : math.min(items.length * 40.0 + 14.0, 300.0);
    final spaceAbove = anchorRect.top - pad.top - margin;
    final spaceBelow = screen.height - pad.bottom - anchorRect.bottom - margin;
    final openUpward = spaceAbove >= estimatedHeight || spaceAbove >= spaceBelow;
    final availableHeight = math.max(
      112.0,
      (openUpward ? spaceAbove : spaceBelow) - gap,
    );

    final width = math
        .min(maxWidth, screen.width - margin * 2)
        .clamp(math.min(minWidth, screen.width - margin * 2), maxWidth)
        .toDouble();
    final left = anchorRect.left
        .clamp(margin, math.max(margin, screen.width - width - margin))
        .toDouble();
    final top = openUpward
        ? null
        : (anchorRect.bottom + gap)
              .clamp(
                pad.top + margin,
                math.max(
                  pad.top + margin,
                  screen.height - pad.bottom - margin - 64,
                ),
              )
              .toDouble();
    final bottom = openUpward
        ? (screen.height - anchorRect.top + gap)
              .clamp(
                pad.bottom + margin,
                math.max(
                  pad.bottom + margin,
                  screen.height - pad.top - margin - 64,
                ),
              )
              .toDouble()
        : null;

    final curved = CurvedAnimation(
      parent: animation,
      curve: LiquidCurves.springSettle,
      reverseCurve: Curves.easeInCubic,
    );

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            bottom: bottom,
            width: width,
            child: FadeTransition(
              opacity: curved,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
                alignment: openUpward
                    ? Alignment.bottomLeft
                    : Alignment.topLeft,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: Offset(0, openUpward ? 0.04 : -0.04),
                    end: Offset.zero,
                  ).animate(curved),
                  child: _FloatingGlassMenuSurface<T>(
                    key: menuKey,
                    items: items,
                    emptyMessage: emptyMessage,
                    maxHeight: availableHeight,
                    onPick: (value) => Navigator.of(context).pop(value),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FloatingGlassMenuSurface<T> extends StatelessWidget {
  const _FloatingGlassMenuSurface({
    super.key,
    required this.items,
    required this.maxHeight,
    required this.onPick,
    this.emptyMessage,
  });

  final List<FloatingGlassMenuItem<T>> items;
  final double maxHeight;
  final ValueChanged<T> onPick;
  final String? emptyMessage;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);

    return PureCloudOpticalSurface(
      radius: 20,
      tier: PureCloudOpticalTier.elevated,
      padding: const EdgeInsets.all(6),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: items.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 10,
                ),
                child: Text(
                  emptyMessage ?? '请在设置中连接智能体或配置 API Key',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: paper.inkMuted,
                    height: 1.45,
                  ),
                ),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final item in items)
                      _FloatingGlassMenuRow<T>(
                        item: item,
                        onTap: () => onPick(item.value),
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _FloatingGlassMenuRow<T> extends StatefulWidget {
  const _FloatingGlassMenuRow({
    required this.item,
    required this.onTap,
  });

  final FloatingGlassMenuItem<T> item;
  final VoidCallback onTap;

  @override
  State<_FloatingGlassMenuRow<T>> createState() =>
      _FloatingGlassMenuRowState<T>();
}

class _FloatingGlassMenuRowState<T> extends State<_FloatingGlassMenuRow<T>> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);
    final selected = widget.item.selected;
    final dark = theme.brightness == Brightness.dark;
    final bg = selected
        ? paper.menuActiveFill
        : (_hovered
              ? (dark
                    ? Colors.white.withValues(alpha: 0.06)
                    : paper.tokens.accent.withValues(alpha: 0.055))
              : Colors.transparent);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: widget.item.itemKey,
          borderRadius: BorderRadius.circular(12),
          splashColor: paper.tokens.accent.withValues(alpha: 0.08),
          highlightColor: paper.tokens.accent.withValues(alpha: 0.05),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8.5),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                if (widget.item.leading != null) ...[
                  widget.item.leading!,
                  const SizedBox(width: 9),
                ],
                Expanded(
                  child: Text(
                    widget.item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 13.4,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? paper.menuActiveInk : paper.ink,
                      height: 1.2,
                    ),
                  ),
                ),
                if (widget.item.trailing != null) ...[
                  const SizedBox(width: 6),
                  widget.item.trailing!,
                ],
                if (selected) ...[
                  const SizedBox(width: 6),
                  Icon(
                    Icons.check_rounded,
                    size: 16,
                    color: paper.menuActiveInk,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _ModelEngineGroup {
  agy,
  codex,
  deepseek,
  moreApi,
  local;

  static _ModelEngineGroup fromModel(ResolvedLlmModel m) {
    return switch (m.spec.providerKind) {
      LlmProviderKind.agentAgy => _ModelEngineGroup.agy,
      LlmProviderKind.agentCodex => _ModelEngineGroup.codex,
      LlmProviderKind.cloudDeepSeek => _ModelEngineGroup.deepseek,
      LlmProviderKind.cloudGemini ||
      LlmProviderKind.cloudOpenAi ||
      LlmProviderKind.cloudClaude => _ModelEngineGroup.moreApi,
      LlmProviderKind.localLlamaCpp => _ModelEngineGroup.local,
    };
  }

  String label({required bool zh}) => switch (this) {
    _ModelEngineGroup.agy => 'AGY',
    _ModelEngineGroup.codex => 'Codex',
    _ModelEngineGroup.deepseek => 'DeepSeek',
    _ModelEngineGroup.moreApi => 'API',
    _ModelEngineGroup.local => zh ? '本地' : 'Local',
  };

  AiBrand get brand => switch (this) {
    _ModelEngineGroup.agy => AiBrand.gemini,
    _ModelEngineGroup.codex => AiBrand.openai,
    _ModelEngineGroup.deepseek => AiBrand.deepseek,
    _ModelEngineGroup.moreApi => AiBrand.claude,
    _ModelEngineGroup.local => AiBrand.qwen,
  };
}

class _GroupedModelPopoverRoute extends PopupRoute<ResolvedLlmModel> {
  _GroupedModelPopoverRoute({
    required this.anchorRect,
    required this.host,
    required this.models,
    required this.currentId,
    required this.zh,
    this.menuKey,
  });

  final Rect anchorRect;
  final AppHost host;
  final List<ResolvedLlmModel> models;
  final String currentId;
  final bool zh;
  final Key? menuKey;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 180);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final media = MediaQuery.of(context);
    final screen = media.size;
    final pad = media.padding;
    const margin = 12.0;
    const gap = 8.0;

    final estimatedHeight = 360.0;
    final spaceAbove = anchorRect.top - pad.top - margin;
    final spaceBelow = screen.height - pad.bottom - anchorRect.bottom - margin;
    final openUpward = spaceAbove >= estimatedHeight || spaceAbove >= spaceBelow;
    final availableHeight = math.max(
      180.0,
      math.min(440.0, (openUpward ? spaceAbove : spaceBelow) - gap),
    );

    final width = math
        .min(344.0, screen.width - margin * 2)
        .clamp(math.min(268.0, screen.width - margin * 2), 344.0)
        .toDouble();
    final left = anchorRect.left
        .clamp(margin, math.max(margin, screen.width - width - margin))
        .toDouble();
    final top = openUpward
        ? null
        : (anchorRect.bottom + gap)
              .clamp(
                pad.top + margin,
                math.max(
                  pad.top + margin,
                  screen.height - pad.bottom - margin - 100,
                ),
              )
              .toDouble();
    final bottom = openUpward
        ? (screen.height - anchorRect.top + gap)
              .clamp(
                pad.bottom + margin,
                math.max(
                  pad.bottom + margin,
                  screen.height - pad.top - margin - 100,
                ),
              )
              .toDouble()
        : null;

    final curved = CurvedAnimation(
      parent: animation,
      curve: LiquidCurves.springSettle,
      reverseCurve: Curves.easeInCubic,
    );

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            bottom: bottom,
            width: width,
            child: FadeTransition(
              opacity: curved,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
                alignment: openUpward
                    ? Alignment.bottomLeft
                    : Alignment.topLeft,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: Offset(0, openUpward ? 0.04 : -0.04),
                    end: Offset.zero,
                  ).animate(curved),
                  child: _GroupedModelPopoverSurface(
                    key: menuKey,
                    host: host,
                    models: models,
                    currentId: currentId,
                    zh: zh,
                    maxHeight: availableHeight,
                    onPick: (value) => Navigator.of(context).pop(value),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GroupedModelPopoverSurface extends StatefulWidget {
  const _GroupedModelPopoverSurface({
    super.key,
    required this.host,
    required this.models,
    required this.currentId,
    required this.zh,
    required this.maxHeight,
    required this.onPick,
  });

  final AppHost host;
  final List<ResolvedLlmModel> models;
  final String currentId;
  final bool zh;
  final double maxHeight;
  final ValueChanged<ResolvedLlmModel> onPick;

  @override
  State<_GroupedModelPopoverSurface> createState() =>
      _GroupedModelPopoverSurfaceState();
}

class _GroupedModelPopoverSurfaceState
    extends State<_GroupedModelPopoverSurface> {
  late final Map<_ModelEngineGroup, List<ResolvedLlmModel>> _grouped;
  late final List<_ModelEngineGroup> _tabs;
  late _ModelEngineGroup _selectedGroup;
  final Map<_ModelEngineGroup, String> _selectedAccountKeyByGroup = {};

  static String _accountCompositeKey(ResolvedLlmModel m) =>
      '${m.remoteNodeId}::${m.accountId}';

  @override
  void initState() {
    super.initState();
    _grouped = {};
    for (final g in _ModelEngineGroup.values) {
      final list = widget.models
          .where((m) => _ModelEngineGroup.fromModel(m) == g)
          .toList(growable: false);
      if (list.isNotEmpty) {
        _grouped[g] = list;
      }
    }
    _tabs = _ModelEngineGroup.values
        .where((g) => _grouped.containsKey(g))
        .toList(growable: false);

    final activeModel = widget.models
        .where((m) => m.id == widget.currentId)
        .firstOrNull;
    _selectedGroup = activeModel != null
        ? _ModelEngineGroup.fromModel(activeModel)
        : (_tabs.isNotEmpty ? _tabs.first : _ModelEngineGroup.agy);

    if (activeModel != null && activeModel.isAgent) {
      _selectedAccountKeyByGroup[_selectedGroup] =
          _accountCompositeKey(activeModel);
    }
    for (final g in const [_ModelEngineGroup.agy, _ModelEngineGroup.codex]) {
      final list = _grouped[g];
      if (list != null &&
          list.isNotEmpty &&
          !_selectedAccountKeyByGroup.containsKey(g)) {
        _selectedAccountKeyByGroup[g] = _accountCompositeKey(list.first);
      }
    }
  }

  AgentAccount? _lookupAccount(String remoteNodeId, String accountId) {
    for (final acc in widget.host.agentAccounts.allActiveAccounts) {
      if (acc.remoteNodeId == remoteNodeId && acc.id == accountId) {
        return acc;
      }
    }
    return null;
  }

  List<({String key, String label, String quota, bool isRemote})>
  _accountChipsFor(_ModelEngineGroup group) {
    final list = _grouped[group] ?? const [];
    final seen = <String>{};
    final chips =
        <({String key, String label, String quota, bool isRemote})>[];
    for (final m in list) {
      final key = _accountCompositeKey(m);
      if (!seen.add(key)) continue;
      final acc = _lookupAccount(m.remoteNodeId, m.accountId);
      final baseLabel = acc != null
          ? acc.displayAlias
          : (m.accountAlias.isNotEmpty ? m.accountAlias : '主账号');
      final label = m.isRemoteAgent && m.remoteNodeName.isNotEmpty
          ? '$baseLabel · ${m.remoteNodeName}'
          : baseLabel;
      final quota = acc?.quotaSummary ?? '';
      chips.add((
        key: key,
        label: label,
        quota: quota,
        isRemote: m.isRemoteAgent,
      ));
    }
    return chips;
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final groupModels = _grouped[_selectedGroup] ?? const <ResolvedLlmModel>[];
    final isAgentGroup =
        _selectedGroup == _ModelEngineGroup.agy ||
        _selectedGroup == _ModelEngineGroup.codex;
    final accountChips = isAgentGroup
        ? _accountChipsFor(_selectedGroup)
        : const <({String key, String label, String quota, bool isRemote})>[];
    final activeAccKey =
        _selectedAccountKeyByGroup[_selectedGroup] ??
        (accountChips.isNotEmpty ? accountChips.first.key : '');
    final visibleModels = isAgentGroup && accountChips.length > 1
        ? groupModels
              .where((m) => _accountCompositeKey(m) == activeAccKey)
              .toList(growable: false)
        : groupModels;

    return PureCloudOpticalSurface(
      radius: 22,
      tier: PureCloudOpticalTier.elevated,
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: widget.maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Row 1: Engine tabs (AGY / Codex / DeepSeek / API / Local)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < _tabs.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    _EngineGroupTabPill(
                      key: ValueKey('llm-group-tab-${_tabs[i].name}'),
                      brand: _tabs[i].brand,
                      label: _tabs[i].label(zh: widget.zh),
                      selected: _tabs[i] == _selectedGroup,
                      onTap: () => setState(() => _selectedGroup = _tabs[i]),
                    ),
                  ],
                ],
              ),
            ),
            // Row 2: Multi-account selector when AGY/Codex has >= 2 accounts
            if (isAgentGroup && accountChips.length > 1) ...[
              const SizedBox(height: 7),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < accountChips.length; i++) ...[
                      if (i > 0) const SizedBox(width: 5),
                      _AccountSwitchChip(
                        key: ValueKey(
                          'llm-account-chip-${accountChips[i].key}',
                        ),
                        label: accountChips[i].label,
                        quota: accountChips[i].quota,
                        isRemote: accountChips[i].isRemote,
                        selected: accountChips[i].key == activeAccKey,
                        onTap: () => setState(
                          () => _selectedAccountKeyByGroup[_selectedGroup] =
                              accountChips[i].key,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ] else if (isAgentGroup &&
                accountChips.length == 1 &&
                accountChips.first.quota.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 6, 1),
                child: Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color(0xFF10B981),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${accountChips.first.label} · ${accountChips.first.quota}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: paper.inkMuted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
              child: Container(
                height: 1,
                color: paper.tokens.borderRgb.withValues(
                  alpha: dark ? 0.10 : 0.08,
                ),
              ),
            ),
            // Row 3: Models list for active engine (+ active account)
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final option in visibleModels)
                      _FloatingGlassMenuRow<ResolvedLlmModel>(
                        item: FloatingGlassMenuItem<ResolvedLlmModel>(
                          value: option,
                          itemKey: ValueKey('llm-pick-${option.id}'),
                          label: option.label,
                          selected: option.id == widget.currentId,
                          leading: AiBrandIcon(brand: option.brand, size: 17),
                          trailing: option.isRemoteAgent
                              ? Icon(
                                  Icons.computer_rounded,
                                  size: 13.5,
                                  color: paper.inkSubtle,
                                )
                              : null,
                        ),
                        onTap: () => widget.onPick(option),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EngineGroupTabPill extends StatelessWidget {
  const _EngineGroupTabPill({
    super.key,
    required this.brand,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final AiBrand brand;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            gradient: selected
                ? LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      paper.surfacePillWhiteTop,
                      paper.surfacePillWhiteBottom,
                    ],
                  )
                : null,
            color: selected
                ? null
                : (dark
                      ? Colors.white.withValues(alpha: 0.04)
                      : paper.tokens.accent.withValues(alpha: 0.045)),
            boxShadow: selected ? paper.waterDropPillShadows : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AiBrandIcon(brand: brand, size: 14.5, muted: !selected),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.2,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? paper.menuActiveInk : paper.inkMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AccountSwitchChip extends StatelessWidget {
  const _AccountSwitchChip({
    super.key,
    required this.label,
    required this.quota,
    required this.isRemote,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String quota;
  final bool isRemote;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 4.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: selected
                ? paper.menuActiveFill
                : (dark
                      ? Colors.white.withValues(alpha: 0.05)
                      : Colors.white.withValues(alpha: 0.45)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 5.5,
                height: 5.5,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: selected
                      ? const Color(0xFF10B981)
                      : paper.inkSubtle.withValues(alpha: 0.6),
                ),
              ),
              const SizedBox(width: 5),
              if (isRemote) ...[
                Icon(
                  Icons.computer_rounded,
                  size: 11.5,
                  color: selected ? paper.menuActiveInk : paper.inkMuted,
                ),
                const SizedBox(width: 3),
              ],
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 118),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.4,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? paper.menuActiveInk : paper.inkMuted,
                  ),
                ),
              ),
              if (quota.isNotEmpty) ...[
                const SizedBox(width: 4),
                Text(
                  quota,
                  style: TextStyle(
                    fontSize: 10.2,
                    color: paper.inkSubtle,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Shared crystalline liquid-glass capsule trigger with subtle refraction rim,
/// spring press feedback, and rotating chevron indicator.
class _LiquidGlassSelectorPill extends StatefulWidget {
  const _LiquidGlassSelectorPill({
    required this.label,
    required this.open,
    required this.enabled,
    required this.compact,
    required this.onTap,
    this.leading,
    this.maxLabelWidth = 124,
  });

  final Widget? leading;
  final String label;
  final bool open;
  final bool enabled;
  final bool compact;
  final double maxLabelWidth;
  final VoidCallback onTap;

  @override
  State<_LiquidGlassSelectorPill> createState() =>
      _LiquidGlassSelectorPillState();
}

class _LiquidGlassSelectorPillState extends State<_LiquidGlassSelectorPill> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = theme.brightness == Brightness.dark;
    final pillRadius = BorderRadius.circular(999);
    final rimShape = RoundedRectangleBorder(borderRadius: pillRadius);
    final active = widget.open || _hovered;

    final topColor = active
        ? Color.alphaBlend(
            tokens.accent.withValues(alpha: dark ? 0.14 : 0.06),
            paper.surfacePillWhiteTop,
          )
        : paper.surfacePillWhiteTop.withValues(alpha: dark ? 0.84 : 0.90);
    final bottomColor = active
        ? Color.alphaBlend(
            tokens.accent.withValues(alpha: dark ? 0.08 : 0.03),
            paper.surfacePillWhiteBottom,
          )
        : paper.surfacePillWhiteBottom.withValues(alpha: dark ? 0.76 : 0.84);

    return SpringPressScale(
      enabled: widget.enabled,
      pressedScale: 0.96,
      child: MouseRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 140),
          opacity: widget.enabled ? 1.0 : 0.56,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: pillRadius,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [topColor, bottomColor],
              ),
              boxShadow: active
                  ? [
                      BoxShadow(
                        color: (dark ? Colors.black : tokens.shadowRgb)
                            .withValues(alpha: dark ? 0.40 : 0.12),
                        blurRadius: 12,
                        spreadRadius: -3,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : paper.waterDropPillShadows,
            ),
            child: CustomPaint(
              foregroundPainter: WaterDropRimPainter(
                shape: rimShape,
                dark: dark,
                hovered: active,
                accent: tokens.accent,
                refractColor: tokens.refractRgb,
              ),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: pillRadius,
                  splashColor: tokens.accent.withValues(alpha: 0.08),
                  highlightColor: tokens.accent.withValues(alpha: 0.04),
                  onTap: widget.enabled ? widget.onTap : null,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: widget.compact ? 8.5 : 10.5,
                      vertical: widget.compact ? 5.0 : 5.5,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.leading != null) ...[
                          widget.leading!,
                          SizedBox(width: widget.compact ? 5.0 : 6.0),
                        ],
                        Flexible(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: widget.maxLabelWidth,
                            ),
                            child: Text(
                              widget.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: widget.compact ? 12.0 : 12.6,
                                fontWeight: FontWeight.w600,
                                color: paper.ink,
                                letterSpacing: -0.1,
                                height: 1.15,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 2.5),
                        AnimatedRotation(
                          turns: widget.open ? 0.5 : 0.0,
                          duration: const Duration(milliseconds: 160),
                          curve: Curves.easeOutCubic,
                          child: Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: widget.compact ? 14.5 : 15.5,
                            color: paper.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Independent liquid-glass model capsule: `[Brand Icon  Model Name  ˅]`.
/// When desktop/remote agents (AGY / Codex) are connected, opens a grouped
/// pure floating popover organized by engine and account; otherwise keeps a
/// clean single-level floating menu.
class LlmModelQuickPill extends StatefulWidget {
  const LlmModelQuickPill({
    super.key,
    required this.host,
    required this.hasCloudApiKey,
    this.hasGeminiApiKey = false,
    this.hasOpenAiApiKey = false,
    this.hasClaudeApiKey = false,
    required this.activeModelId,
    required this.onSelected,
    this.enabled = true,
    this.compact = false,
  });

  final AppHost host;
  final bool hasCloudApiKey;
  final bool hasGeminiApiKey;
  final bool hasOpenAiApiKey;
  final bool hasClaudeApiKey;
  final String activeModelId;
  final Future<void> Function(ResolvedLlmModel chosen) onSelected;
  final bool enabled;
  final bool compact;

  @override
  State<LlmModelQuickPill> createState() => _LlmModelQuickPillState();
}

class _LlmModelQuickPillState extends State<LlmModelQuickPill> {
  var _open = false;

  Future<void> _openMenu(ResolvedLlmModel? resolved) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final available = widget.host.llmRouter.availableModels(
      hasCloudApiKey: widget.hasCloudApiKey,
      hasGeminiApiKey: widget.hasGeminiApiKey,
      hasOpenAiApiKey: widget.hasOpenAiApiKey,
      hasClaudeApiKey: widget.hasClaudeApiKey,
      cloudModelName: widget.host.settings.aiModel,
      openAiModelName: widget.host.settings.openaiModel,
      claudeModelName: widget.host.settings.claudeModel,
    );
    final currentId = resolved?.id ?? widget.activeModelId;
    final hasAgents = available.any((m) => m.isAgent);

    setState(() => _open = true);
    try {
      ResolvedLlmModel? picked;
      if (hasAgents) {
        final box = context.findRenderObject() as RenderBox?;
        if (box != null && box.hasSize) {
          final navigator = Navigator.of(context, rootNavigator: false);
          final overlayBox =
              navigator.overlay?.context.findRenderObject() as RenderBox?;
          final origin = box.localToGlobal(Offset.zero, ancestor: overlayBox);
          final anchorRect = origin & box.size;
          picked = await navigator.push<ResolvedLlmModel>(
            _GroupedModelPopoverRoute(
              anchorRect: anchorRect,
              host: widget.host,
              models: available,
              currentId: currentId,
              zh: zh,
              menuKey: const ValueKey('ai-model-popover-menu'),
            ),
          );
        }
      } else {
        picked = await showLiquidGlassPopoverMenu<ResolvedLlmModel>(
          anchorContext: context,
          menuKey: const ValueKey('ai-model-popover-menu'),
          emptyMessage: zh
              ? '暂无可用模型，请在设置中连接智能体或配置 API Key'
              : 'No ready models. Connect a desktop agent or configure an API key in Settings.',
          minWidth: 184,
          maxWidth: 256,
          items: [
            for (final option in available)
              FloatingGlassMenuItem<ResolvedLlmModel>(
                value: option,
                itemKey: ValueKey('llm-pick-${option.id}'),
                label: option.label,
                selected: option.id == currentId,
                leading: AiBrandIcon(brand: option.brand, size: 17),
              ),
          ],
        );
      }
      if (picked != null && mounted) {
        await widget.onSelected(picked);
      }
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';

    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.host.localModels,
        widget.host.localLlmRuntime,
        widget.host.agentAccounts,
      ]),
      builder: (context, _) {
        final resolved = widget.host.llmRouter.resolveActive(
          preferredId: widget.activeModelId,
          hasCloudApiKey: widget.hasCloudApiKey,
          hasGeminiApiKey: widget.hasGeminiApiKey,
          hasOpenAiApiKey: widget.hasOpenAiApiKey,
          hasClaudeApiKey: widget.hasClaudeApiKey,
          cloudModelName: widget.host.settings.aiModel,
          openAiModelName: widget.host.settings.openaiModel,
          claudeModelName: widget.host.settings.claudeModel,
        );
        final brand = resolved?.brand ??
            LlmModelRegistry.brandForModelId(widget.activeModelId);
        final label = resolved?.pillLabel ?? (zh ? '选择模型' : 'Model');
        final iconSize = widget.compact ? 14.0 : 15.0;
        final leadingIcon = resolved != null && resolved.isRemoteAgent
            ? Stack(
                clipBehavior: Clip.none,
                children: [
                  AiBrandIcon(brand: brand, size: iconSize),
                  Positioned(
                    right: -2,
                    bottom: -1,
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: const Color(0xFF10B981),
                        border: Border.all(color: Colors.white, width: 1),
                      ),
                    ),
                  ),
                ],
              )
            : AiBrandIcon(
                brand: brand,
                size: iconSize,
                muted: resolved == null,
              );

        return _LiquidGlassSelectorPill(
          leading: leadingIcon,
          label: label,
          open: _open,
          enabled: widget.enabled,
          compact: widget.compact,
          maxLabelWidth: widget.compact ? 102 : 148,
          onTap: () => unawaited(_openMenu(resolved)),
        );
      },
    );
  }
}

/// Independent liquid-glass thinking-level capsule: `[Thinking Level ˅]`.
/// Automatically hidden for models that do not support thinking (e.g. local Qwen).
class LlmThinkingLevelPill extends StatefulWidget {
  const LlmThinkingLevelPill({
    super.key,
    required this.modelId,
    required this.selectedLevel,
    required this.onSelected,
    this.dynamicSpec,
    this.enabled = true,
    this.compact = false,
  });

  final String modelId;
  final AiThinkingLevel? selectedLevel;
  final Future<void> Function(AiThinkingLevel level) onSelected;
  final LlmModelSpec? dynamicSpec;
  final bool enabled;
  final bool compact;

  @override
  State<LlmThinkingLevelPill> createState() => _LlmThinkingLevelPillState();
}

class _LlmThinkingLevelPillState extends State<LlmThinkingLevelPill> {
  var _open = false;

  Future<void> _openMenu(
    List<AiThinkingLevel> levels,
    AiThinkingLevel current,
  ) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    setState(() => _open = true);
    try {
      final picked = await showLiquidGlassPopoverMenu<AiThinkingLevel>(
        anchorContext: context,
        menuKey: const ValueKey('ai-thinking-popover-menu'),
        minWidth: 124,
        maxWidth: 168,
        items: [
          for (final level in levels)
            FloatingGlassMenuItem<AiThinkingLevel>(
              value: level,
              itemKey: ValueKey('thinking-pick-${level.wireValue}'),
              label: level.label(zh: zh),
              selected: level == current,
            ),
        ],
      );
      if (picked != null && mounted) {
        await widget.onSelected(picked);
      }
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final levels = LlmModelRegistry.supportedThinkingLevelsFor(
      widget.modelId,
      dynamicSpec: widget.dynamicSpec,
    );
    if (levels.isEmpty) return const SizedBox.shrink();

    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final effective = LlmModelRegistry.clampThinkingLevel(
          widget.modelId,
          widget.selectedLevel,
          dynamicSpec: widget.dynamicSpec,
        ) ??
        levels.first;

    return _LiquidGlassSelectorPill(
      label: effective.pillLabel(zh: zh, compact: widget.compact),
      open: _open,
      enabled: widget.enabled,
      compact: widget.compact,
      maxLabelWidth: widget.compact ? 64 : 84,
      onTap: () => unawaited(_openMenu(levels, effective)),
    );
  }
}
