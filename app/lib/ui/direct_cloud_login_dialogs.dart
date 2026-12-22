import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../cloud/direct/aliyun_direct_client.dart';
import '../cloud/direct/quark_direct_client.dart';
import '../cloud/purecloud_realtime_sync.dart';
import '../cloud/purenote_cloud_backend.dart';
import '../cloud/direct/qr_matrix_painter.dart';
import '../l10n/ui_text.dart';

Future<bool> showDirectCloudLoginDialog(
  BuildContext context, {
  required PureCloudRealtimeSyncService sync,
  required bool zh,
}) async {
  final res = await showDialog<bool>(
    context: context,
    builder: (_) => switch (sync.syncMode) {
      PureNoteSyncMode.quark => _QuarkDirectLoginDialog(sync: sync, zh: zh),
      PureNoteSyncMode.aliyun => _AliyunDirectLoginDialog(sync: sync, zh: zh),
      PureNoteSyncMode.googleDrive => _GoogleDirectLoginDialog(
        sync: sync,
        zh: zh,
      ),
      PureNoteSyncMode.webdav => _WebDavDirectLoginDialog(sync: sync, zh: zh),
      PureNoteSyncMode.pureCloud => const SizedBox.shrink(),
    },
  );
  return res == true;
}

Future<bool> showDirectShareCodeDialog(
  BuildContext context, {
  required PureCloudRealtimeSyncService sync,
  required bool zh,
}) async {
  final res = await showDialog<bool>(
    context: context,
    builder: (_) => _DirectShareCodeDialog(sync: sync, zh: zh),
  );
  return res == true;
}

class _QuarkDirectLoginDialog extends StatefulWidget {
  const _QuarkDirectLoginDialog({required this.sync, required this.zh});

  final PureCloudRealtimeSyncService sync;
  final bool zh;

  @override
  State<_QuarkDirectLoginDialog> createState() =>
      _QuarkDirectLoginDialogState();
}

class _QuarkDirectLoginDialogState extends State<_QuarkDirectLoginDialog> {
  late final TextEditingController _cookieCtrl;
  Timer? _pollTimer;
  QuarkQrSession? _qrSession;
  bool _loadingQr = false;
  bool _submitting = false;
  String _qrHint = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    _cookieCtrl = TextEditingController(
      text: widget.sync.directCredentials.quark.cookie,
    );
    if (!const bool.fromEnvironment('FLUTTER_TEST')) {
      unawaited(_startQr());
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _cookieCtrl.dispose();
    super.dispose();
  }

