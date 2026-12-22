import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../release_info.dart';
import '../settings/app_settings.dart';
import '../theme/app_theme.dart';

/// Public repository serving official PureNote releases.
const String kPureNotePublicRepo = '3308693396adc-lang/PureNote';

/// Default minimum interval between silent automatic release checks (24h).
const Duration kAutoUpdateCheckInterval = Duration(hours: 24);

typedef UpdateHttpFetcher = Future<({int statusCode, String body})> Function(
  Uri uri,
);

/// Parsed metadata for a published GitHub Release.
class AppUpdateInfo {
  const AppUpdateInfo({
    required this.version,
    required this.tagName,
    required this.title,
    required this.notes,
    required this.releaseUrl,
    this.downloadUrl,
  });

  final String version;
  final String tagName;
  final String title;
  final String notes;
  final String releaseUrl;
  final String? downloadUrl;

  String get preferredOpenUrl =>
      (downloadUrl != null && downloadUrl!.trim().isNotEmpty)
          ? downloadUrl!
          : releaseUrl;
}

/// Parses `v1.0.1` / `1.0.1+212` into `[major, minor, patch]`, or `null`.
List<int>? parseSemverTuple(String raw) {
  final clean = raw.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first.split('-').first;
  final parts = clean.split('.');
  if (parts.length < 2 || parts.length > 4) return null;
  final nums = <int>[];
  for (final part in parts) {
    final parsed = int.tryParse(part.trim());
    if (parsed == null || parsed < 0) return null;
    nums.add(parsed);
  }
  while (nums.length < 3) {
    nums.add(0);
  }
  return nums.take(3).toList();
}

/// Returns `true` when [remoteTag] is strictly newer than [localVersion].
bool isNewerReleaseVersion(String remoteTag, String localVersion) {
  final remote = parseSemverTuple(remoteTag);
  final local = parseSemverTuple(localVersion);
  if (remote == null || local == null) return false;
  for (var i = 0; i < 3; i++) {
    if (remote[i] != local[i]) return remote[i] > local[i];
  }
  return false;
}

/// Lightweight, privacy-clean checker against public GitHub Releases API.
/// Sends zero credentials or user identifiers and never installs automatically.
class AppUpdateService {
  AppUpdateService({
    UpdateHttpFetcher? fetcher,
    this.repo = kPureNotePublicRepo,
    this.currentVersion = releaseVersion,
    this.isAndroid,
  }) : _fetcher = fetcher ?? _defaultFetch;

  final UpdateHttpFetcher _fetcher;
  final String repo;
  final String currentVersion;
  final bool? isAndroid;

