import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ai/agents/agent_account_manager.dart';
import '../ai/agents/agent_models.dart';
import '../cloud/direct/qr_matrix_painter.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'ai_brand_icon.dart';
import 'components.dart';

/// Pure, uncluttered sub-page for managing desktop AI agents (AGY & Codex),
/// multi-account isolation (T3 Code style), file edit permission guard, and
/// silent Tailscale / LAN remote connection.
class RemoteAgentsSettingsPage extends StatefulWidget {
  const RemoteAgentsSettingsPage({super.key, required this.host});

  final AppHost host;

  @override
  State<RemoteAgentsSettingsPage> createState() =>
      _RemoteAgentsSettingsPageState();
}

class _RemoteAgentsSettingsPageState extends State<RemoteAgentsSettingsPage> {
  AppHost get host => widget.host;
  AgentAccountManager get manager => host.agentAccounts;

  var _busy = false;
  var _pairingCode = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_initialProbe());
    });
  }

  Future<void> _initialProbe() async {
    if (!manager.isLoaded) {
      await manager.initialize(probeLocalClis: true, startSilentBridge: false);
    }
    if (manager.isDesktop) {
      unawaited(manager.ensureBridgeServerStarted().catchError((Object _) => false));
      unawaited(manager.refreshAllLocalAccounts().catchError((Object _) {}));
    } else {
      unawaited(manager.refreshAllRemoteNodes().catchError((Object _) {}));
      if (manager.tsnet.isOnline) {
        unawaited(manager.syncTailnetPeersAutoBridge().catchError((Object _) {}));
      }
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _persistSettings() async {
    await host.settings.save();
    await host.onSettingsChanged();
  }

  Future<void> _toggleSilentConnect(bool value) async {
    final prev = host.settings.silentAutoConnectDesktopAgents;
    setState(() => host.settings.silentAutoConnectDesktopAgents = value);
    try {
      await _persistSettings();
      if (value) {
        unawaited(manager.startSilentConnection().catchError((Object _) {}));
      }
    } catch (_) {
      if (mounted) {
        setState(() => host.settings.silentAutoConnectDesktopAgents = prev);
      }
    }
  }

  Future<void> _toggleAllowFileEdits(bool value) async {
    final prev = host.settings.agentAllowFileEdits;
    setState(() => host.settings.agentAllowFileEdits = value);
    try {
      await _persistSettings();
    } catch (_) {
      if (mounted) {
        setState(() => host.settings.agentAllowFileEdits = prev);
      }
    }
  }

  Future<void> _addIsolatedAccount(AgentEngineKind engine, bool zh) async {
    var alias = '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Row(
          children: [
            AiBrandIcon(brand: engine.defaultBrand, size: 20),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                zh ? '添加 ${engine.label} 账号' : 'Add ${engine.label} Account',
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                key: ValueKey('agent-add-alias-input-${engine.code}'),
                autofocus: true,
                onChanged: (v) => alias = v,
                decoration: InputDecoration(
                  labelText: zh ? '账号名称（选填）' : 'Account label (optional)',
                  hintText: zh
                      ? '例如：工作号 / 备用号'
                      : 'e.g. Work / Secondary',
                ),
              ),
              const SizedBox(height: 10),
              Text(
                zh
                    ? '每个账号使用独立隔离目录，互不覆盖凭据，可随时一键切换。'
                    : 'Each account uses an isolated profile directory and can be switched anytime.',
                style: Theme.of(dialog).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(zh ? '取消' : 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(zh ? '创建并登录' : 'Create & Sign In'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final created = await manager.addIsolatedAccount(
        engine: engine,
        alias: alias,
      );
      unawaited(
        manager.startOfficialOAuthLogin(created.id).catchError((Object e) {
          _toast('$e'.replaceFirst('Bad state: ', ''));
          return null;
        }),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signInAccount(AgentAccount account, {bool force = false}) async {
    try {
      await manager.startOfficialOAuthLogin(
        account.id,
        forceRelogin: force,
      );
    } catch (e) {
      _toast('$e'.replaceFirst('Bad state: ', ''));
    }
  }

  Future<void> _deleteAccount(AgentAccount account, bool zh) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(zh ? '移除该账号？' : 'Remove account?'),
        content: Text(
          zh
              ? '将从 PureNote 移除「${account.displayAlias}」配置（不会删除电脑已有笔记）。'
              : 'Remove "${account.displayAlias}" from PureNote? Your notes are unaffected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(zh ? '取消' : 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(zh ? '移除' : 'Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await manager.deleteLocalAccount(account.id);
  }

  Future<void> _copyPairingCode(bool zh) async {
    try {
      final bundle = await manager.buildDesktopPairingBundle();
      final code = bundle.encode();
      if (mounted) setState(() => _pairingCode = code);
      await Clipboard.setData(ClipboardData(text: code));
      _toast(zh ? '已复制电脑绑定码，可在手机端粘贴连接' : 'Pairing code copied');
    } catch (e) {
      _toast('$e');
    }
  }

  Future<void> _showPairingQr(bool zh) async {
    try {
      final bundle = await manager.buildDesktopPairingBundle();
      final code = bundle.encode();
      if (!mounted) return;
      setState(() => _pairingCode = code);
      await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(zh ? '手机连接绑定码' : 'Desktop Pairing QR'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              QrMatrixView(data: code, dimension: 210),
              const SizedBox(height: 12),
              Text(
                zh
                    ? '同 Tailscale 账号登录手机后会自动静默连上；也可直接复制绑定码在手机端粘贴。'
                    : 'Same Tailscale account connects silently; or copy the pairing code.',
                textAlign: TextAlign.center,
                style: Theme.of(dialog).textTheme.bodySmall,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: code));
                if (dialog.mounted) Navigator.pop(dialog);
                _toast(zh ? '已复制绑定码' : 'Copied');
              },
              child: Text(zh ? '复制绑定码' : 'Copy Code'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(zh ? '完成' : 'Done'),
            ),
          ],
        ),
      );
    } catch (e) {
      _toast('$e');
    }
  }

  Future<void> _openImportPairingDialog(bool zh) async {
    var rawCode = '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(zh ? '粘贴电脑绑定码' : 'Paste Pairing Code'),
        content: SizedBox(
          width: 400,
          child: TextFormField(
            key: const ValueKey('agent-import-pairing-input'),
            autofocus: true,
            minLines: 2,
            maxLines: 4,
            onChanged: (v) => rawCode = v,
            decoration: InputDecoration(
              hintText: 'purenote-agent://pair?data=...',
              labelText: zh ? '绑定码' : 'Pairing code',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(zh ? '取消' : 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(zh ? '连接电脑' : 'Connect'),
          ),
        ],
      ),
    );
    if (ok != true || rawCode.trim().isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      final node = await manager.importPairingCode(rawCode.trim());
      _toast(
        node.online
            ? (zh ? '已连接电脑「${node.name}」' : 'Connected to ${node.name}')
            : (zh
                  ? '已保存「${node.name}」，等待电脑上线'
                  : 'Saved ${node.name} (offline)'),
      );
    } catch (e) {
      _toast('$e'.replaceFirst('Invalid argument(s): ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startTailscale(bool zh) async {
    final hostname = manager.isDesktop ? 'PureNote-Desktop' : 'PureNote-Mobile';
    final status = await manager.tsnet.start(hostname: hostname);
    if (!mounted) return;
    if (status.authUrl.isNotEmpty) {
      final uri = Uri.tryParse(status.authUrl);
      if (uri != null) {
        unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
      }
      _toast(
        zh ? '请在浏览器完成 Tailscale 登录授权' : 'Finish Tailscale sign-in in browser',
      );
    } else if (status.isOnline) {
      if (manager.isDesktop) {
        await manager.ensureBridgeServerStarted();
        manager.bridgeServer?.ensureTsnetExposed();
      } else {
        await manager.syncTailnetPeersAutoBridge();
      }
      _toast(zh ? 'Tailscale 已连接' : 'Tailscale connected');
    } else if (status.error.isNotEmpty) {
      _toast(status.error);
    }
  }

  Widget _sectionLabel(String text) {
    final paper = PaperPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: paper.inkMuted,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.35,
        ),
      ),
    );
  }

  Widget _behaviorCard(bool zh) {
    final paper = PaperPalette.of(context);
    final settings = host.settings;
    return PureCloudOpticalSurface(
      radius: 22,
      tier: PureCloudOpticalTier.surface,
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SwitchListTile(
            key: const ValueKey('agent-silent-connect-switch'),
            value: settings.silentAutoConnectDesktopAgents,
            onChanged: _busy ? null : _toggleSilentConnect,
            secondary: const IconBadge(Icons.bolt_rounded),
            title: Text(
              zh ? '启动时静默连接电脑' : 'Silent Auto-Connect on Launch',
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: paper.ink,
              ),
            ),
            subtitle: Text(
              zh
                  ? '打开 PureNote 时自动后台连接已授权的电脑智能体'
                  : 'Connect to desktop agents silently in the background',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: paper.inkMuted,
              ),
            ),
          ),
          SwitchListTile(
            key: const ValueKey('agent-allow-write-switch'),
            value: settings.agentAllowFileEdits,
            onChanged: _busy ? null : _toggleAllowFileEdits,
            secondary: IconBadge(
              settings.agentAllowFileEdits
                  ? Icons.edit_note_rounded
                  : Icons.visibility_outlined,
            ),
            title: Text(
              zh ? '允许智能体修改电脑文件' : 'Allow Agent File Edits',
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: paper.ink,
              ),
            ),
            subtitle: Text(
              settings.agentAllowFileEdits
                  ? (zh
                        ? '读写模式：可读取并修改电脑上的文件'
                        : 'Read & write: agents may edit files on this computer')
                  : (zh
                        ? '只读模式（默认）：仅可读取电脑文件，禁止修改'
                        : 'Read-only (default): can read desktop files, cannot modify'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: settings.agentAllowFileEdits
                    ? const Color(0xFFD97706)
                    : paper.inkMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _engineAccountsCard(AgentEngineKind engine, bool zh) {
    final paper = PaperPalette.of(context);
    final accounts = manager.localAccounts
        .where((a) => a.engine == engine)
        .toList(growable: false);
    final cliInstalled = manager.isCliInstalled(engine);
    final activeLogin = manager.activeLogin;
    final showLoginBanner =
        activeLogin != null && activeLogin.engine == engine;

    return PureCloudOpticalSurface(
      key: ValueKey('agent-engine-card-${engine.code}'),
      radius: 22,
      tier: PureCloudOpticalTier.surface,
      padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AiBrandBadge(brand: engine.defaultBrand),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      engine == AgentEngineKind.agy
                          ? (zh ? 'AGY（Gemini · Claude）' : 'AGY (Gemini & Claude)')
                          : (zh ? 'Codex（GPT）' : 'Codex (GPT)'),
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: paper.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      cliInstalled
                          ? (accounts.any((a) => a.isReady)
                                ? (zh
                                      ? '已连接 ${accounts.where((a) => a.isReady).length} 个账号'
                                      : '${accounts.where((a) => a.isReady).length} account(s) connected')
                                : (zh ? '已检测到本机 CLI，等待登录' : 'CLI detected, sign in to connect'))
                          : (zh
                                ? '本机未检测到 ${engine.label} CLI'
                                : '${engine.label} CLI not installed'),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: paper.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                key: ValueKey('agent-add-${engine.code}-btn'),
                onPressed: _busy ? null : () => _addIsolatedAccount(engine, zh),
                icon: const Icon(Icons.add_rounded, size: 17),
                label: Text(zh ? '添加账号' : 'Add'),
              ),
            ],
          ),
          if (showLoginBanner) ...[
            const SizedBox(height: 10),
            PureCloudOpticalSurface(
              radius: 14,
              tier: PureCloudOpticalTier.flatCard,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      activeLogin.statusMessage,
                      style: TextStyle(fontSize: 12.5, color: paper.ink),
                    ),
                  ),
                  if (activeLogin.authUrl.isNotEmpty)
                    TextButton(
                      onPressed: () => unawaited(manager.reopenActiveLoginUrl()),
                      child: Text(zh ? '打开' : 'Open'),
                    ),
                  TextButton(
                    onPressed: () => unawaited(manager.cancelActiveLogin()),
                    child: Text(zh ? '取消' : 'Cancel'),
                  ),
                ],
              ),
            ),
          ],
          if (accounts.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (var i = 0; i < accounts.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              _accountRow(accounts[i], zh),
            ],
          ],
        ],
      ),
    );
  }

  Widget _accountRow(AgentAccount account, bool zh) {
    final paper = PaperPalette.of(context);
    final ready = account.isReady;
    final err = manager.lastLoginErrorFor(account.id);
    final statusColor = ready
        ? const Color(0xFF10B981)
        : (account.status == AgentAuthStatus.error
              ? const Color(0xFFEF4444)
              : paper.inkSubtle);
    final subParts = <String>[
      if (ready)
        '${account.models.length} ${zh ? '个模型' : 'models'}'
      else
        (account.statusDetail.isNotEmpty
            ? account.statusDetail
            : (zh ? '未登录' : 'Signed out')),
      if (account.quotaSummary.isNotEmpty) account.quotaSummary,
    ];

    return PureCloudOpticalSurface(
      key: ValueKey('agent-account-row-${account.id}'),
      radius: 15,
      tier: PureCloudOpticalTier.flatCard,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: statusColor,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            account.displayAlias,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.6,
                              fontWeight: FontWeight.w600,
                              color: paper.ink,
                            ),
                          ),
                        ),
                        if (account.useSystemHome) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: paper.menuActiveFill,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              zh ? '本机默认' : 'Default',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: paper.menuActiveInk,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.8, color: paper.inkMuted),
                    ),
                  ],
                ),
              ),
              if (!ready)
                FilledButton.tonal(
                  key: ValueKey('agent-login-btn-${account.id}'),
                  onPressed: _busy ? null : () => _signInAccount(account),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  child: Text(zh ? '登录' : 'Sign In'),
                )
              else
                IconButton(
                  tooltip: zh ? '刷新状态与模型' : 'Refresh',
                  visualDensity: VisualDensity.compact,
                  onPressed: _busy
                      ? null
                      : () => unawaited(manager.refreshLocalAccount(account.id)),
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 18,
                    color: paper.inkMuted,
                  ),
                ),
              if (!account.useSystemHome)
                IconButton(
                  tooltip: zh ? '移除账号' : 'Remove',
                  visualDensity: VisualDensity.compact,
                  onPressed: _busy ? null : () => _deleteAccount(account, zh),
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 18,
                    color: paper.inkSubtle,
                  ),
                ),
            ],
          ),
          if (ready && account.quotaWindows.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final q in account.quotaWindows)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: paper.menuActiveFill.withValues(alpha: 0.72),
                    ),
                    child: Text(
                      '${q.group.contains('Claude') ? 'Claude ' : (q.group.contains('Gemini') ? 'Gemini ' : '')}${q.shortKindLabel(zh: zh)} ${q.remainingPercent}%',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: q.remainingPercent <= 15
                            ? const Color(0xFFDC2626)
                            : paper.inkMuted,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (err != null && err.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              err,
              style: const TextStyle(fontSize: 11.5, color: Color(0xFFDC2626)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _tailscaleBridgeCard(bool zh) {
    final paper = PaperPalette.of(context);
    final ts = manager.tsnet.status;
    final online = manager.tsnet.isOnline;
    final starting = manager.tsnet.isStarting;
    final srv = manager.bridgeServer;

    return PureCloudOpticalSurface(
      key: const ValueKey('agent-tailscale-bridge-card'),
      radius: 22,
      tier: PureCloudOpticalTier.surface,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const IconBadge(Icons.hub_outlined),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zh ? 'Tailscale 远程直连' : 'Tailscale Direct Bridge',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: paper.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      online
                          ? (zh
                                ? '已在线 · ${ts.primaryIp.isNotEmpty ? ts.primaryIp : ts.hostname}（同账号手机自动静默直连）'
                                : 'Online · ${ts.primaryIp} (auto-connects mobile)')
                          : (starting
                                ? (zh ? '正在连接 Tailscale…' : 'Connecting…')
                                : (zh
                                      ? '内置免 VPN 模式：电脑与手机登录同一 Tailscale 账号即可跨网静默互通'
                                      : 'Built-in zero-VPN mode: sign in with the same Tailscale account')),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: online
                            ? const Color(0xFF059669)
                            : paper.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (online)
                TextButton(
                  onPressed: () => unawaited(manager.tsnet.stop()),
                  child: Text(zh ? '断开' : 'Stop'),
                )
              else
                FilledButton.tonal(
                  key: const ValueKey('agent-start-tsnet-btn'),
                  onPressed: starting ? null : () => _startTailscale(zh),
                  child: Text(
                    ts.authUrl.isNotEmpty
                        ? (zh ? '去授权' : 'Authorize')
                        : (zh ? '开启' : 'Start'),
                  ),
                ),
            ],
          ),
          if (ts.authUrl.isNotEmpty && !online) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () {
                  final uri = Uri.tryParse(ts.authUrl);
                  if (uri != null) {
                    unawaited(
                      launchUrl(uri, mode: LaunchMode.externalApplication),
                    );
                  }
                },
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: Text(zh ? '打开 Tailscale 登录链接' : 'Open Tailscale Auth'),
              ),
            ),
          ],
          if (manager.isDesktop) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey('agent-copy-pairing-code-btn'),
                  onPressed: () => _copyPairingCode(zh),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: Text(zh ? '复制绑定码' : 'Copy Code'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('agent-show-qr-btn'),
                  onPressed: () => _showPairingQr(zh),
                  icon: const Icon(Icons.qr_code_2_rounded, size: 17),
                  label: Text(zh ? '二维码' : 'QR Code'),
                ),
                if (srv != null && srv.isRunning)
                  Text(
                    zh
                        ? '本地端口 ${srv.port} 已就绪'
                        : 'Port ${srv.port} ready',
                    style: TextStyle(fontSize: 11.8, color: paper.inkSubtle),
                  ),
              ],
            ),
            if (_pairingCode.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                zh ? '绑定码已就绪（点击「复制绑定码」分享给自己的手机）' : 'Pairing code ready',
                style: TextStyle(fontSize: 11.5, color: paper.inkSubtle),
              ),
            ],
          ] else ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey('agent-scan-desktop-btn'),
                  onPressed: () => unawaited(
                    manager.syncTailnetPeersAutoBridge().then(
                      (_) => manager.refreshAllRemoteNodes(),
                    ),
                  ),
                  icon: const Icon(Icons.radar_rounded, size: 16),
                  label: Text(zh ? '扫描电脑' : 'Scan Desktop'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('agent-import-pairing-btn'),
                  onPressed: () => _openImportPairingDialog(zh),
                  icon: const Icon(Icons.link_rounded, size: 16),
                  label: Text(zh ? '粘贴绑定码' : 'Paste Code'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _mobileRemoteNodesCard(bool zh) {
    final paper = PaperPalette.of(context);
    final nodes = manager.remoteNodes;
    return PureCloudOpticalSurface(
      radius: 22,
      tier: PureCloudOpticalTier.surface,
      padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  zh ? '已连接电脑' : 'Connected Desktops',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: paper.ink,
                  ),
                ),
              ),
              IconButton(
                tooltip: zh ? '全部刷新' : 'Refresh all',
                visualDensity: VisualDensity.compact,
                onPressed: () => unawaited(manager.refreshAllRemoteNodes()),
                icon: Icon(Icons.refresh_rounded, size: 18, color: paper.inkMuted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (nodes.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                zh
                    ? '暂未连接电脑。在电脑和手机登录同一 Tailscale 账号后将自动出现，或点击上方「粘贴绑定码」。'
                    : 'No desktop linked yet. Sign in to Tailscale on both devices or paste a pairing code.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: paper.inkMuted,
                  height: 1.45,
                ),
              ),
            )
          else
            for (var i = 0; i < nodes.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              _remoteNodeRow(nodes[i], zh),
            ],
        ],
      ),
    );
  }

  Widget _remoteNodeRow(RemoteBridgeNode node, bool zh) {
    final paper = PaperPalette.of(context);
    final readyCount = node.accounts.where((a) => a.isReady).length;
    return PureCloudOpticalSurface(
      key: ValueKey('agent-remote-node-${node.id}'),
      radius: 15,
      tier: PureCloudOpticalTier.flatCard,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: node.online ? const Color(0xFF10B981) : paper.inkSubtle,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  node.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.8,
                    fontWeight: FontWeight.w600,
                    color: paper.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  node.online
                      ? (zh
                            ? '在线 · $readyCount 个智能体就绪 · ${node.allowWriteFiles ? '允许改文件' : '只读'}'
                            : 'Online · $readyCount ready · ${node.allowWriteFiles ? 'Read/Write' : 'Read-only'}')
                      : (node.lastError.isNotEmpty
                            ? node.lastError
                            : (zh ? '离线' : 'Offline')),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.8, color: paper.inkMuted),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: zh ? '刷新' : 'Refresh',
            visualDensity: VisualDensity.compact,
            onPressed: () => unawaited(manager.refreshRemoteNode(node.id)),
            icon: Icon(Icons.refresh_rounded, size: 18, color: paper.inkMuted),
          ),
          IconButton(
            tooltip: zh ? '移除' : 'Remove',
            visualDensity: VisualDensity.compact,
            onPressed: () => unawaited(manager.deleteRemoteNode(node.id)),
            icon: Icon(
              Icons.delete_outline_rounded,
              size: 18,
              color: paper.inkSubtle,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final reduced = host.settings.effectiveGlassEffects == 'reduced';

    return LiquidAmbientCanvas(
      slot: 'records',
      reduced: reduced,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          flexibleSpace: const DesktopTitleBarDragRegion(),
          title: Text(zh ? '智能体连接' : 'Desktop Agents'),
          actions: [
            IconButton(
              tooltip: zh ? '刷新' : 'Refresh',
              onPressed: manager.isRefreshing
                  ? null
                  : () => unawaited(
                        manager.isDesktop
                            ? manager.refreshAllLocalAccounts()
                            : manager.refreshAllRemoteNodes(),
                      ),
              icon: const Icon(Icons.refresh_rounded, size: 20),
            ),
            const DesktopWindowControls(inAppBar: true),
          ],
        ),
        body: ListenableBuilder(
          listenable: Listenable.merge([manager, manager.tsnet]),
          builder: (context, _) {
            return PureCenteredBody(
              maxWidth: RecordingStyle.innerPageMaxWidth,
              child: ListView(
                key: const ValueKey('remote-agents-settings-list'),
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
                children: [
                  _sectionLabel(zh ? '连接与文件权限' : 'Connection & Permissions'),
                  _behaviorCard(zh),
                  const SizedBox(height: 18),
                  if (manager.isDesktop) ...[
                    _sectionLabel(zh ? '本机智能体多账号' : 'Desktop Agent Accounts'),
                    _engineAccountsCard(AgentEngineKind.agy, zh),
                    const SizedBox(height: 12),
                    _engineAccountsCard(AgentEngineKind.codex, zh),
                    const SizedBox(height: 18),
                    _sectionLabel(zh ? '手机远程控制' : 'Mobile Remote Control'),
                    _tailscaleBridgeCard(zh),
                  ] else ...[
                    _sectionLabel(zh ? '远程连接电脑' : 'Connect to Desktop'),
                    _tailscaleBridgeCard(zh),
                    const SizedBox(height: 14),
                    _mobileRemoteNodesCard(zh),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
