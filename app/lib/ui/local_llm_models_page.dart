import 'dart:async';

import 'package:flutter/material.dart';

import '../ai/local_llm/llm_model_registry.dart';
import '../ai/local_llm/local_llm_runtime_manager.dart';
import '../ai/local_llm/local_model_manager.dart';
import '../l10n/ui_text.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'ai_brand_icon.dart';
import 'components.dart';

/// Settings -> Local Offline Models (Qwen) management page.
/// Renders strictly the built-in local Qwen models from [LlmModelRegistry]
/// (no Gemma, no empty placeholder slots) with resumable ModelScope / hf-mirror
/// downloads, integrity verification, RAM residency indicator, and one-tap deletion.
class LocalLlmModelsPage extends StatefulWidget {
  const LocalLlmModelsPage({super.key, required this.host});

  final AppHost host;

  @override
  State<LocalLlmModelsPage> createState() => _LocalLlmModelsPageState();
}

class _LocalLlmModelsPageState extends State<LocalLlmModelsPage> {
  LocalModelManager get _manager => widget.host.localModels;
  LocalLlmRuntimeManager get _runtime => widget.host.localLlmRuntime;

  @override
  void initState() {
    super.initState();
    unawaited(_manager.refresh().catchError((Object _) {}));
  }

  void _runSafeAction(Future<void> Function() action) {
    unawaited(() async {
      try {
        await action();
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('操作失败：$error')),
        );
      }
    }());
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    const gb = 1024 * 1024 * 1024;
    const mb = 1024 * 1024;
    const kb = 1024;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
    if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  String _formatSpeed(double bytesPerSec) {
    if (bytesPerSec <= 1) return '';
    const mb = 1024 * 1024;
    const kb = 1024;
    if (bytesPerSec >= mb) {
      return '${(bytesPerSec / mb).toStringAsFixed(1)} MB/s';
    }
    return '${(bytesPerSec / kb).toStringAsFixed(0)} KB/s';
  }

  Future<void> _confirmDelete(LocalModelState state) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const UiText('删除本地模型'),
        content: Text(
          '确定删除 ${state.spec.displayName}（${_formatBytes(state.downloadedBytes)}）？\n'
          '删除后释放磁盘与运存空间，历史对话与已提炼知识点不受影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const UiText('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _manager.deleteModel(state.spec.id);
    // If active selection pointed to the deleted model, fall back to cloud.
    var settingsChanged = false;
    if (widget.host.settings.activeChatModelId == state.spec.id) {
      widget.host.settings.activeChatModelId = deepseekCloudModelId;
      settingsChanged = true;
    }
    if (widget.host.settings.activeKbModelId == state.spec.id) {
      widget.host.settings.activeKbModelId = deepseekCloudModelId;
      settingsChanged = true;
    }
    if (widget.host.settings.defaultAiModelId == state.spec.id) {
      widget.host.settings.defaultAiModelId = defaultQuickActionModelId;
      widget.host.settings.defaultAiThinkingLevel =
          defaultQuickActionThinkingLevel.wireValue;
      settingsChanged = true;
    }
    if (settingsChanged) {
      await widget.host.settings.save();
      await widget.host.onSettingsChanged();
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已删除 ${state.spec.displayName}')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final reduced = widget.host.settings.effectiveGlassEffects == 'reduced';

    return LiquidAmbientCanvas(
      reduced: reduced,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          flexibleSpace: const DesktopTitleBarDragRegion(),
          title: UiText(
            '本地离线模型',
            style: EditorialStyle.bookCoverTitle(context, size: 17),
          ),
          actions: const [
            DesktopWindowControls(inAppBar: true),
          ],
        ),
        body: ListenableBuilder(
          listenable: Listenable.merge([_manager, _runtime]),
          builder: (context, _) {
            final states = _manager.allStates;
            final loadedId = _runtime.loadedModelId;
            final loadingId = _runtime.loadingModelId;
            final loadedSpec = LlmModelRegistry.byId(loadedId);
            final loadingSpec = LlmModelRegistry.byId(loadingId);

            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 32),
                  children: [
                    LiquidCard(
                      radius: 16,
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const IconBadge(Icons.memory_rounded, size: 42),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '本地推理运存状态',
                                      style: theme.textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w700,
                                        color: paper.ink,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      loadingSpec != null
                                          ? '正在加载 ${loadingSpec.displayName}…'
                                          : loadedSpec != null
                                          ? '当前驻留运存：${loadedSpec.displayName}（切换模型自动先卸载再加载，闲置 3 分钟自动回收）'
                                          : '当前未加载本地模型（运存占用 0 MB，磁盘按需下载）',
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: paper.inkMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (loadedSpec != null && !_runtime.isGenerating)
                                CloudGlassCapsuleButton(
                                  key: const ValueKey('local-llm-unload-ram-btn'),
                                  label: '释放运存',
                                  localizeLabel: false,
                                  subtle: true,
                                  onTap: () => unawaited(_runtime.unload()),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '默认走魔搭社区国内 CDN 免代理下载（异常自动回退镜像备源），支持 HTTP Range 断点续传与字节/SHA256 完整性校验；统一锁定关闭 Thinking 模式以提速降发热。',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: paper.inkSubtle,
                              height: 1.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    for (final state in states) ...[
                      _buildModelCard(context, state, loadedId == state.spec.id),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildModelCard(
    BuildContext context,
    LocalModelState state,
    bool inRam,
  ) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final spec = state.spec;
    final pct = (state.progress * 100).round().clamp(0, 100);
    final speedLabel = _formatSpeed(state.bytesPerSecond);

    final statusText = switch (state.status) {
      LocalModelStatus.notDownloaded => '未下载（本地占用 0 MB）',
      LocalModelStatus.downloading =>
        '下载中 $pct%${speedLabel.isNotEmpty ? ' · $speedLabel' : ''}${state.activeSourceLabel.isNotEmpty ? ' · ${state.activeSourceLabel}' : ''}',
      LocalModelStatus.paused =>
        '已暂停（已下载 ${_formatBytes(state.downloadedBytes)} / ${_formatBytes(state.effectiveTotalBytes)}）',
      LocalModelStatus.verifying => '正在校验完整性（文件大小与 SHA256）…',
      LocalModelStatus.ready =>
        inRam ? '已就绪 · 运存已加载' : '已就绪（${_formatBytes(state.downloadedBytes)}）',
      LocalModelStatus.error => '下载中断（已保留断点）',
    };

    return LiquidCard(
      key: ValueKey('local-model-card-${spec.id}'),
      radius: 16,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const AiBrandBadge(brand: AiBrand.qwen, size: 42),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          spec.displayName,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: paper.ink,
                          ),
                        ),
                        CloudGlassStatusBadge(
                          label: spec.shortBadge,
                          tone: state.isReady
                              ? CloudGlassBadgeTone.accent
                              : CloudGlassBadgeTone.neutral,
                        ),
                        CloudGlassStatusBadge(
                          label: spec.sizeLabel,
                          tone: CloudGlassBadgeTone.neutral,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      spec.description,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: paper.inkMuted,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            statusText,
            style: theme.textTheme.labelMedium?.copyWith(
              color: state.isReady ? paper.ink : paper.inkMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (state.isDownloading || state.isPaused || state.isVerifying) ...[
            const SizedBox(height: 8),
            if (state.isVerifying)
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  minHeight: 4,
                  backgroundColor: paper.hairline,
                  valueColor: AlwaysStoppedAnimation<Color>(paper.ink),
                ),
              )
            else
              AtelierProgressBar(progress: state.progress),
            const SizedBox(height: 4),
            Text(
              '${_formatBytes(state.downloadedBytes)} / ${_formatBytes(state.effectiveTotalBytes)}',
              style: EditorialStyle.tabular(
                theme.textTheme.labelSmall?.copyWith(color: paper.inkSubtle),
              ),
            ),
          ],
          if (state.errorMessage.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              state.errorMessage,
              style: theme.textTheme.bodySmall?.copyWith(
                color: paper.ink,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (state.status == LocalModelStatus.notDownloaded)
                CloudGlassCapsuleButton(
                  key: ValueKey('local-model-download-${spec.id}'),
                  icon: Icons.download_rounded,
                  label: '下载模型',
                  localizeLabel: false,
                  primary: true,
                  onTap: () => _runSafeAction(
                    () => _manager.startOrResumeDownload(spec.id),
                  ),
                ),
              if (state.isDownloading) ...[
                CloudGlassCapsuleButton(
                  key: ValueKey('local-model-pause-${spec.id}'),
                  icon: Icons.pause_rounded,
                  label: '暂停',
                  localizeLabel: false,
                  onTap: () => _manager.pauseDownload(spec.id),
                ),
                CloudGlassCapsuleButton(
                  key: ValueKey('local-model-cancel-${spec.id}'),
                  icon: Icons.close_rounded,
                  label: '取消',
                  localizeLabel: false,
                  subtle: true,
                  onTap: () => _runSafeAction(
                    () => _manager.cancelDownload(spec.id),
                  ),
                ),
              ],
              if (state.isPaused || state.status == LocalModelStatus.error) ...[
                CloudGlassCapsuleButton(
                  key: ValueKey('local-model-resume-${spec.id}'),
                  icon: Icons.play_arrow_rounded,
                  label: '继续下载',
                  localizeLabel: false,
                  primary: true,
                  onTap: () => _runSafeAction(
                    () => _manager.startOrResumeDownload(spec.id),
                  ),
                ),
                CloudGlassCapsuleButton(
                  key: ValueKey('local-model-cancel-${spec.id}'),
                  icon: Icons.delete_outline_rounded,
                  label: '取消并清理',
                  localizeLabel: false,
                  subtle: true,
                  onTap: () => _runSafeAction(
                    () => _manager.cancelDownload(spec.id),
                  ),
                ),
              ],
              if (state.isReady)
                CloudGlassCapsuleButton(
                  key: ValueKey('local-model-delete-${spec.id}'),
                  icon: Icons.delete_outline_rounded,
                  label: '删除本地模型',
                  localizeLabel: false,
                  subtle: true,
                  onTap: () => _runSafeAction(() => _confirmDelete(state)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
