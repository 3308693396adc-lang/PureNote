import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../vault/directory_vault_fs.dart';
import 'home_motto_pref.dart';
import 'wallpaper_pref.dart';

/// Per-purpose model configuration. Missing fields fall back to the shared
/// AI settings, so existing users keep working without any migration.
class AiModelProfile {
  const AiModelProfile({
    required this.role,
    required this.baseUrl,
    required this.model,
    required this.inherited,
  });

  final String role;
  final String baseUrl;
  final String model;

  /// True when this role only uses the shared configuration.
  final bool inherited;

  bool get usable => model.trim().isNotEmpty && baseUrl.trim().isNotEmpty;
}

const aiModelRoles = {
  'chat': '对话',
  'textbook': '教材提取',
  'vision': '视觉与扫描',
  'analytics': '学情分析',
};

class AppSettings {
  AppSettings({
    this.vaultPath = '',
    this.vaultUri = '',
    this.vaultLabel = '',
    this.theme = 'system',
    this.language = 'system',
    this.glassEffects = 'light',
    this.aiEnabled = true,
    this.aiBaseUrl = 'https://api.deepseek.com',
    this.aiModel = 'deepseek-flash',
    this.retainChats = true,
    this.aiStyle = 'balanced',
    this.aiCustomPrompt = '',
    this.aiAgentTools = true,
    this.activeChatModelId = 'deepseek_cloud',
    this.activeKbModelId = 'deepseek_cloud',
    this.fontScale = 1,
    this.calendarDateScale = 1,
    this.calendarAgendaScale = 1,
    this.calendarFraction = .53,
    this.accent = 'obsidian',
    this.accentHex = '',
    List<String>? recentAccents,
    this.paperThemeVersion = 4,
    this.homeMotto = const HomeMottoPref(),
    this.cloudMirrorProvider = 'off',
    this.cloudMirrorAutoOnExit = true,
    this.cloudMirrorAliyunRoot = '/aliyun/PureNote',
    this.cloudMirrorQuarkRoot = '/quark/PureNote',
    this.cloudMirrorWebdavUrl = '',
    this.cloudMirrorWebdavUsername = '',
    this.googleDriveClientId = '',
    this.pureNoteSyncMode = 'purecloud',
    this.pureCloudRealtimeSync = true,
    this.pureCloudSyncRoot = '/gdrive/Pure Series/PureNote',
    this.booksViewMode = 'grid',
    this.librarySortMode = 'manual',
    this.autoCheckUpdates = true,
    this.skippedUpdateVersion = '',
    this.lastUpdateCheckMs = 0,
    Map<String, WallpaperPref>? wallpapers,
    Map<String, Map<String, String>>? aiProfiles,
  }) : aiProfiles = aiProfiles ?? {},
       wallpapers = wallpapers ?? {},
       recentAccents = recentAccents ?? <String>[];

  static const Set<String> validCloudMirrorProviders = {
    'off',
    'google_drive',
    'aliyun',
    'quark',
  };
  static const Set<String> validPureNoteSyncModes = {
    'purecloud',
    'quark',
    'aliyun',
    'google_drive',
    'webdav',
  };
  static const Set<String> validBooksViewModes = {'list', 'grid'};
  static const Set<String> validLibrarySortModes = {'manual', 'name'};

  String vaultPath;
  String vaultUri;
  String vaultLabel;
  String theme;
  String language;
  String glassEffects;

  /// Runtime device capability, never persisted to the user's settings.
  bool lowMemoryDevice = false;
  String get effectiveGlassEffects =>
      lowMemoryDevice ? 'reduced' : glassEffects;
  bool aiEnabled;
  String aiBaseUrl;
  String aiModel;
  bool retainChats;
  String aiStyle;
  String aiCustomPrompt;

  /// AI assistant may call tools (calendar, notes, focus, phone).
  /// Missing in older settings files: defaults to enabled.
  bool aiAgentTools;

  /// Active LLM model identifier for AI Assistant (`deepseek_cloud` or local
  /// Qwen model id). Missing in older settings files: defaults to cloud.
  String activeChatModelId;

  /// Active LLM model identifier for Knowledge Base extraction & study tools.
  /// Missing in older settings files: defaults to cloud.
  String activeKbModelId;
  double fontScale, calendarDateScale, calendarAgendaScale, calendarFraction;
  String accent;
  String accentHex;
  List<String> recentAccents;
  int paperThemeVersion;
  HomeMottoPref homeMotto;
  String cloudMirrorProvider;
  bool cloudMirrorAutoOnExit;
  String cloudMirrorAliyunRoot;
  String cloudMirrorQuarkRoot;
  String cloudMirrorWebdavUrl;
  String cloudMirrorWebdavUsername;
  String googleDriveClientId;
  String pureNoteSyncMode;
  bool pureCloudRealtimeSync;
  String pureCloudSyncRoot;
  String booksViewMode;
  String librarySortMode;
  bool autoCheckUpdates;
  String skippedUpdateVersion;
  int lastUpdateCheckMs;
  Map<String, WallpaperPref> wallpapers;