  static Future<({int statusCode, String body})> _defaultFetch(Uri uri) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 8));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, 'PureNote/$releaseVersion');
      final res = await req.close().timeout(const Duration(seconds: 10));
      final body = await utf8.decoder
          .bind(res)
          .join()
          .timeout(const Duration(seconds: 10));
      return (statusCode: res.statusCode, body: body);
    } finally {
      client.close(force: true);
    }
  }

  /// Queries `releases/latest` and returns an [AppUpdateInfo] when newer.
  Future<AppUpdateInfo?> checkLatest() async {
    final uri = Uri.parse('https://api.github.com/repos/$repo/releases/latest');
    final resp = await _fetcher(uri);
    if (resp.statusCode != 200) {
      throw HttpException('HTTP ${resp.statusCode}', uri: uri);
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map) return null;
    if (decoded['draft'] == true || decoded['prerelease'] == true) {
      return null;
    }
    final tag = '${decoded['tag_name'] ?? ''}'.trim();
    if (!isNewerReleaseVersion(tag, currentVersion)) return null;
    final cleanVersion = tag.replaceFirst(RegExp(r'^[vV]'), '').trim();
    final releaseUrl = '${decoded['html_url'] ?? ''}'.trim().isNotEmpty
        ? '${decoded['html_url']}'.trim()
        : 'https://github.com/$repo/releases/tag/$tag';
    final title = '${decoded['name'] ?? ''}'.trim().isNotEmpty
        ? '${decoded['name']}'.trim()
        : 'PureNote $cleanVersion';
    final notes = '${decoded['body'] ?? ''}'.trim();

    String? downloadUrl;
    final wantAndroid = isAndroid ?? Platform.isAndroid;
    final assets = decoded['assets'];
    if (assets is List) {
      for (final raw in assets) {
        if (raw is! Map) continue;
        final name = '${raw['name'] ?? ''}'.toLowerCase();
        final url = '${raw['browser_download_url'] ?? ''}'.trim();
        if (url.isEmpty) continue;
        if (wantAndroid && name.endsWith('.apk')) {
          downloadUrl = url;
          break;
        }
        if (!wantAndroid && name.endsWith('.exe')) {
          downloadUrl = url;
          break;
        }
      }
    }

    return AppUpdateInfo(
      version: cleanVersion,
      tagName: tag,
      title: title,
      notes: notes,
      releaseUrl: releaseUrl,
      downloadUrl: downloadUrl,
    );
  }

  /// Whether a silent automatic check should run now.
  static bool shouldAutoCheck(
    AppSettings settings, {
    DateTime? now,
  }) {
    if (!settings.autoCheckUpdates) return false;
    final ts = settings.lastUpdateCheckMs;
    if (ts <= 0) return true;
    final current = (now ?? DateTime.now()).millisecondsSinceEpoch;
    return current - ts >= kAutoUpdateCheckInterval.inMilliseconds;
  }
}

/// Shows a calm, informative upgrade prompt displaying the old -> new version
/// and release notes (what changed), leaving download/install to user action.
Future<void> showAppUpdateDialog(
  BuildContext context, {
  required AppUpdateInfo info,
  required AppSettings settings,
  required Future<void> Function() onSettingsChanged,
  String currentVersion = releaseVersion,
}) async {
  final chinese = Localizations.localeOf(context).languageCode == 'zh';
  final action = await showDialog<String>(
    context: context,
    builder: (dialogCtx) {
      final paper = PaperPalette.of(dialogCtx);
      final scheme = Theme.of(dialogCtx).colorScheme;
      final notes = info.notes.isNotEmpty
          ? info.notes
          : (chinese ? '查看发布页面了解完整更新内容。' : 'Visit the release page for details.');
      return AlertDialog(
        key: const ValueKey('app-update-dialog'),
        title: Row(
          children: [
            Icon(Icons.system_update_alt_rounded, color: scheme.primary, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                chinese
                    ? '发现新版本 ${info.version}'
                    : 'Update available: ${info.version}',
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440, maxHeight: 340),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  chinese
                      ? '当前旧版安装包 $currentVersion → 新版 ${info.version}（支持直接覆盖更新，原有笔记与批注会完整保留）'
                      : 'Current $currentVersion → New ${info.version} (in-place upgrade keeps your notes and annotations)',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: paper.inkMuted,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  chinese ? '本次改动' : 'What changed',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: paper.ink,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    color: paper.subtleFill,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: paper.listDividerSoft),
                  ),
                  child: SelectableText(
                    notes,
                    key: const ValueKey('app-update-notes-text'),
                    style: TextStyle(
                      fontSize: 12.6,
                      height: 1.5,
                      color: paper.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, 'skip'),
            child: Text(chinese ? '跳过此版本' : 'Skip'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, 'later'),
            child: Text(chinese ? '稍后再说' : 'Later'),
          ),
          FilledButton(
            key: const ValueKey('app-update-download-btn'),
            onPressed: () => Navigator.pop(dialogCtx, 'download'),
            child: Text(chinese ? '下载更新' : 'Download'),
          ),
        ],
      );
    },
  );
  if (action == 'skip') {
    settings.skippedUpdateVersion = info.version;
    await settings.save();
    await onSettingsChanged();
  } else if (action == 'download') {
    final uri = Uri.tryParse(info.releaseUrl);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }
}
