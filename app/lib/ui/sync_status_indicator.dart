import 'dart:async';

import 'package:flutter/material.dart';

import '../cloud/purecloud_realtime_sync.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';

/// Low-profile, zero-distraction sync status pill for the top bar.
///
/// Design principles:
/// - **Never spins or flashes progress bars** during debounced/background syncs
///   (and never runs infinite animations that would stall `pumpAndSettle`).
/// - **Always legible at a glance**:
///   - Synced: static jade dot + last sync time (`已同步 · 刚刚` / `已同步 · 14:32`)
///   - Pending / Silent syncing: calm static muted dot + concise label (`待同步` / `同步中`)
///   - Error / Offline / Auth expired: prominent cinnabar/amber dot + short reason,
///     tappable to retry immediately or inspect details.
class SyncStatusPill extends StatelessWidget {
  const SyncStatusPill({
    super.key,
    required this.host,
    this.onOpenSettings,
    this.compact = false,
  });

  final AppHost host;
  final VoidCallback? onOpenSettings;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final sync = host.pureCloudSync;
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        final paper = PaperPalette.of(context);
        final zh = Localizations.localeOf(context).languageCode == 'zh';
        final state = sync.visualState;
        final isError = state == PureNoteSyncVisualState.error;
        final isAuthErr = sync.isAuthError;

        final Color dotColor = switch (state) {
          PureNoteSyncVisualState.synced => paper.jade,
          PureNoteSyncVisualState.silentSyncing => paper.jade.withValues(
            alpha: 0.68,
          ),
          PureNoteSyncVisualState.manualSyncing => paper.jade,
          PureNoteSyncVisualState.error =>
            isAuthErr ? paper.cinnabar : paper.amberGlow,
          PureNoteSyncVisualState.disabled => paper.inkSubtle,
          PureNoteSyncVisualState.unconfigured => paper.inkSubtle.withValues(
            alpha: 0.72,
          ),
        };

        final Color textColor = switch (state) {
          PureNoteSyncVisualState.error =>
            isAuthErr ? paper.cinnabar : paper.ink,
          PureNoteSyncVisualState.manualSyncing => paper.ink,
          PureNoteSyncVisualState.synced => paper.inkMuted,
          PureNoteSyncVisualState.silentSyncing => paper.inkMuted,
          PureNoteSyncVisualState.disabled => paper.inkSubtle,
          PureNoteSyncVisualState.unconfigured => paper.inkSubtle,
        };

        final Color bgColor = isError
            ? dotColor.withValues(alpha: 0.10)
            : paper.subtleFill.withValues(alpha: 0.55);
        final Color borderColor = isError
            ? dotColor.withValues(alpha: 0.34)
            : paper.hairline.withValues(alpha: 0.75);

        final label = compact && state == PureNoteSyncVisualState.unconfigured
            ? (zh ? '未配同步' : 'No sync')
            : sync.compactStatusLabel(zh: zh);

        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () => showSyncStatusDetailSheet(
              context: context,
              host: host,
              onOpenSettings: onOpenSettings,
            ),
            child: Container(
              height: 28,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: ShapeDecoration(
                color: bgColor,
                shape: StadiumBorder(
                  side: BorderSide(color: borderColor, width: 0.8),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    key: const ValueKey('top-sync-status-dot'),
                    width: isError ? 7 : 6,
                    height: isError ? 7 : 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: dotColor,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      key: const ValueKey('top-sync-status-text'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.15,
                        fontWeight: isError ? FontWeight.w600 : FontWeight.w500,
                        color: textColor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

Future<void> showSyncStatusDetailSheet({
  required BuildContext context,
  required AppHost host,
  VoidCallback? onOpenSettings,
}) async {
  final sync = host.pureCloudSync;
  final wide = MediaQuery.sizeOf(context).width >= 680;
  if (wide) {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        shape: squircleShape(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: _SyncStatusDetailCard(
            sync: sync,
            onOpenSettings: onOpenSettings,
          ),
        ),
      ),
    );
    return;
  }
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (sheetContext) => SafeArea(
      child: _SyncStatusDetailCard(
        sync: sync,
        onOpenSettings: onOpenSettings,
      ),
    ),
  );
}

class _SyncStatusDetailCard extends StatelessWidget {
  const _SyncStatusDetailCard({
    required this.sync,
    this.onOpenSettings,
  });

  final PureCloudRealtimeSyncService sync;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);

    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        final state = sync.visualState;
        final isError = state == PureNoteSyncVisualState.error;
        final errText = sync.errorSummary(zh: zh);
        final lastTime = sync.lastSyncedAt == null
            ? (zh ? '尚未同步' : 'Never synced')
            : sync.formatSyncedTime(zh: zh);
        final rep = sync.lastReport;

        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    isError
                        ? Icons.error_outline_rounded
                        : Icons.cloud_done_outlined,
                    size: 20,
                    color: isError ? paper.cinnabar : paper.jade,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      sync.compactStatusLabel(zh: zh),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: paper.ink,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                zh
                    ? '同步通道：${sync.syncMode.label(zh: true)}（${sync.channelLabel(zh: true)}）'
                    : 'Channel: ${sync.syncMode.label(zh: false)} (${sync.channelLabel(zh: false)})',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: paper.inkMuted,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                zh ? '同步目录：${sync.syncRoot}' : 'Target: ${sync.syncRoot}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: paper.inkMuted,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                zh ? '最近同步：$lastTime' : 'Last sync: $lastTime',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: paper.inkMuted,
                ),
              ),
              if (rep != null) ...[
                const SizedBox(height: 4),
                Text(
                  zh
                      ? '上次变更：上传 ${rep.uploaded} · 拉取 ${rep.downloaded} · 共 ${rep.totalFiles} 份文件'
                      : 'Last run: ↑${rep.uploaded} ↓${rep.downloaded} · ${rep.totalFiles} files',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: paper.inkSubtle,
                  ),
                ),
              ],
              if (errText.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: paper.cinnabar.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: paper.cinnabar.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Text(
                    errText,
                    key: const ValueKey('sync-detail-error-text'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: paper.cinnabar,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (onOpenSettings != null)
                    TextButton(
                      key: const ValueKey('sync-pill-sheet-settings-btn'),
                      onPressed: () {
                        Navigator.of(context).pop();
                        onOpenSettings!();
                      },
                      child: Text(zh ? '同步设置' : 'Sync Settings'),
                    ),
                  const SizedBox(width: 8),
                  FilledButton.tonalIcon(
                    key: const ValueKey('sync-pill-sheet-retry-btn'),
                    onPressed: sync.isSyncing
                        ? null
                        : () async {
                            try {
                              await sync.probeConnection(ensureTree: true);
                              await sync.syncNow(silent: false);
                            } catch (_) {}
                          },
                    icon: const Icon(Icons.sync_rounded, size: 16),
                    label: Text(
                      isError
                          ? (zh ? '立即重试' : 'Retry Now')
                          : (zh ? '立即同步' : 'Sync Now'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