  WallpaperPref wallpaper(String slot) =>
      wallpapers[slot] ?? const WallpaperPref();

  /// `role -> {baseUrl, model}`. Empty values mean “use the shared settings”.
  Map<String, Map<String, String>> aiProfiles;
  Map<String, dynamic> _original = {};

  AiModelProfile aiProfile(String role) {
    final raw = aiProfiles[role];
    final base = (raw?['baseUrl'] ?? '').trim();
    final model = (raw?['model'] ?? '').trim();
    final inherited = base.isEmpty && model.isEmpty;
    return AiModelProfile(
      role: role,
      baseUrl: base.isEmpty ? aiBaseUrl : base,
      model: model.isEmpty ? aiModel : model,
      inherited: inherited,
    );
  }

  void setAiProfile(
    String role, {
    required String baseUrl,
    required String model,
  }) {
    final base = baseUrl.trim();
    final name = model.trim();
    if (base.isEmpty && name.isEmpty) {
      aiProfiles.remove(role);
    } else {
      aiProfiles[role] = {
        if (base.isNotEmpty) 'baseUrl': base,
        if (name.isNotEmpty) 'model': name,
      };
    }
  }

  /// Runtime only. Not written to app.json.
  String? vaultAccessError;

  static Future<File> file() async {
    final sandboxDir = Platform.environment['PURENOTE_SANDBOX_DIR']?.trim() ?? '';
    if (sandboxDir.isNotEmpty) {
      return File(p.join(sandboxDir, 'config', 'app.json'));
    }
    // Non-release UI/profile tests can use an isolated configuration even
    // when the user's installed app is running. Release builds ignore it.
    const testDirectory = String.fromEnvironment('RECORDING_TEST_SETTINGS_DIR');
    if (!kReleaseMode && testDirectory.isNotEmpty) {
      return File(p.join(testDirectory, 'app.json'));
    }
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'app.json'));
  }

  static Future<AppSettings> load() async {
    return loadFromFile(await file());
  }

  static Future<AppSettings> loadFromFile(File target) async {
    try {
      await DirectoryVaultFs(target.parent).recoverFile(
        target.uri.pathSegments.last,
      );
    } catch (_) {
      // Do not fail startup if orphan recovery hits transient I/O errors.
    }
    if (!await target.exists()) {
      final settings = AppSettings(vaultPath: defaultVaultPath());
      try {
        await target.parent.create(recursive: true);
        await DirectoryVaultFs(target.parent).writeStringAtomic(
          target.uri.pathSegments.last,
          jsonEncode(settings.toJson()),
        );
      } catch (_) {}
      return settings;
    }
    try {
      final raw = await target.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return AppSettings.fromJson(decoded);
      }
      if (decoded is Map) {
        return AppSettings.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // Preserve corrupted app.json intact for diagnosis instead of crashing
      // on every cold start; fall back to safe defaults in memory.
      try {
        final backup = File('${target.path}.corrupt');
        if (!await backup.exists()) {
          await target.copy(backup.path);
        }
      } catch (_) {}
    }
    return AppSettings(vaultPath: defaultVaultPath());
  }

  static String _stringValue(Object? value, String fallback) =>
      value is String ? value : fallback;

  static bool _boolValue(Object? value, bool fallback) =>
      value is bool ? value : fallback;

  static double _number(
    Object? value,
    double fallback,
    double low,
    double high,
  ) => value is num && value.isFinite
      ? value.toDouble().clamp(low, high)
      : fallback;
  static String _migratedAccent(Map<String, dynamic> json) {
    final raw = json['accent'];
    final hex = json['accentHex'] is String ? json['accentHex'] as String : '';
    final version = json['paperThemeVersion'] is int
        ? json['paperThemeVersion'] as int
        : 0;
    if (raw is! String || raw.trim().isEmpty) return 'obsidian';
    final normalized = raw.trim().toLowerCase();
    // Smoothly upgrade legacy Warm Paper ('amber'/'orange') and v2 default
    // ('blue') to monochrome 'obsidian', while preserving explicit custom hex
    // and v3+/v4 user choices (including the new 'amber' Coral Amber preset).
    if (version < 3 &&
        hex.trim().isEmpty &&
        const {'amber', 'orange', 'blue', 'red', 'green', 'violet'}
            .contains(normalized)) {
      return 'obsidian';
    }
    if (normalized == 'mono') return 'obsidian';
    return normalized;
  }

  static String _modelId(Object? value) {
    if (value is String && value.trim().isNotEmpty) return value.trim();
    return 'deepseek_cloud';
  }

  static String _enumValue(
    Object? value,
    Set<String> allowed,
    String fallback,
  ) {
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      if (allowed.contains(normalized)) return normalized;
    }
    return fallback;
  }

  static String _nonEmptyString(Object? value, String fallback) {
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
    return fallback;
  }

  static String _trimmedString(Object? value) =>
      value is String ? value.trim() : '';

  static String _migratedPureCloudRoot(Object? value) {
    final raw = _nonEmptyString(value, '/gdrive/Pure Series/PureNote');
    final segs = raw
        .replaceAll('\\', '/')
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList();
    if (segs.isEmpty) return '/gdrive/Pure Series/PureNote';
    for (var i = 0; i < segs.length; i++) {
      if (segs[i] == 'PureSeries') {
        segs[i] = 'Pure Series';
      }
    }
    return '/${segs.join('/')}';
  }

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
    vaultPath: _stringValue(json['vaultPath'], defaultVaultPath()),
    vaultUri: _stringValue(json['vaultUri'], ''),
    vaultLabel: _stringValue(json['vaultLabel'], ''),
    theme: _stringValue(json['theme'], 'system'),
    language: _stringValue(json['language'], 'system'),
    glassEffects: _stringValue(json['glassEffects'], 'light'),
    aiEnabled: _boolValue(json['aiEnabled'], true),
    aiBaseUrl: _stringValue(json['aiBaseUrl'], 'https://api.deepseek.com'),
    aiModel: _stringValue(json['aiModel'], 'deepseek-flash'),
    retainChats: _boolValue(json['retainChats'], true),
    aiStyle: _stringValue(json['aiStyle'], 'balanced'),
    aiCustomPrompt: _stringValue(json['aiCustomPrompt'], ''),
    aiAgentTools: _boolValue(json['aiAgentTools'], true),
    activeChatModelId: _modelId(json['activeChatModelId']),
    activeKbModelId: _modelId(json['activeKbModelId']),
    fontScale: _number(json['fontScale'], 1, .8, 1.4),
    calendarDateScale: _number(json['calendarDateScale'], 1, .8, 1.5),
    calendarAgendaScale: _number(json['calendarAgendaScale'], 1, .8, 1.5),
    calendarFraction: _number(json['calendarFraction'], .53, .3, .8),
    accent: _migratedAccent(json),
    accentHex: json['accentHex'] is String ? json['accentHex'] as String : '',
    recentAccents: _stringList(json['recentAccents']),
    paperThemeVersion: json['paperThemeVersion'] is int &&
            (json['paperThemeVersion'] as int) >= 4
        ? json['paperThemeVersion'] as int
        : 4,
    homeMotto: HomeMottoPref.fromJson(json['homeMotto']),
    cloudMirrorProvider: _enumValue(
      json['cloudMirrorProvider'],
      validCloudMirrorProviders,
      'off',
    ),
    cloudMirrorAutoOnExit: json['cloudMirrorAutoOnExit'] is bool
        ? json['cloudMirrorAutoOnExit'] as bool
        : true,
    cloudMirrorAliyunRoot: _nonEmptyString(
      json['cloudMirrorAliyunRoot'],
      '/aliyun/PureNote',
    ),
    cloudMirrorQuarkRoot: _nonEmptyString(
      json['cloudMirrorQuarkRoot'],
      '/quark/PureNote',
    ),
    cloudMirrorWebdavUrl: _trimmedString(json['cloudMirrorWebdavUrl']),
    cloudMirrorWebdavUsername: _trimmedString(
      json['cloudMirrorWebdavUsername'],
    ),
    googleDriveClientId: _trimmedString(json['googleDriveClientId']),
    pureNoteSyncMode: _enumValue(
      json['pureNoteSyncMode'],
      validPureNoteSyncModes,
      'purecloud',
    ),
    pureCloudRealtimeSync: json['pureCloudRealtimeSync'] is bool
        ? json['pureCloudRealtimeSync'] as bool
        : true,
    pureCloudSyncRoot: _migratedPureCloudRoot(json['pureCloudSyncRoot']),
    booksViewMode: _enumValue(
      json['booksViewMode'],
      validBooksViewModes,
      'grid',
    ),
    librarySortMode: _enumValue(
      json['librarySortMode'],
      validLibrarySortModes,
      'manual',
    ),
    autoCheckUpdates: _boolValue(json['autoCheckUpdates'], true),
    skippedUpdateVersion: _trimmedString(json['skippedUpdateVersion']),
    lastUpdateCheckMs: json['lastUpdateCheckMs'] is int
        ? json['lastUpdateCheckMs'] as int
        : 0,
    wallpapers: _wallpapers(json['wallpapers']),
    aiProfiles: _profiles(json['aiProfiles']),
  ).._original = Map.of(json);

  static List<String> _stringList(Object? value) {
    if (value is! List) return <String>[];
    return value
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .take(12)
        .toList();
  }

  static Map<String, WallpaperPref> _wallpapers(Object? value) {
    if (value is! Map) return {};
    final result = <String, WallpaperPref>{};
    value.forEach((key, item) {
      if (key is! String || !wallpaperSlots.contains(key)) return;
      result[key] = WallpaperPref.fromJson(item);
    });
    return result;
  }

  static Map<String, Map<String, String>> _profiles(Object? value) {
    if (value is! Map) return {};
    final result = <String, Map<String, String>>{};
    value.forEach((key, item) {
      if (key is! String || item is! Map) return;
      final base = item['baseUrl'];
      final model = item['model'];
      final profile = <String, String>{
        if (base is String && base.trim().isNotEmpty) 'baseUrl': base.trim(),
        if (model is String && model.trim().isNotEmpty) 'model': model.trim(),
      };
      if (profile.isNotEmpty) result[key] = profile;
    });
    return result;
  }

  Map<String, Object?> toJson() => {
    ..._original,
    'vaultPath': vaultPath,
    'vaultUri': vaultUri,
    'vaultLabel': vaultLabel,
    'theme': theme,
    'language': language,
    'glassEffects': glassEffects,
    'aiEnabled': aiEnabled,
    'aiBaseUrl': aiBaseUrl,
    'aiModel': aiModel,
    'retainChats': retainChats,
    'aiStyle': aiStyle,
    'aiCustomPrompt': aiCustomPrompt,
    'aiAgentTools': aiAgentTools,
    'activeChatModelId': activeChatModelId,
    'activeKbModelId': activeKbModelId,
    'fontScale': fontScale,
    'calendarDateScale': calendarDateScale,
    'calendarAgendaScale': calendarAgendaScale,
    'calendarFraction': calendarFraction,
    'accent': accent,
    'accentHex': accentHex,
    'recentAccents': recentAccents.take(6).toList(growable: false),
    'paperThemeVersion': paperThemeVersion,
    'homeMotto': homeMotto.toJson(),
    'cloudMirrorProvider': _enumValue(
      cloudMirrorProvider,
      validCloudMirrorProviders,
      'off',
    ),
    'cloudMirrorAutoOnExit': cloudMirrorAutoOnExit,
    'cloudMirrorAliyunRoot': _nonEmptyString(
      cloudMirrorAliyunRoot,
      '/aliyun/PureNote',
    ),
    'cloudMirrorQuarkRoot': _nonEmptyString(
      cloudMirrorQuarkRoot,
      '/quark/PureNote',
    ),
    'cloudMirrorWebdavUrl': cloudMirrorWebdavUrl.trim(),
    'cloudMirrorWebdavUsername': cloudMirrorWebdavUsername.trim(),
    'googleDriveClientId': googleDriveClientId.trim(),
    'pureNoteSyncMode': _enumValue(
      pureNoteSyncMode,
      validPureNoteSyncModes,
      'purecloud',
    ),
    'pureCloudRealtimeSync': pureCloudRealtimeSync,
    'pureCloudSyncRoot': _migratedPureCloudRoot(pureCloudSyncRoot),
    'booksViewMode': _enumValue(
      booksViewMode,
      validBooksViewModes,
      'grid',
    ),
    'librarySortMode': _enumValue(
      librarySortMode,
      validLibrarySortModes,
      'manual',
    ),
    'autoCheckUpdates': autoCheckUpdates,
    'skippedUpdateVersion': skippedUpdateVersion.trim(),
    'lastUpdateCheckMs': lastUpdateCheckMs,
    'wallpapers': {
      for (final entry in wallpapers.entries) entry.key: entry.value.toJson(),
    },
    'aiProfiles': aiProfiles,
  };

  static Future<void> _writes = Future.value();
  Future<void> save() {
    final source = jsonEncode(toJson());
    final task = _writes.then((_) async {
      final target = await file();
      await target.parent.create(recursive: true);
      await DirectoryVaultFs(target.parent)
          .writeStringAtomic(target.uri.pathSegments.last, source);
    });
    _writes = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  static Future<String> androidPrivateVaultPath() async {
    final docs = await getApplicationDocumentsDirectory();
    return p.join(docs.path, 'Recording');
  }

  static String defaultVaultPath() {
    final sandboxDir = Platform.environment['PURENOTE_SANDBOX_DIR']?.trim() ?? '';
    if (sandboxDir.isNotEmpty) {
      return p.join(sandboxDir, 'vault');
    }
    final home = Platform.environment[Platform.isLinux ? 'HOME' : 'USERPROFILE'] ??
        Directory.current.path;
    return p.join(home, 'Documents', 'Recording');
  }
}
