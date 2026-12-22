import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ai/ai_usage.dart';
import '../ai/local_llm/llm_model_registry.dart';
import '../cloud/purenote_mirror_models.dart';
import '../l10n/ui_text.dart';
import '../projects/project_models.dart';
import '../projects/project_store.dart';
import '../services/app_update_service.dart';
import '../settings/app_settings.dart';
import '../settings/wallpaper_pref.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../vault/saf_vault_fs.dart';
import 'ai_writing_settings_page.dart';
import 'components.dart';
import 'display_info.dart';
import 'library_transfer.dart';
import 'local_llm_models_page.dart';
import 'storage_status.dart';

enum DeveloperSectionFocus {
  none,
  googleDrive,
  domesticDrive,
}

/// Secondary settings page ("Developer Options & Guide") that collects all
/// advanced/low-level configuration and documentation without cluttering the
/// everyday Settings screen.
class DeveloperSettingsPage extends StatefulWidget {
  const DeveloperSettingsPage({
    super.key,
    required this.host,
    this.initialFocusSection = DeveloperSectionFocus.none,
  });

  final AppHost host;
  final DeveloperSectionFocus initialFocusSection;

  @override
  State<DeveloperSettingsPage> createState() => _DeveloperSettingsPageState();
}

class _DeveloperSettingsPageState extends State<DeveloperSettingsPage> {
  late final TextEditingController _vault;
  late final TextEditingController _base;
  late final TextEditingController _gdriveClientId;
  final _gdriveClientSecret = TextEditingController();
  late final TextEditingController _aliyunRoot;
  late final TextEditingController _quarkRoot;
  late final TextEditingController _webdavUrl;
  late final TextEditingController _webdavUser;
  final _webdavPassword = TextEditingController();

  var _busy = false;
  var _projectsLoaded = false;
  var _projects = <Project>[];
  var _hasWebdavPassword = false;
  var _usageLoaded = false;
  var _usageTotal = const AiUsage();
  var _usageLedgerFiles = 0;


  AppHost get host => widget.host;
  LibraryTransfer get transfer => LibraryTransfer(host.library);

  @override
  void initState() {
    super.initState();
    final s = host.settings;
    _vault = TextEditingController(text: s.vaultPath);
    _base = TextEditingController(text: s.aiBaseUrl);
    _gdriveClientId = TextEditingController(text: s.googleDriveClientId);
    _aliyunRoot = TextEditingController(text: s.cloudMirrorAliyunRoot);
    _quarkRoot = TextEditingController(text: s.cloudMirrorQuarkRoot);
    _webdavUrl = TextEditingController(text: s.cloudMirrorWebdavUrl);
    _webdavUser = TextEditingController(text: s.cloudMirrorWebdavUsername);
    unawaited(_loadMirrorMeta());
    unawaited(_loadProjects());
    unawaited(_loadUsageDiagnostics());
  }

  @override
  void dispose() {
    _vault.dispose();
    _base.dispose();
    _gdriveClientId.dispose();
    _gdriveClientSecret.dispose();
    _aliyunRoot.dispose();
    _quarkRoot.dispose();
    _webdavUrl.dispose();
    _webdavUser.dispose();
    _webdavPassword.dispose();
    super.dispose();
  }

  Future<void> _loadMirrorMeta() async {
    try {
      await host.cloudMirror.ensureLoaded();
      final hasPass = await host.cloudMirror.hasWebdavPassword();
      if (mounted) {
        setState(() => _hasWebdavPassword = hasPass);
      }
    } catch (_) {}
  }