  Future<void> _startQr() async {
    if (_loadingQr || !mounted) return;
    _pollTimer?.cancel();
    setState(() {
      _loadingQr = true;
      _error = null;
      _qrHint = widget.zh ? '正在获取夸克登录二维码…' : 'Generating Quark QR code...';
    });
    try {
      final session = await widget.sync.startQuarkQrSession();
      if (!mounted) return;
      setState(() {
        _qrSession = session;
        _loadingQr = false;
        _qrHint = widget.zh
            ? '请使用手机夸克 App 扫码确认登录'
            : 'Scan with Quark mobile app to sign in';
      });
      _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        unawaited(_pollOnce(session.qrToken));
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingQr = false;
        _qrHint = widget.zh
            ? '二维码暂未加载，可点击重试或在下方粘贴 Cookie'
            : 'QR unavailable; retry or paste Cookie below';
      });
    }
  }

  Future<void> _pollOnce(String token) async {
    if (_submitting || !mounted) return;
    try {
      final res = await widget.sync.pollQuarkQrSession(
        token,
        syncImmediately: false,
      );
      if (!mounted) return;
      if (res.state == QuarkQrPollState.confirmed) {
        _pollTimer?.cancel();
        Navigator.of(context).pop(true);
      } else if (res.state == QuarkQrPollState.expired) {
        _pollTimer?.cancel();
        setState(() {
          _qrSession = null;
          _qrHint = res.message;
        });
      }
    } catch (_) {}
  }

  Future<void> _submitCookie() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.sync.connectQuarkWithCookie(
        _cookieCtrl.text,
        syncImmediately: false,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '$e'
            .replaceFirst('FormatException: ', '')
            .replaceFirst('HttpException: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.zh ? '连接夸克网盘' : 'Connect Quark Drive'),
      content: SizedBox(
        width: 430,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.zh
                    ? '连接后，笔记将双向同步到网盘根目录下的 /Pure Note。'
                    : 'Syncs your notes to /Pure Note in the drive root.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.38,
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  children: [
                    if (_qrSession != null)
                      QrMatrixView(data: _qrSession!.qrUrl, dimension: 172)
                    else if (_loadingQr)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    const SizedBox(height: 8),
                    Text(
                      _qrHint.isEmpty
                          ? (widget.zh ? '夸克 App 扫码一键登录' : 'Quark QR Sign-In')
                          : _qrHint,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelMedium,
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      alignment: WrapAlignment.center,
                      children: [
                        TextButton.icon(
                          key: const ValueKey('quark-refresh-qr-btn'),
                          onPressed: _loadingQr ? null : _startQr,
                          icon: const Icon(Icons.qr_code_rounded, size: 16),
                          label: Text(widget.zh ? '获取/刷新二维码' : 'Load QR Code'),
                        ),
                        if (_qrSession != null)
                          TextButton.icon(
                            onPressed: () => launchUrl(
                              Uri.parse(_qrSession!.qrUrl),
                              mode: LaunchMode.externalApplication,
                            ),
                            icon: const Icon(
                              Icons.open_in_new_rounded,
                              size: 16,
                            ),
                            label: Text(widget.zh ? '打开授权链接' : 'Open Link'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('quark-cookie-input'),
                controller: _cookieCtrl,
                maxLines: 2,
                minLines: 1,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: widget.zh
                      ? '或直接粘贴夸克 Cookie（含 __puus）'
                      : 'Or paste Quark Cookie (including __puus)',
                  errorText: _error,
                  suffixIcon: IconButton(
                    tooltip: widget.zh ? '粘贴' : 'Paste',
                    icon: const Icon(Icons.content_paste_rounded, size: 18),
                    onPressed: () async {
                      final clip = await Clipboard.getData(
                        Clipboard.kTextPlain,
                      );
                      final t = clip?.text?.trim() ?? '';
                      if (t.isNotEmpty && mounted) {
                        _cookieCtrl.text = t;
                      }
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context, false),
          child: const UiText('取消'),
        ),
        FilledButton(
          key: const ValueKey('quark-connect-confirm-btn'),
          onPressed: _submitting ? null : _submitCookie,
          child: Text(
            _submitting
                ? (widget.zh ? '验证中…' : 'Verifying...')
                : (widget.zh ? '验证并连接' : 'Verify & Connect'),
          ),
        ),
      ],
    );
  }
}

class _AliyunDirectLoginDialog extends StatefulWidget {
  const _AliyunDirectLoginDialog({required this.sync, required this.zh});

  final PureCloudRealtimeSyncService sync;
  final bool zh;

  @override
  State<_AliyunDirectLoginDialog> createState() =>
      _AliyunDirectLoginDialogState();
}

class _AliyunDirectLoginDialogState extends State<_AliyunDirectLoginDialog> {
  late final TextEditingController _rtCtrl;
  late final TextEditingController _clientIdCtrl;
  late final TextEditingController _clientSecretCtrl;
  late String _scope;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final ali = widget.sync.directCredentials.aliyun;
    _rtCtrl = TextEditingController(text: ali.refreshToken);
    _clientIdCtrl = TextEditingController(text: ali.clientId);
    _clientSecretCtrl = TextEditingController(text: ali.clientSecret);
    _scope = ali.driveScope == 'backup' ? 'backup' : 'resource';
  }

  @override
  void dispose() {
    _rtCtrl.dispose();
    _clientIdCtrl.dispose();
    _clientSecretCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.sync.connectAliyun(
        refreshToken: _rtCtrl.text,
        driveScope: _scope,
        clientId: _clientIdCtrl.text,
        clientSecret: _clientSecretCtrl.text,
        syncImmediately: false,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '$e'
            .replaceFirst('FormatException: ', '')
            .replaceFirst('HttpException: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.zh ? '连接阿里云盘' : 'Connect Aliyun Drive'),
      content: SizedBox(
        width: 430,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.zh
                    ? '支持 Refresh Token 自动续期，连接后自动创建 /Pure Note。'
                    : 'Auto-renews Refresh Token and creates /Pure Note.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    key: const ValueKey('aliyun-scope-resource'),
                    label: Text(widget.zh ? '资源库（推荐）' : 'Resource Drive'),
                    selected: _scope == 'resource',
                    onSelected: (_) => setState(() => _scope = 'resource'),
                  ),
                  ChoiceChip(
                    key: const ValueKey('aliyun-scope-backup'),
                    label: Text(widget.zh ? '备份盘' : 'Backup Drive'),
                    selected: _scope == 'backup',
                    onSelected: (_) => setState(() => _scope = 'backup'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('aliyun-refresh-token-input'),
                controller: _rtCtrl,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'Refresh Token',
                  errorText: _error,
                  suffixIcon: IconButton(
                    tooltip: widget.zh ? '粘贴' : 'Paste',
                    icon: const Icon(Icons.content_paste_rounded, size: 18),
                    onPressed: () async {
                      final clip = await Clipboard.getData(
                        Clipboard.kTextPlain,
                      );
                      final t = clip?.text?.trim() ?? '';
                      if (t.isNotEmpty && mounted) {
                        _rtCtrl.text = t;
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 6),
              TextButton.icon(
                onPressed: () => launchUrl(
                  Uri.parse(AliyunDirectClient.tokenHelperWebUrl),
                  mode: LaunchMode.externalApplication,
                ),
                icon: const Icon(Icons.open_in_new_rounded, size: 15),
                label: Text(
                  widget.zh
                      ? '浏览器扫码获取阿里云盘 Refresh Token'
                      : 'Get Aliyun Refresh Token in Browser',
                ),
              ),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(
                  widget.zh ? '自有 OAuth 应用参数（可选）' : 'Custom OAuth App (Optional)',
                  style: theme.textTheme.bodySmall,
                ),
                children: [
                  TextField(
                    controller: _clientIdCtrl,
                    decoration: const InputDecoration(labelText: 'App ID'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _clientSecretCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'App Secret'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context, false),
          child: const UiText('取消'),
        ),
        FilledButton(
          key: const ValueKey('aliyun-connect-confirm-btn'),
          onPressed: _submitting ? null : _submit,
          child: Text(
            _submitting
                ? (widget.zh ? '验证中…' : 'Verifying...')
                : (widget.zh ? '验证并连接' : 'Verify & Connect'),
          ),
        ),
      ],
    );
  }
}

class _GoogleDirectLoginDialog extends StatefulWidget {
  const _GoogleDirectLoginDialog({required this.sync, required this.zh});

  final PureCloudRealtimeSyncService sync;
  final bool zh;

  @override
  State<_GoogleDirectLoginDialog> createState() =>
      _GoogleDirectLoginDialogState();
}

class _GoogleDirectLoginDialogState extends State<_GoogleDirectLoginDialog> {
  late final TextEditingController _clientIdCtrl;
  late final TextEditingController _clientSecretCtrl;
  late final TextEditingController _authCodeCtrl;
  late final TextEditingController _shareCodeCtrl;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final g = widget.sync.directCredentials.google;
    final initialId = g.clientId.isNotEmpty
        ? g.clientId
        : widget.sync.settings.googleDriveClientId;
    _clientIdCtrl = TextEditingController(text: initialId);
    _clientSecretCtrl = TextEditingController(text: g.clientSecret);
    _authCodeCtrl = TextEditingController();
    _shareCodeCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _clientIdCtrl.dispose();
    _clientSecretCtrl.dispose();
    _authCodeCtrl.dispose();
    _shareCodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _signInLoopback() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.sync.connectGoogleLoopback(
        clientId: _clientIdCtrl.text,
        clientSecret: _clientSecretCtrl.text,
        openBrowser: (uri) =>
            launchUrl(uri, mode: LaunchMode.externalApplication),
        syncImmediately: false,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '$e'.replaceFirst('FormatException: ', '');
      });
    }
  }

  Future<void> _openManualAuthPage() async {
    try {
      final url = widget.sync.buildGoogleManualAuthorizeUrl(
        clientId: _clientIdCtrl.text,
        clientSecret: _clientSecretCtrl.text,
      );
      await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e'.replaceFirst('FormatException: ', ''));
    }
  }

  Future<void> _submitCodeOrShareCode() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final share = _shareCodeCtrl.text.trim();
      if (share.isNotEmpty) {
        await widget.sync.importDirectShareCode(share, syncImmediately: false);
      } else {
        await widget.sync.completeGoogleManualAuthCode(
          rawCodeOrRedirectUrl: _authCodeCtrl.text,
          clientId: _clientIdCtrl.text,
          clientSecret: _clientSecretCtrl.text,
          syncImmediately: false,
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '$e'.replaceFirst('FormatException: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.zh ? '连接 Google Drive' : 'Connect Google Drive'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.zh
                    ? '同步目录：/Pure Note'
                    : 'Sync folder: /Pure Note',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('google-direct-sharecode-input'),
                controller: _shareCodeCtrl,
                decoration: InputDecoration(
                  labelText: widget.zh
                      ? '手机快捷绑定：粘贴电脑端生成的 PNCLOUD1: 绑定码'
                      : 'Quick Bind: Paste PNCLOUD1: share code from PC',
                  hintText: 'PNCLOUD1:...',
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.content_paste_rounded, size: 18),
                    onPressed: () async {
                      final clip = await Clipboard.getData(
                        Clipboard.kTextPlain,
                      );
                      final t = clip?.text?.trim() ?? '';
                      if (t.isNotEmpty && mounted) {
                        _shareCodeCtrl.text = t;
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('google-direct-client-id-input'),
                controller: _clientIdCtrl,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: widget.zh ? 'OAuth 客户端 ID' : 'OAuth Client ID',
                  hintText: 'xxx.apps.googleusercontent.com',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('google-direct-client-secret-input'),
                controller: _clientSecretCtrl,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: widget.zh
                      ? '客户端密钥（桌面端可选）'
                      : 'Client Secret (optional)',
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.tonalIcon(
                    key: const ValueKey('google-loopback-btn'),
                    onPressed: _submitting ? null : _signInLoopback,
                    icon: const Icon(Icons.open_in_browser_rounded, size: 17),
                    label: Text(widget.zh ? '浏览器一键授权' : 'Browser Sign-In'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _submitting ? null : _openManualAuthPage,
                    icon: const Icon(Icons.link_rounded, size: 17),
                    label: Text(widget.zh ? '生成手动授权链接' : 'Manual Auth Link'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('google-manual-code-input'),
                controller: _authCodeCtrl,
                decoration: InputDecoration(
                  labelText: widget.zh
                      ? '手动授权回调码（可选）'
                      : 'Manual Authorization Code (optional)',
                  errorText: _error,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context, false),
          child: const UiText('取消'),
        ),
        FilledButton(
          key: const ValueKey('google-connect-confirm-btn'),
          onPressed: _submitting ? null : _submitCodeOrShareCode,
          child: Text(
            _submitting
                ? (widget.zh ? '连接中…' : 'Connecting...')
                : (widget.zh ? '确认绑定' : 'Bind & Connect'),
          ),
        ),
      ],
    );
  }
}

class _WebDavDirectLoginDialog extends StatefulWidget {
  const _WebDavDirectLoginDialog({required this.sync, required this.zh});

  final PureCloudRealtimeSyncService sync;
  final bool zh;

  @override
  State<_WebDavDirectLoginDialog> createState() =>
      _WebDavDirectLoginDialogState();
}

class _WebDavDirectLoginDialogState extends State<_WebDavDirectLoginDialog> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _userCtrl;
  late final TextEditingController _passCtrl;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final w = widget.sync.directCredentials.webdav;
    _urlCtrl = TextEditingController(text: w.baseUrl);
    _userCtrl = TextEditingController(text: w.username);
    _passCtrl = TextEditingController(text: w.password);
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.sync.connectWebDav(
        baseUrl: _urlCtrl.text,
        username: _userCtrl.text,
        password: _passCtrl.text,
        syncImmediately: false,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '$e'
            .replaceFirst('FormatException: ', '')
            .replaceFirst('HttpException: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.zh ? '连接 WebDAV 网盘' : 'Connect WebDAV'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('webdav-direct-url-input'),
                controller: _urlCtrl,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: widget.zh ? 'WebDAV 服务器地址' : 'WebDAV Server URL',
                  hintText: 'https://dav.jianguoyun.com/dav/',
                  errorText: _error,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('webdav-direct-user-input'),
                controller: _userCtrl,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: widget.zh ? '账号 / 用户名' : 'Username',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('webdav-direct-pass-input'),
                controller: _passCtrl,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: widget.zh ? '应用密码' : 'Password',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context, false),
          child: const UiText('取消'),
        ),
        FilledButton(
          key: const ValueKey('webdav-connect-confirm-btn'),
          onPressed: _submitting ? null : _submit,
          child: Text(
            _submitting
                ? (widget.zh ? '验证中…' : 'Verifying...')
                : (widget.zh ? '验证并连接' : 'Verify & Connect'),
          ),
        ),
      ],
    );
  }
}

class _DirectShareCodeDialog extends StatefulWidget {
  const _DirectShareCodeDialog({required this.sync, required this.zh});

  final PureCloudRealtimeSyncService sync;
  final bool zh;

  @override
  State<_DirectShareCodeDialog> createState() => _DirectShareCodeDialogState();
}

class _DirectShareCodeDialogState extends State<_DirectShareCodeDialog> {
  late final TextEditingController _inputCtrl;
  String? _exportedCode;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _inputCtrl = TextEditingController();
    unawaited(_loadExportCode());
  }

  Future<void> _loadExportCode() async {
    try {
      final code = await widget.sync.exportDirectShareCode();
      if (mounted) setState(() => _exportedCode = code);
    } catch (_) {}
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    super.dispose();
  }

  Future<void> _importCode() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.sync.importDirectShareCode(
        _inputCtrl.text,
        syncImmediately: false,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '$e'.replaceFirst('FormatException: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.zh ? '跨端一键绑定码' : 'Cross-Device Share Code'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_exportedCode != null && _exportedCode!.isNotEmpty) ...[
                Text(
                  widget.zh
                      ? '当前网盘已登录，复制下方绑定码到手机 PureNote 粘贴即可一键同账号直连同步：'
                      : 'Copy this code to PureNote on your phone for one-paste sign-in:',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const ValueKey('copy-direct-sharecode-btn'),
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: _exportedCode!),
                    );
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            widget.zh
                                ? '已复制跨端绑定码（请注意保管个人凭证）'
                                : 'Share code copied to clipboard',
                          ),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: Text(widget.zh ? '复制当前网盘绑定码' : 'Copy Share Code'),
                ),
                const SizedBox(height: 16),
              ],
              TextField(
                key: const ValueKey('import-direct-sharecode-input'),
                controller: _inputCtrl,
                maxLines: 2,
                minLines: 1,
                decoration: InputDecoration(
                  labelText: widget.zh
                      ? '粘贴另一台设备导出的 PNCLOUD1: 绑定码'
                      : 'Paste PNCLOUD1: share code from another device',
                  hintText: 'PNCLOUD1:...',
                  errorText: _error,
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.content_paste_rounded, size: 18),
                    onPressed: () async {
                      final clip = await Clipboard.getData(
                        Clipboard.kTextPlain,
                      );
                      final t = clip?.text?.trim() ?? '';
                      if (t.isNotEmpty && mounted) {
                        _inputCtrl.text = t;
                      }
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context, false),
          child: const UiText('取消'),
        ),
        FilledButton(
          key: const ValueKey('import-direct-sharecode-confirm-btn'),
          onPressed: _submitting ? null : _importCode,
          child: Text(widget.zh ? '导入并连接' : 'Import & Connect'),
        ),
      ],
    );
  }
}