  Future<void> _loadUsageDiagnostics() async {
    try {
      final fs = host.library.repo.fs;
      const usageDir = '.recording/knowledge/usage';
      var acc = const AiUsage();
      var count = 0;
      if (await fs.exists(usageDir)) {
        final entries = await fs.list(usageDir);
        for (final entry in entries) {
          if (entry.isDirectory || !entry.name.endsWith('.json')) continue;
          try {
            final ledger = AiUsageLedger(fs, '$usageDir/${entry.name}');
            final item = await ledger.read();
            if (!item.isEmpty) {
              acc = acc + item;
              count++;
            }
          } catch (_) {}
        }
      }
      if (mounted) {
        setState(() {
          _usageTotal = acc;
          _usageLedgerFiles = count;
          _usageLoaded = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _usageLoaded = true);
    }
  }

  Future<void> _loadProjects() async {
    try {
      final list = await host.projects.listProjects();
      if (mounted) {
        setState(() {
          _projects = list.projects
              .where(
                (p) => !p.builtin && p.id != ProjectStore.defaultProjectId,
              )
              .toList();
          _projectsLoaded = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _projectsLoaded = true);
    }
  }

  void _toast(String text, {bool localize = true}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: localize ? UiText(text) : Text(text)),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      final raw = '$error'
          .replaceFirst('Bad state: ', '')
          .replaceFirst('StateError: ', '')
          .replaceFirst('Invalid argument(s): ', '')
          .replaceFirst('HttpException: ', '')
          .replaceFirst('FormatException: ', '')
          .trim();
      _toast(
        raw.isNotEmpty ? raw : '操作未完成，请检查文件、目录权限或系统安全存储后重试',
        localize: raw.isEmpty,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _persist() async {
    await host.settings.save();
    await host.onSettingsChanged();
    host.cloudMirror.notifySettingsChanged();
  }

  // --- Google Drive OAuth actions ---

  Future<void> _saveGoogleCredentials() async {
    final clientId = _gdriveClientId.text.trim();
    final secret = _gdriveClientSecret.text.trim();
    await host.cloudMirror.saveGoogleOAuthCredentials(
      clientId: clientId,
      clientSecret: secret.isEmpty ? null : secret,
    );
    _gdriveClientSecret.clear();
    await host.onSettingsChanged();
    _toast('Google Drive 凭证已安全保存');
  }

  Future<void> _startGoogleLoopbackSignIn() async {
    final clientId = _gdriveClientId.text.trim();
    if (clientId.isEmpty) {
      _toast('请先填写 Google OAuth Client ID');
      return;
    }
    final secret = _gdriveClientSecret.text.trim();
    await host.cloudMirror.saveGoogleOAuthCredentials(
      clientId: clientId,
      clientSecret: secret.isEmpty ? null : secret,
    );
    _gdriveClientSecret.clear();
    final status = await host.cloudMirror.startLoopbackOAuthSignIn(
      clientId: clientId,
    );
    if (!mounted) return;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final acct = status.accountEmail.isNotEmpty
        ? ' (${status.accountEmail})'
        : '';
    _toast(
      zh ? 'Google Drive 授权成功$acct' : 'Google Drive signed in$acct',
      localize: false,
    );
  }

  Future<void> _pasteGoogleAuthCodeDialog() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final clientId = _gdriveClientId.text.trim();
    if (clientId.isEmpty) {
      _toast('请先填写 Google OAuth Client ID');
      return;
    }
    final secret = _gdriveClientSecret.text.trim();
    await host.cloudMirror.saveGoogleOAuthCredentials(
      clientId: clientId,
      clientSecret: secret.isEmpty ? null : secret,
    );
    _gdriveClientSecret.clear();
    if (!mounted) return;

    final authUri = host.cloudMirror.buildGoogleOAuthAuthorizeUrl(
      clientId: clientId,
    );
    var codeText = '';
    final submitted = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const UiText('手动粘贴 Google 授权码'),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              UiText(
                '先打开下方授权链接并允许访问 Google Drive，然后将浏览器返回的授权码或完整回调链接粘贴到输入框中。',
                style: Theme.of(dialog).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => launchUrl(
                      authUri,
                      mode: LaunchMode.externalApplication,
                    ),
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: const UiText('打开授权页面'),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: authUri.toString()),
                      );
                      if (dialog.mounted) {
                        ScaffoldMessenger.of(dialog).showSnackBar(
                          const SnackBar(content: UiText('授权链接已复制')),
                        );
                      }
                    },
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const UiText('复制授权链接'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextFormField(
                onChanged: (v) => codeText = v,
                decoration: InputDecoration(
                  labelText: uiLabel(dialog, '授权码或完整回调 URL'),
                  hintText: '4/0A... or http://127.0.0.1/?code=...',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, codeText.trim()),
            child: const UiText('完成授权'),
          ),
        ],
      ),
    );
    if (submitted == null || submitted.isEmpty || !mounted) return;
    final status = await host.cloudMirror.exchangeGoogleOAuthCode(
      code: submitted,
      clientId: clientId,
    );
    if (!mounted) return;
    final acct = status.accountEmail.isNotEmpty
        ? ' (${status.accountEmail})'
        : '';
    _toast(
      zh ? 'Google Drive 授权成功$acct' : 'Google Drive signed in$acct',
      localize: false,
    );
  }

  Future<void> _signOutGoogleDrive() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const UiText('退出 Google Drive 授权？'),
        content: const UiText('退出后将停止自动向 Google Drive 镜像，本地笔记与云端已有文件不会被删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const UiText('退出授权'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await host.cloudMirror.signOutGoogleDrive();
    _toast('已退出 Google Drive 授权');
  }

  Future<void> _testCloudMirrorConnection() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    if (host.settings.cloudMirrorProvider == 'off') {
      _toast('请先在设置页选择要同步的网盘');
      return;
    }
    final ok = await host.cloudMirror.checkConnection();
    if (!mounted) return;
    if (ok) {
      _toast(
        host.cloudMirror.connectionSummary(zh: zh),
        localize: false,
      );
    } else {
      final err = host.cloudMirror.lastError ?? '';
      _toast(
        err.isNotEmpty
            ? err
            : (zh ? '连接失败，请核对凭证或网盘桥接状态' : 'Connection check failed'),
        localize: false,
      );
    }
  }

  // --- Domestic Drive / WebDAV actions ---

  Future<void> _saveDriveAndWebdavConfig() async {
    final webdavUrl = _webdavUrl.text.trim();
    if (webdavUrl.isNotEmpty) {
      final uri = Uri.tryParse(webdavUrl);
      if (uri == null ||
          !['http', 'https'].contains(uri.scheme) ||
          uri.host.isEmpty) {
        _toast('请输入有效的 http 或 https WebDAV 地址');
        return;
      }
    }
    host.settings.cloudMirrorAliyunRoot = normalizeMirrorRoot(
      _aliyunRoot.text,
      fallback: '/aliyun/PureNote',
    );
    host.settings.cloudMirrorQuarkRoot = normalizeMirrorRoot(
      _quarkRoot.text,
      fallback: '/quark/PureNote',
    );
    host.settings.cloudMirrorWebdavUrl = webdavUrl;
    host.settings.cloudMirrorWebdavUsername = _webdavUser.text.trim();
    _aliyunRoot.text = host.settings.cloudMirrorAliyunRoot;
    _quarkRoot.text = host.settings.cloudMirrorQuarkRoot;

    final pass = _webdavPassword.text.trim();
    if (pass.isNotEmpty) {
      await host.cloudMirror.saveWebdavPassword(pass);
      _webdavPassword.clear();
      _hasWebdavPassword = true;
    }
    await _persist();
    if (mounted) setState(() {});
    _toast('网盘根目录与 WebDAV 配置已保存');
  }

  Future<void> _clearWebdavPassword() async {
    await host.cloudMirror.saveWebdavPassword('');
    _webdavPassword.clear();
    if (mounted) setState(() => _hasWebdavPassword = false);
    _toast('已清除 WebDAV 密码');
  }

  // --- AI low-level actions (migrated intact) ---

  String _profileSummary() {
    final custom = [
      for (final entry in aiModelRoles.entries)
        if (!host.settings.aiProfile(entry.key).inherited) entry.value,
    ];
    return custom.isEmpty
        ? '全部沿用上面的地址与模型，可分别为对话、教材提取、视觉与学情分析指定模型'
        : '已单独指定：${custom.join('、')}';
  }

  Future<void> _saveAiBase() async {
    final address = _base.text.trim();
    final uri = Uri.tryParse(address);
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty) {
      _toast('请输入完整的 http 或 https API 地址');
      return;
    }
    host.settings.aiBaseUrl = address;
    await _persist();
    _toast('AI 连接设置已保存');
  }

  Future<void> _editAiProfiles() async {
    final settings = host.settings;
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const UiText('分用途模型'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final entry in aiModelRoles.entries)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: UiText(entry.value),
                subtitle: settings.aiProfile(entry.key).inherited
                    ? UiText(
                        'Use shared settings · ${settings.aiModel}',
                        style: Theme.of(dialog).textTheme.bodySmall,
                      )
                    : Text(
                        settings.aiProfile(entry.key).model,
                        style: Theme.of(dialog).textTheme.bodySmall,
                      ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(dialog);
                  _editAiProfile(entry.key, entry.value);
                },
              ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: UiText(
                '所有用途共用同一个安全存储中的密钥；只填写需要的模型，留空沿用通用设置。',
                style: Theme.of(dialog).textTheme.bodySmall,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const UiText('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _editAiProfile(String role, String label) async {
    final settings = host.settings;
    final raw = settings.aiProfiles[role];
    var baseValue = raw?['baseUrl'] ?? '';
    var modelValue = raw?['model'] ?? '';
    final action = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(
          Localizations.localeOf(dialog).languageCode == 'zh'
              ? '${uiLabel(dialog, label)}模型'
              : '${uiLabel(dialog, label)} Model',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              initialValue: baseValue,
              keyboardType: TextInputType.url,
              onChanged: (v) => baseValue = v,
              decoration: InputDecoration(
                labelText: uiLabel(context, 'API 地址（留空沿用）'),
                hintText: uiLabel(context, 'https://…'),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: modelValue,
              onChanged: (v) => modelValue = v,
              decoration: InputDecoration(
                labelText: uiLabel(context, '模型名称（留空沿用）'),
                hintText: settings.aiModel,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, 'reset'),
            child: const UiText('恢复默认'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, 'save'),
            child: const UiText('保存'),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;
    if (action == 'reset') {
      settings.setAiProfile(role, baseUrl: '', model: '');
    } else {
      final address = baseValue.trim();
      if (address.isNotEmpty) {
        final uri = Uri.tryParse(address);
        if (uri == null ||
            !['http', 'https'].contains(uri.scheme) ||
            uri.host.isEmpty) {
          _toast('请输入完整的 http 或 https API 地址');
          return;
        }
      }
      settings.setAiProfile(role, baseUrl: address, model: modelValue.trim());
    }
    await _persist();
    if (mounted) setState(() {});
  }

  // --- Vault storage actions (migrated intact) ---

  Future<void> _applyDesktopVault() async {
    final path = _vault.text.trim();
    if (path.isEmpty) {
      _toast('请选择一个有效的文件夹');
      return;
    }
    if (storageSelectionChanged(host.settings.vaultPath, path)) {
      await host.library.useVault(path);
      if (host.library.error != null) throw StateError('无法打开目录');
      host.server.fs = host.library.repo.fs;
      host.settings.vaultPath = path;
      await _persist();
      _toast('已将记录库存储位置设置为 $path');
    }
  }

  Future<void> _pickVault() async {
    if (Platform.isAndroid) {
      final picked = await const SafBridge().pick();
      if (picked == null || !mounted) return;
      final settings = host.settings;
      final changed = storageSelectionChanged(
        settings.vaultUri,
        picked.uri,
        hadAccessError: settings.vaultAccessError != null,
      );
      await host.library.useTree(
        SafVaultFs(uri: picked.uri, labelText: picked.label),
      );
      if (host.library.error != null) throw StateError('无法打开目录');
      host.server.fs = host.library.repo.fs;
      settings.vaultUri = picked.uri;
      settings.vaultLabel = picked.label;
      settings.vaultAccessError = null;
      await _persist();
      if (changed) _toast('已将记录库存储位置设置为 ${picked.label}');
    } else {
      final path = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择记录库位置',
      );
      if (path == null) return;
      _vault.text = path;
      await _applyDesktopVault();
    }
  }

  Future<void> _usePrivateVault() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText('改回应用专用目录？'),
        content: const UiText('原文件夹和其中的记录不会删除。之后的记录将写到应用专用目录，卸载时系统会删除该目录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText('确认切换'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final settings = host.settings;
    final path = await AppSettings.androidPrivateVaultPath();
    await host.library.useVault(path);
    if (host.library.error != null) throw StateError('无法打开目录');
    if (settings.vaultUri.isNotEmpty) {
      await const SafBridge().release(settings.vaultUri);
    }
    settings.vaultUri = '';
    settings.vaultLabel = '';
    settings.vaultAccessError = null;
    settings.vaultPath = path;
    host.server.fs = host.library.repo.fs;
    _vault.text = path;
    await _persist();
    _toast('已将记录库存储位置设置为应用专用目录，原文件夹未删除');
  }

  // --- Advanced display actions (migrated intact) ---

  Future<void> _chooseGlass() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final choice = await showRecordingActions<String>(
      context,
      title: zh ? '视觉效果' : 'Visual Effects',
      actions: [
        RecordingAction(
          'full',
          Icons.blur_on,
          zh ? '完整玻璃' : 'Full Glass',
          description: zh
              ? '淡彩冷雾画布、清透悬浮微光与精致层次阴影'
              : 'Luminous pastel-mist canvas, crisp floating sheen & layered depth',
          localizeTitle: true,
        ),
        RecordingAction(
          'light',
          Icons.blur_circular,
          zh ? '轻量玻璃' : 'Light Glass',
          description: zh
              ? '柔白淡彩氛围与高刷流畅度平衡（推荐）'
              : 'Airy pastel-white depth balanced for high-refresh displays',
          localizeTitle: true,
        ),
        RecordingAction(
          'reduced',
          Icons.blur_off,
          zh ? '减少特效' : 'Reduced Effects',
          description: zh
              ? '关闭实时滤镜，保留轻盈淡彩白底与高对比纯净表面'
              : 'Disable live filters while preserving crisp pastel-white surfaces',
          localizeTitle: true,
        ),
      ],
      localizeTitle: true,
    );
    if (choice == null) return;
    final previous = host.settings.glassEffects;
    host.settings.glassEffects = choice;
    try {
      await _persist();
      if (mounted) setState(() {});
    } catch (_) {
      host.settings.glassEffects = previous;
      rethrow;
    }
  }

  Future<void> _wallpaper(String slot, String title) async {
    var pref = host.settings.wallpaper(slot);
    final saved = await showDialog<WallpaperPref>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: UiText(title),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                UiText(pref.enabled ? '已设置壁纸' : '使用默认背景'),
                Slider(
                  value: pref.opacity,
                  min: .08,
                  max: .72,
                  label: '透明度',
                  onChanged: (value) =>
                      setLocal(() => pref = pref.copyWith(opacity: value)),
                ),
                Slider(
                  value: pref.blur,
                  min: 0,
                  max: 16,
                  label: '模糊',
                  onChanged: (value) =>
                      setLocal(() => pref = pref.copyWith(blur: value)),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, const WallpaperPref()),
              child: const UiText('恢复默认'),
            ),
            TextButton(
              onPressed: () async {
                final picked = await FilePicker.platform.pickFiles(
                  type: FileType.image,
                  withData: false,
                );
                final path = picked?.files.single.path;
                if (path == null) return;
                final support = await getApplicationSupportDirectory();
                final folder = Directory(p.join(support.path, 'wallpapers'));
                await folder.create(recursive: true);
                final dest = File(p.join(folder.path, '$slot.jpg'));
                await File(path).copy(dest.path);
                setLocal(() => pref = pref.copyWith(file: dest.path));
              },
              child: const UiText('从相册导入'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, pref),
              child: const UiText('确定'),
            ),
          ],
        ),
      ),
    );
    if (saved == null) return;
    final previous = host.settings.wallpaper(slot);
    if (saved.file.isEmpty) {
      host.settings.wallpapers.remove(slot);
    } else {
      host.settings.wallpapers[slot] = saved;
    }
    try {
      await _persist();
      if (mounted) setState(() {});
    } catch (_) {
      host.settings.wallpapers[slot] = previous;
      rethrow;
    }
  }

  // --- Shared tile builder ---

  Widget _tile(
    IconData icon,
    String title,
    String subtitle,
    VoidCallback onTap, {
    Key? tileKey,
    bool rawSubtitle = false,
  }) => ListTile(
    key: tileKey,
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
    leading: IconBadge(icon),
    title: UiText(title),
    subtitle: rawSubtitle
        ? Text(subtitle, style: Theme.of(context).textTheme.bodySmall)
        : UiText(subtitle, style: Theme.of(context).textTheme.bodySmall),
    trailing: const Icon(Icons.chevron_right_rounded, size: 20),
    onTap: _busy ? null : onTap,
  );

  // --- Section widgets ---

  Widget _guideCard() {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: LiquidCard(
        radius: 16,
        elevation: 0.4,
        child: Theme(
          data: theme.copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: const ValueKey('dev-guide-expansion'),
            initiallyExpanded: false,
            leading: const IconBadge(Icons.menu_book_outlined),
            title: const UiText('开发者配置说明'),
            subtitle: UiText(
              'Google Drive OAuth 与阿里云盘 / 夸克网盘桥接步骤',
              style: theme.textTheme.bodySmall,
            ),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              Divider(height: 1, color: paper.rowDivider),
              const SizedBox(height: 12),
              _guideBlock(
                icon: Icons.cloud_outlined,
                title: 'Google Drive OAuth 配置步骤',
                steps: const [
                  '1. 前往 Google Cloud Console 创建或选择项目，在「API 和服务 → 库」启用 Google Drive API。',
                  '2. 在「OAuth 同意屏幕」选择「外部」并将自己的 Google 账号加入测试用户。',
                  '3. 在「凭据 → 创建凭据 → OAuth 客户端 ID」选择桌面应用（推荐，支持 Windows 一键本地回环授权）或 Web 客户端，获取 Client ID 与 Client Secret。',
                  '4. 在下方填入 Client ID 与 Client Secret 并安全保存，点击「一键授权登录」或粘贴授权码完成授权。',
                  '5. 授权完成后将自动在网盘创建 /PureNote，并把笔记与脑图大纲单向镜像为原生 Google Docs，供 Gemini @Google Drive 直接读取。',
                ],
              ),
              const SizedBox(height: 14),
              _guideBlock(
                icon: Icons.hub_outlined,
                title: 'WebDAV 镜像',
                steps: const [
                  '填写 WebDAV 地址、用户名和密码，即可单向镜像 Markdown 文件。',
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _guideBlock({
    required IconData icon,
    required String title,
    required List<String> steps,
  }) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: paper.subtleFill.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: paper.listDividerSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: UiText(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < steps.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            UiText(
              steps[i],
              style: theme.textTheme.bodySmall?.copyWith(
                color: paper.inkMuted,
                height: 1.55,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _googleDriveOAuthCard() {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    return ListenableBuilder(
      listenable: host.cloudMirror,
      builder: (context, _) {
        final status = host.cloudMirror.googleOAuthStatus;
        final statusLabel = status.signedIn
            ? (status.accountEmail.isNotEmpty
                  ? '${uiLabel(context, '已授权')} · ${status.accountEmail}'
                  : uiLabel(context, '已授权'))
            : uiLabel(
                context,
                '未授权',
              );
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconBadge(
                    status.signedIn
                        ? Icons.verified_user_outlined
                        : Icons.vpn_key_outlined,
                    color: status.signedIn ? paper.jade : null,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const UiText('Google Drive OAuth 凭证'),
                        const SizedBox(height: 3),
                        Text(
                          statusLabel,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: status.signedIn ? paper.jade : paper.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              TextField(
                key: const ValueKey('dev-gdrive-client-id'),
                controller: _gdriveClientId,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: uiLabel(context, 'Google OAuth Client ID'),
                  hintText: 'xxxxxxxx.apps.googleusercontent.com',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('dev-gdrive-client-secret'),
                controller: _gdriveClientSecret,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: uiLabel(context, 'Google OAuth Client Secret'),
                  hintText: uiLabel(
                    context,
                    status.hasClientSecret ? '留空保留已有 Secret' : '可选，仅保存在本机安全目录',
                  ),
                ),
              ),
              const SizedBox(height: 8),
              UiText(
                'Client Secret 与 OAuth Token 仅加密保存在本机应用私有目录，绝不写入笔记库、备份或日志。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: paper.inkMuted,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(
                    key: const ValueKey('dev-gdrive-save-btn'),
                    onPressed: _busy ? null : () => _run(_saveGoogleCredentials),
                    child: const UiText('保存凭证'),
                  ),
                  FilledButton.tonalIcon(
                    key: const ValueKey('dev-gdrive-signin-btn'),
                    onPressed: _busy
                        ? null
                        : () => _run(_startGoogleLoopbackSignIn),
                    icon: const Icon(Icons.login_rounded, size: 17),
                    label: const UiText('一键授权登录'),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('dev-gdrive-paste-code-btn'),
                    onPressed: _busy
                        ? null
                        : () => _run(_pasteGoogleAuthCodeDialog),
                    icon: const Icon(Icons.key_rounded, size: 17),
                    label: const UiText('粘贴授权码'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _run(_testCloudMirrorConnection),
                    icon: const Icon(Icons.network_check_rounded, size: 17),
                    label: const UiText('连接测试'),
                  ),
                  if (status.signedIn)
                    TextButton(
                      onPressed: _busy ? null : () => _run(_signOutGoogleDrive),
                      child: const UiText('退出授权'),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _domesticDriveAndWebdavCard() {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IconBadge(Icons.dns_outlined),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const UiText('阿里 / 夸克目标目录与 WebDAV 端点'),
                    const SizedBox(height: 3),
                    UiText(
                      '配置单向镜像写入的目标根目录，或填写兼容 WebDAV 网关凭据',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('dev-aliyun-root'),
            controller: _aliyunRoot,
            decoration: InputDecoration(
              labelText: uiLabel(context, '阿里云盘目标根目录'),
              hintText: '/aliyun/PureNote',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('dev-quark-root'),
            controller: _quarkRoot,
            decoration: InputDecoration(
              labelText: uiLabel(context, '夸克网盘目标根目录'),
              hintText: '/quark/PureNote',
            ),
          ),
          const SizedBox(height: 12),
          Divider(height: 1, color: paper.rowDivider),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('dev-webdav-url'),
            controller: _webdavUrl,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: uiLabel(context, 'WebDAV 端点地址（可选）'),
              hintText: 'http://127.0.0.1:5244/dav',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('dev-webdav-user'),
            controller: _webdavUser,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: uiLabel(context, 'WebDAV 用户名'),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('dev-webdav-pass'),
            controller: _webdavPassword,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: uiLabel(context, 'WebDAV 密码'),
              hintText: uiLabel(
                context,
                _hasWebdavPassword ? '留空保留已有密码' : '仅保存在本机安全目录',
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(
                key: const ValueKey('dev-webdav-save-btn'),
                onPressed: _busy
                    ? null
                    : () => _run(_saveDriveAndWebdavConfig),
                child: const UiText('保存网盘配置'),
              ),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _run(_testCloudMirrorConnection),
                icon: const Icon(Icons.network_check_rounded, size: 17),
                label: const UiText('连接测试'),
              ),
              if (_hasWebdavPassword)
                TextButton(
                  onPressed: _busy ? null : () => _run(_clearWebdavPassword),
                  child: const UiText('清除密码'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _aiLowLevelCard() {
    final settings = host.settings;
    final theme = Theme.of(context);
    return Column(
      children: [
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          title: const UiText('启用 AI'),
          subtitle: const UiText('按需提问，不会自动上传记录库'),
          value: settings.aiEnabled,
          onChanged: _busy
              ? null
              : (value) => _run(() async {
                  settings.aiEnabled = value;
                  await _persist();
                  if (mounted) setState(() {});
                }),
        ),
        const SizedBox(height: 4),
        SwitchListTile(
          key: const ValueKey('dev-ai-agent-tools-switch'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          title: const UiText('允许 AI 助手执行操作'),
          subtitle: const UiText('启用书本与笔记读写等 Agent 工具调用'),
          value: settings.aiAgentTools,
          onChanged: _busy
              ? null
              : (value) => _run(() async {
                  settings.aiAgentTools = value;
                  await _persist();
                  if (mounted) setState(() {});
                }),
        ),
        const SizedBox(height: 4),
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          title: const UiText('保留对话'),
          subtitle: const UiText('将对话保存在当前 Note库'),
          value: settings.retainChats,
          onChanged: _busy
              ? null
              : (value) => _run(() async {
                  settings.retainChats = value;
                  await _persist();
                  if (mounted) setState(() {});
                }),
        ),
        const SizedBox(height: 4),
        _tile(
          Icons.edit_note_rounded,
          '回答风格与提示词',
          '普通对话与自定义写作偏好',
          () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => AiWritingSettingsPage(host: host),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const ValueKey('dev-ai-base-url'),
                controller: _base,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: uiLabel(context, 'API 地址'),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: const {'deepseek-flash', 'deepseek-v4-pro'}
                        .contains(settings.aiModel)
                    ? settings.aiModel
                    : 'deepseek-flash',
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: uiLabel(context, '模型'),
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'deepseek-flash',
                    child: UiText('deepseek-flash'),
                  ),
                  DropdownMenuItem(
                    value: 'deepseek-v4-pro',
                    child: UiText('deepseek-v4-pro'),
                  ),
                ],
                onChanged: _busy
                    ? null
                    : (value) {
                        if (value != null) {
                          _run(() async {
                            settings.aiModel = value;
                            await _persist();
                            if (mounted) setState(() {});
                          });
                        }
                      },
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: _busy ? null : () => _run(_saveAiBase),
                  child: const UiText('保存连接设置'),
                ),
              ),
              const Divider(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const UiText('分用途模型'),
                subtitle: UiText(
                  _profileSummary(),
                  style: theme.textTheme.bodySmall,
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _busy ? null : () => _run(_editAiProfiles),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _projectSettings() {
    final theme = Theme.of(context);
    if (!_projectsLoaded) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: UiText('正在读取项目…', style: theme.textTheme.bodySmall),
      );
    }
    if (_projects.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: UiText(
          '还没有 AI 项目。在 AI 助手中新建项目。',
          style: theme.textTheme.bodySmall,
        ),
      );
    }
    return Column(
      children: [
        for (final project in _projects)
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            title: project.builtin
                ? UiText(project.title)
                : Text(project.title),
            subtitle: UiText(
              project.builtin
                  ? 'Built-in · Learning Analysis. Hidden when disabled; data is retained'
                  : 'Textbook folders: ${project.folders.length}',
              style: theme.textTheme.bodySmall,
            ),
            value: project.enabled,
            onChanged: _busy
                ? null
                : (value) => _run(() async {
                    await host.projects.setProjectEnabled(project.id, value);
                    await _loadProjects();
                  }),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: UiText(
              '关闭显示不会删除项目的对话、教材链接或学情分析；重新开启即可恢复。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _storageCard() {
    final settings = host.settings;
    final external = Platform.isAndroid && settings.vaultUri.isNotEmpty;
    final accessible =
        settings.vaultAccessError == null && host.library.error == null;
    final path = external ? settings.vaultLabel : host.library.repo.fs.label;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IconBadge(Icons.folder_open_rounded),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    UiText(
                      accessible
                          ? external
                                ? '外部文件夹 · 已连接'
                                : Platform.isAndroid
                                ? '应用专用目录'
                                : '本地记录库 · 已连接'
                          : '目录需要重新授权',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    SelectableText(
                      path.isEmpty ? uiLabel(context, '尚未选择目录') : path,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            settings.vaultAccessError ??
                uiLabel(
                  context,
                  external
                      ? 'Markdown 和附件存于此文件夹，卸载应用不会删除。'
                      : Platform.isAndroid
                      ? '卸载会删除此目录。建议选择 Documents/Recording 长期保存。'
                      : 'Markdown 和附件保存在此处，更换目录不会搬移或删除原文件。',
                ),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: accessible && (!Platform.isAndroid || external)
                  ? scheme.onSurfaceVariant
                  : scheme.error,
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _run(_pickVault),
            icon: const Icon(Icons.folder_outlined, size: 18),
            label: UiText(
              external ? '更换或重新授权文件夹' : '选择存储文件夹',
              overflow: TextOverflow.ellipsis,
            ),
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: 8),
            title: const UiText('目录说明与高级选项', style: TextStyle(fontSize: 13)),
            children: [
              UiText(
                Platform.isAndroid
                    ? '选择器打开后，请进入 Documents/Recording，再确认使用此文件夹。更换位置不会自动迁移；迁移请先导出备份，再到新目录恢复。重装后重新授权原文件夹即可读取原记录。'
                    : '可以使用其他软件直接编辑 Markdown。选择新目录不会自动迁移记录；迁移请使用备份与恢复。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (!Platform.isAndroid) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _vault,
                  decoration: InputDecoration(
                    labelText: uiLabel(context, '本地路径'),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _busy ? null : () => _run(_applyDesktopVault),
                    child: const UiText('应用此路径'),
                  ),
                ),
              ],
              if (external)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _busy ? null : () => _run(_usePrivateVault),
                    child: const UiText('改回应用专用目录'),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _tokenDiagnosticsCard() {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return ListenableBuilder(
      listenable: Listenable.merge([host.localLlmRuntime, host.cloudMirror]),
      builder: (context, _) {
        final loadedLocal = LlmModelRegistry.byId(
          host.localLlmRuntime.loadedModelId,
        );
        final usageText = !_usageLoaded
            ? uiLabel(context, '正在统计 Token 用量…')
            : _usageTotal.isEmpty
            ? uiLabel(context, '暂无已记录的 Token 账本数据')
            : zh
            ? '累计 ${_usageTotal.total} tokens（输入 ${_usageTotal.input} / 输出 ${_usageTotal.output} / 缓存命中 ${_usageTotal.cached}）· $_usageLedgerFiles 份账本'
            : 'Total ${_usageTotal.total} tokens (in ${_usageTotal.input} / out ${_usageTotal.output} / cached ${_usageTotal.cached}) · $_usageLedgerFiles ledgers';
        final costText = _usageTotal.isEmpty ||
                _usageTotal.reported == 0 ||
                _usageTotal.unpriced >= _usageTotal.reported
            ? ''
            : '≈¥${_usageTotal.minCny.toStringAsFixed(4)}–${_usageTotal.maxCny.toStringAsFixed(4)}';
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const IconBadge(Icons.analytics_outlined),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const UiText('Token 用量与运行诊断'),
                        const SizedBox(height: 3),
                        Text(
                          usageText,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: paper.inkMuted,
                          ),
                        ),
                        if (costText.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            zh
                                ? '估算参考费用：$costText（以服务商账单为准）'
                                : 'Estimated cost: $costText (provider bill authoritative)',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: paper.inkSubtle,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: uiLabel(context, '刷新统计'),
                    onPressed: _busy ? null : _loadUsageDiagnostics,
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  PaperStatusBadge(
                    label: loadedLocal != null
                        ? (zh
                              ? '本地运存：${loadedLocal.displayName}'
                              : 'Local RAM: ${loadedLocal.displayName}')
                        : (zh ? '本地运存：未加载' : 'Local RAM: Idle'),
                    localize: false,
                    icon: Icons.memory_rounded,
                  ),
                  PaperStatusBadge(
                    label: zh
                        ? '待镜像队列：${host.cloudMirror.pendingCount} 项'
                        : 'Mirror queue: ${host.cloudMirror.pendingCount}',
                    localize: false,
                    icon: Icons.cloud_queue_rounded,
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final reduced = host.settings.effectiveGlassEffects == 'reduced';
    final focus = widget.initialFocusSection;

    return PopScope(
      canPop: !_busy,
      child: LiquidAmbientCanvas(
        slot: 'records',
        reduced: reduced,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            flexibleSpace: const DesktopTitleBarDragRegion(),
            title: const UiText('开发者选项与说明'),
            actions: const [
              DesktopWindowControls(inAppBar: true),
            ],
          ),
          body: AbsorbPointer(
            absorbing: _busy,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  key: const ValueKey('developer-settings-list'),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 40),
                  children: [
                    // 1. Top collapsible configuration guide
                    _guideCard(),

                    // 2. Google Drive OAuth credentials
                    SettingsSection(
                      title: 'Google Drive OAuth',
                      children: [
                        if (focus == DeveloperSectionFocus.googleDrive)
                          _googleDriveOAuthCard()
                        else
                          Theme(
                            data: Theme.of(
                              context,
                            ).copyWith(dividerColor: Colors.transparent),
                            child: ExpansionTile(
                              key: const ValueKey('dev-gdrive-section'),
                              initiallyExpanded:
                                  host.settings.cloudMirrorProvider ==
                                  'google_drive',
                              title: const UiText('Google Drive OAuth 凭证与授权'),
                              subtitle: UiText(
                                '配置 Client ID / Secret、一键授权登录与连接测试',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              children: [_googleDriveOAuthCard()],
                            ),
                          ),
                      ],
                    ),

                    SettingsSection(
                      title: 'WebDAV 镜像',
                      children: [_domesticDriveAndWebdavCard()],
                    ),

                    // 5. Local models
                    SettingsSection(
                      title: '本地模型',
                      children: [
                        ListenableBuilder(
                          listenable: host.localModels,
                          builder: (context, _) {
                            final readyCount =
                                host.localModels.downloadedModelIds.length;
                            final summary = readyCount == 0
                                ? '按需下载 Qwen3-0.6B / Qwen3-4B，未下载不占空间'
                                : '已下载 $readyCount 个本地 Qwen 模型，支持离线对话与写作辅助';
                            return _tile(
                              Icons.memory_rounded,
                              '本地离线模型（Qwen）',
                              summary,
                              () => Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      LocalLlmModelsPage(host: host),
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),

                    // 6. AI low-level parameters & projects
                    SettingsSection(
                      title: 'AI 底层参数',
                      children: [_aiLowLevelCard()],
                    ),
                    SettingsSection(
                      title: 'AI 项目',
                      children: [_projectSettings()],
                    ),

                    // 7. Vault storage path & import/export
                    SettingsSection(
                      title: '存储目录',
                      children: [
                        _storageCard(),
                        const SizedBox(height: 6),
                        _tile(
                          Icons.file_download_outlined,
                          '导入文件',
                          'Markdown、TXT、Word、图片与 PDF',
                          () => _run(() => transfer.importFiles(context)),
                        ),
                        const SizedBox(height: 4),
                        _tile(
                          Icons.ios_share_rounded,
                          '导出内容',
                          '选择Book或整个记录库；单篇 Word 在编辑页导出',
                          () => _run(() => transfer.export(context)),
                        ),
                      ],
                    ),

                    // 8. Advanced display parameters
                    SettingsSection(
                      title: '高级显示参数',
                      children: [
                        _tile(
                          Icons.blur_on_rounded,
                          '视觉效果',
                          host.settings.lowMemoryDevice
                              ? '设备内存较低，已减少特效'
                              : switch (host.settings.glassEffects) {
                                  'full' => '完整玻璃',
                                  'reduced' => '减少特效',
                                  _ => '轻量玻璃',
                                },
                          () => _run(_chooseGlass),
                        ),
                        const SizedBox(height: 4),
                        _tile(
                          Icons.wallpaper_outlined,
                          '记录主页壁纸',
                          host.settings.wallpaper('records').enabled
                              ? '已设置壁纸'
                              : '使用默认背景',
                          () => _run(() => _wallpaper('records', '记录主页壁纸')),
                        ),
                        const SizedBox(height: 4),
                        _tile(
                          Icons.wallpaper_outlined,
                          'AI 助手壁纸',
                          host.settings.wallpaper('assistant').enabled
                              ? '已设置壁纸'
                              : '使用默认背景',
                          () => _run(() => _wallpaper('assistant', 'AI 助手壁纸')),
                        ),
                        const SizedBox(height: 4),
                        const DisplayInfoTile(),
                      ],
                    ),

                    // 9. Diagnostics, token usage & version info
                    SettingsSection(
                      title: '诊断与关于',
                      children: [
                        _tokenDiagnosticsCard(),
                        const SizedBox(height: 6),
                        _tile(
                          Icons.system_update_alt_rounded,
                          '检查更新',
                          '当前版本 ${RecordingStyle.version}（${RecordingStyle.build}）· 检查 GitHub 新版本并查看改动',
                          () async {
                            final zh = Localizations.localeOf(context).languageCode == 'zh';
                            final messenger = ScaffoldMessenger.of(context);
                            try {
                              host.settings.lastUpdateCheckMs =
                                  DateTime.now().millisecondsSinceEpoch;
                              await host.settings.save();
                              final info = await AppUpdateService().checkLatest();
                              if (!mounted) return;
                              if (info == null) {
                                messenger.showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      zh
                                          ? '当前已是最新版本（${RecordingStyle.version}）'
                                          : 'You are on the latest version (${RecordingStyle.version})',
                                    ),
                                  ),
                                );
                                return;
                              }
                              await showAppUpdateDialog(
                                this.context,
                                info: info,
                                settings: host.settings,
                                onSettingsChanged: host.onSettingsChanged,
                              );
                            } catch (_) {
                              if (!mounted) return;
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text(
                                    zh
                                        ? '暂时无法连接 GitHub 检查更新，请稍后重试'
                                        : 'Unable to check GitHub releases right now.',
                                  ),
                                ),
                              );
                            }
                          },
                        ),
                        SwitchListTile.adaptive(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 2,
                          ),
                          secondary: const Icon(Icons.notifications_none_rounded, size: 20),
                          title: const UiText('启动时自动检查更新'),
                          subtitle: const UiText('每天最多静默查询一次 GitHub 正式版本，不自动下载'),
                          value: host.settings.autoCheckUpdates,
                          onChanged: (val) async {
                            host.settings.autoCheckUpdates = val;
                            await host.settings.save();
                            await host.onSettingsChanged();
                            if (mounted) setState(() {});
                          },
                        ),
                        _tile(
                          Icons.info_outline_rounded,
                          '关于应用',
                          '版本 ${RecordingStyle.version}（${RecordingStyle.build}）',
                          () => showAboutDialog(
                            context: context,
                            applicationName: 'PureNote',
                            applicationVersion:
                                '${RecordingStyle.version}+${RecordingStyle.build}',
                            children: const [
                              UiText(
                                '一个本地优先的纯净个人记录应用。\n\n支持 Markdown、基础 Word 编辑与导出、手作思维导图，以及云端 DeepSeek 与本地离线 Qwen 模型对话。复杂 Word 内容只读保护。',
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
          ),
        ),
      ),
    );
  }
}
