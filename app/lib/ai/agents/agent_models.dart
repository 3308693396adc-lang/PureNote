import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../local_llm/llm_model_registry.dart';

/// Unified AI engine categories for PureNote desktop agents, cloud APIs & local models.
enum AgentEngineKind {
  agy('agy', 'AGY', 'AGY'),
  codex('codex', 'Codex', 'Codex'),
  deepSeek('deepseek', 'DeepSeek', 'DeepSeek'),
  geminiApi('gemini_api', 'Gemini API', 'Gemini'),
  openaiApi('openai_api', 'GPT API', 'GPT'),
  claudeApi('claude_api', 'Claude API', 'Claude'),
  localLlamaCpp('local', '本地模型', '本地');

  const AgentEngineKind(this.code, this.label, this.shortLabel);

  final String code;
  final String label;
  final String shortLabel;

  bool get isCliEngine =>
      this == AgentEngineKind.agy || this == AgentEngineKind.codex;

  bool get isCloudApi =>
      this == AgentEngineKind.deepSeek ||
      this == AgentEngineKind.geminiApi ||
      this == AgentEngineKind.openaiApi ||
      this == AgentEngineKind.claudeApi;

  AiBrand get defaultBrand => switch (this) {
    AgentEngineKind.agy || AgentEngineKind.geminiApi => AiBrand.gemini,
    AgentEngineKind.codex || AgentEngineKind.openaiApi => AiBrand.openai,
    AgentEngineKind.claudeApi => AiBrand.claude,
    AgentEngineKind.deepSeek => AiBrand.deepseek,
    AgentEngineKind.localLlamaCpp => AiBrand.qwen,
  };

  static AgentEngineKind fromCode(String? raw) {
    final norm = (raw ?? '').trim().toLowerCase();
    for (final kind in values) {
      if (kind.code == norm) return kind;
    }
    return AgentEngineKind.deepSeek;
  }

  static AgentEngineKind? tryFromCode(String? raw) {
    final norm = (raw ?? '').trim().toLowerCase();
    for (final kind in values) {
      if (kind.code == norm) return kind;
    }
    return null;
  }
}

/// Auth & reachability state of a desktop or remote CLI agent account.
enum AgentAuthStatus {
  unknown('unknown', '未检测'),
  authenticated('authenticated', '已连接'),
  unauthenticated('unauthenticated', '未登录'),
  cliMissing('cli_missing', '未安装 CLI'),
  offline('offline', '电脑离线'),
  error('error', '异常');

  const AgentAuthStatus(this.code, this.label);

  final String code;
  final String label;

  static AgentAuthStatus fromCode(String? raw) {
    final norm = (raw ?? '').trim().toLowerCase();
    for (final s in values) {
      if (s.code == norm) return s;
    }
    return AgentAuthStatus.unknown;
  }
}

/// Official quota window reported by `agy usage` (e.g. 5-hour / weekly remaining %).
@immutable
class AgentQuotaWindow {
  const AgentQuotaWindow({
    required this.group,
    required this.label,
    required this.remainingPercent,
    this.resetsAt,
  });

  final String group;
  final String label;
  final int remainingPercent;
  final DateTime? resetsAt;

  bool get isFiveHour {
    final l = label.toLowerCase();
    return l.contains('five') || l.contains('5h') || l.contains('5 hour') || l.contains('5 小时');
  }

  bool get isWeekly {
    final l = label.toLowerCase();
    return l.contains('week') || l.contains('周');
  }

  String shortKindLabel({required bool zh}) {
    if (isFiveHour) return '5h';
    if (isWeekly) return zh ? '周' : '7d';
    return label;
  }

  String resetCountdown({required bool zh, DateTime? now}) {
    final target = resetsAt;
    if (target == null) return '';
    final diff = target.toUtc().difference((now ?? DateTime.now()).toUtc());
    if (diff.isNegative) return zh ? '即将重置' : 'resetting';
    final days = diff.inDays;
    final hours = diff.inHours % 24;
    final mins = diff.inMinutes % 60;
    if (days > 0) {
      return zh ? '$days天${hours}h后重置' : 'resets in ${days}d ${hours}h';
    }
    if (hours > 0) {
      return zh ? '${hours}h${mins}m后重置' : 'resets in ${hours}h ${mins}m';
    }
    return zh ? '${mins}m后重置' : 'resets in ${mins}m';
  }

  Map<String, dynamic> toJson() => {
    'group': group,
    'label': label,
    'remainingPercent': remainingPercent,
    if (resetsAt != null) 'resetsAt': resetsAt!.toUtc().toIso8601String(),
  };

  factory AgentQuotaWindow.fromJson(Map<String, dynamic> m) => AgentQuotaWindow(
    group: '${m['group'] ?? ''}'.trim(),
    label: '${m['label'] ?? ''}'.trim(),
    remainingPercent: (m['remainingPercent'] as num?)?.toInt().clamp(0, 100) ?? 0,
    resetsAt: DateTime.tryParse('${m['resetsAt'] ?? ''}'),
  );
}

/// One selectable model exposed by an AGY or Codex account.
@immutable
class AgentModelOption {
  const AgentModelOption({
    required this.slug,
    required this.displayName,
    this.shortName = '',
    this.brandOverride,
    this.supportedThinkingLevels = const [],
    this.defaultThinkingLevel,
    this.effortVariantMap = const {},
    this.supportsVision = true,
  });

  /// Canonical family slug, e.g. `gemini-4-neon`, `claude-opus-5-5`, `gpt-6.3-astra`.
  final String slug;
  final String displayName;
  final String shortName;

  /// Optional per-model brand override (used so Claude models inside AGY show the Claude icon).
  final AiBrand? brandOverride;

  /// Real supported thinking levels for this model; empty when non-thinking.
  final List<AiThinkingLevel> supportedThinkingLevels;
  final AiThinkingLevel? defaultThinkingLevel;

  /// Optional mapping from thinking level -> concrete CLI `--model` variant (AGY).
  final Map<AiThinkingLevel, String> effortVariantMap;
  final bool supportsVision;

  bool get supportsThinking => supportedThinkingLevels.isNotEmpty;

  String get effectiveShortName => shortName.trim().isNotEmpty
      ? shortName.trim()
      : deriveShortName(displayName);

  AiBrand effectiveBrand(AgentEngineKind engine) {
    if (brandOverride != null) return brandOverride!;
    final lower = '$slug $displayName'.toLowerCase();
    if (lower.contains('claude')) return AiBrand.claude;
    if (lower.contains('gpt') || lower.contains('codex') || lower.contains('o3') || lower.contains('o4')) {
      return AiBrand.openai;
    }
    if (lower.contains('gemini') ||
        lower.contains('neon') ||
        lower.contains('carbon') ||
        lower.contains('helium') ||
        lower.contains('hydrogen') ||
        lower.contains('orchestrator')) {
      return AiBrand.gemini;
    }
    return engine.defaultBrand;
  }

  AiThinkingLevel? resolveThinkingLevel(AiThinkingLevel? preferred) {
    if (supportedThinkingLevels.isEmpty) return null;
    if (preferred != null && supportedThinkingLevels.contains(preferred)) {
      return preferred;
    }
    if (preferred != null) {
      final idx = AiThinkingLevel.values.indexOf(preferred);
      for (var i = idx - 1; i >= 0; i--) {
        if (supportedThinkingLevels.contains(AiThinkingLevel.values[i])) {
          return AiThinkingLevel.values[i];
        }
      }
      for (var i = idx + 1; i < AiThinkingLevel.values.length; i++) {
        if (supportedThinkingLevels.contains(AiThinkingLevel.values[i])) {
          return AiThinkingLevel.values[i];
        }
      }
    }
    if (defaultThinkingLevel != null &&
        supportedThinkingLevels.contains(defaultThinkingLevel)) {
      return defaultThinkingLevel;
    }
    return supportedThinkingLevels.first;
  }

  /// Resolves the concrete `--model` argument passed to the underlying CLI.
  String resolveCliModelArg(AiThinkingLevel? level) {
    final resolved = resolveThinkingLevel(level);
    if (resolved != null && effortVariantMap.containsKey(resolved)) {
      return effortVariantMap[resolved]!;
    }
    return slug;
  }

  static String deriveShortName(String raw) {
    var clean = raw.trim();
    if (clean.isEmpty) return clean;
    clean = clean.replaceFirst(RegExp(r'^Gemini\s+', caseSensitive: false), '');
    clean = clean.replaceFirst(RegExp(r'^Claude\s+', caseSensitive: false), '');
    return clean;
  }

  Map<String, dynamic> toJson() => {
    'slug': slug,
    'displayName': displayName,
    if (shortName.isNotEmpty) 'shortName': shortName,
    if (brandOverride != null) 'brand': brandOverride!.name,
    'supportedThinkingLevels': [
      for (final l in supportedThinkingLevels) l.wireValue,
    ],
    if (defaultThinkingLevel != null)
      'defaultThinkingLevel': defaultThinkingLevel!.wireValue,
    if (effortVariantMap.isNotEmpty)
      'effortVariantMap': {
        for (final entry in effortVariantMap.entries)
          entry.key.wireValue: entry.value,
      },
    'supportsVision': supportsVision,
  };

  factory AgentModelOption.fromJson(Map<String, dynamic> m) {
    final levels = <AiThinkingLevel>[];
    final rawLevels = m['supportedThinkingLevels'] ?? m['supportedEfforts'];
    if (rawLevels is List) {
      for (final item in rawLevels) {
        final parsed = AiThinkingLevel.parse('$item');
        if (parsed != null && !levels.contains(parsed)) {
          levels.add(parsed);
        }
      }
    }
    final variants = <AiThinkingLevel, String>{};
    if (m['effortVariantMap'] is Map) {
      (m['effortVariantMap'] as Map).forEach((k, v) {
        final level = AiThinkingLevel.parse('$k');
        final val = '$v'.trim();
        if (level != null && val.isNotEmpty) {
          variants[level] = val;
        }
      });
    }
    AiBrand? brand;
    final rawBrand = '${m['brand'] ?? ''}'.trim().toLowerCase();
    for (final b in AiBrand.values) {
      if (b.name == rawBrand) {
        brand = b;
        break;
      }
    }
    final slug = '${m['slug'] ?? ''}'.trim();
    final display = '${m['displayName'] ?? slug}'.trim();
    if (brand == null && '$slug $display'.toLowerCase().contains('claude')) {
      brand = AiBrand.claude;
    }
    return AgentModelOption(
      slug: slug,
      displayName: display,
      shortName: '${m['shortName'] ?? ''}'.trim(),
      brandOverride: brand,
      supportedThinkingLevels: List<AiThinkingLevel>.unmodifiable(levels),
      defaultThinkingLevel: AiThinkingLevel.parse(
        '${m['defaultThinkingLevel'] ?? m['defaultEffort'] ?? ''}',
      ),
      effortVariantMap: Map<AiThinkingLevel, String>.unmodifiable(variants),
      supportsVision: m['supportsVision'] != false,
    );
  }
}

/// One local desktop or remotely bridged CLI agent account (AGY or Codex).
@immutable
class AgentAccount {
  const AgentAccount({
    required this.id,
    required this.engine,
    required this.alias,
    this.useSystemHome = false,
    this.homeDir = '',
    this.accountEmail = '',
    this.status = AgentAuthStatus.unknown,
    this.statusDetail = '',
    this.models = const [],
    this.quotaWindows = const [],
    this.lastRefreshedAt,
    this.remoteNodeId = '',
    this.remoteNodeName = '',
  });

  final String id;
  final AgentEngineKind engine;
  final String alias;

  /// When true, uses the desktop OS default login slot (`agy` / `codex` system login).
  /// When false, uses an isolated profile directory under PureNote app data (`USERPROFILE`/`HOME`
  /// for AGY, `CODEX_HOME` for Codex) so multiple official accounts coexist cleanly like T3 Code.
  final bool useSystemHome;
  final String homeDir;
  final String accountEmail;
  final AgentAuthStatus status;
  final String statusDetail;
  final List<AgentModelOption> models;
  final List<AgentQuotaWindow> quotaWindows;
  final DateTime? lastRefreshedAt;

  /// Non-empty when discovered from a paired remote desktop PureNote host.
  final String remoteNodeId;
  final String remoteNodeName;

  bool get isRemote => remoteNodeId.isNotEmpty;
  bool get isReady =>
      status == AgentAuthStatus.authenticated && models.isNotEmpty;

  String get displayAlias {
    final trimmed = alias.trim();
    if (trimmed.isNotEmpty) return trimmed;
    if (accountEmail.trim().isNotEmpty) return accountEmail.trim();
    return useSystemHome ? '主账号' : '${engine.label} 账号';
  }

  /// Resolves the best matching `(fiveHour, weekly)` quota pair for a given [modelSlug].
  /// For AGY, Claude/GPT models map to the `Claude and GPT` quota group while Gemini
  /// models map to `Gemini Models`; for Codex, maps to the primary 5h & secondary weekly windows.
  ({AgentQuotaWindow? fiveHour, AgentQuotaWindow? weekly, String groupLabel})
  quotaPairForModel(String? modelSlug) {
    if (quotaWindows.isEmpty) {
      return (fiveHour: null, weekly: null, groupLabel: '');
    }
    final probe = (modelSlug ?? '').toLowerCase();
    final wantClaudeGpt =
        probe.contains('claude') ||
        probe.contains('opus') ||
        probe.contains('sonnet') ||
        probe.contains('haiku') ||
        probe.contains('gpt') ||
        probe.contains('codex');
    final wantGemini =
        probe.contains('gemini') ||
        probe.contains('helium') ||
        probe.contains('neon') ||
        probe.contains('carbon') ||
        probe.contains('hydrogen') ||
        probe.contains('orchestrator');

    List<AgentQuotaWindow> scoped = const [];
    if (wantClaudeGpt) {
      scoped = quotaWindows
          .where((w) {
            final g = w.group.toLowerCase();
            return g.contains('claude') || g.contains('gpt') || g.contains('codex');
          })
          .toList(growable: false);
    } else if (wantGemini) {
      scoped = quotaWindows
          .where((w) => w.group.toLowerCase().contains('gemini'))
          .toList(growable: false);
    }
    final pool = scoped.isNotEmpty ? scoped : quotaWindows;
    final five = pool.where((w) => w.isFiveHour).firstOrNull;
    final week = pool.where((w) => w.isWeekly).firstOrNull;
    final groupLabel = (five ?? week ?? pool.first).group;
    return (fiveHour: five, weekly: week, groupLabel: groupLabel);
  }

  /// Concise one-line quota summary showing BOTH 5-hour and weekly remaining %.
  String get quotaSummary {
    if (quotaWindows.isEmpty) return '';
    String formatPair(AgentQuotaWindow? five, AgentQuotaWindow? week) {
      final p = <String>[
        if (five != null) '5h ${five.remainingPercent}%',
        if (week != null) '周 ${week.remainingPercent}%',
      ];
      return p.join(' · ');
    }

    final geminiFive = quotaWindows
        .where((w) => w.group.toLowerCase().contains('gemini') && w.isFiveHour)
        .firstOrNull;
    final geminiWeek = quotaWindows
        .where((w) => w.group.toLowerCase().contains('gemini') && w.isWeekly)
        .firstOrNull;
    final claudeFive = quotaWindows
        .where(
          (w) =>
              (w.group.toLowerCase().contains('claude') ||
                  w.group.toLowerCase().contains('gpt')) &&
              w.isFiveHour,
        )
        .firstOrNull;
    final claudeWeek = quotaWindows
        .where(
          (w) =>
              (w.group.toLowerCase().contains('claude') ||
                  w.group.toLowerCase().contains('gpt')) &&
              w.isWeekly,
        )
        .firstOrNull;

    final parts = <String>[];
    final gStr = formatPair(geminiFive, geminiWeek);
    if (gStr.isNotEmpty) {
      parts.add(claudeFive != null || claudeWeek != null ? 'Gemini $gStr' : gStr);
    }
    final cStr = formatPair(claudeFive, claudeWeek);
    if (cStr.isNotEmpty) {
      parts.add(gStr.isNotEmpty ? 'Claude $cStr' : cStr);
    }
    if (parts.isEmpty) {
      final anyFive = quotaWindows.where((w) => w.isFiveHour).firstOrNull;
      final anyWeek = quotaWindows.where((w) => w.isWeekly).firstOrNull;
      final fallback = formatPair(anyFive, anyWeek);
      parts.add(
        fallback.isNotEmpty
            ? fallback
            : '${quotaWindows.first.remainingPercent}%',
      );
    }
    return parts.join(' | ');
  }

  AgentAccount copyWith({
    String? alias,
    bool? useSystemHome,
    String? homeDir,
    String? accountEmail,
    AgentAuthStatus? status,
    String? statusDetail,
    List<AgentModelOption>? models,
    List<AgentQuotaWindow>? quotaWindows,
    DateTime? lastRefreshedAt,
    String? remoteNodeId,
    String? remoteNodeName,
  }) => AgentAccount(
    id: id,
    engine: engine,
    alias: alias ?? this.alias,
    useSystemHome: useSystemHome ?? this.useSystemHome,
    homeDir: homeDir ?? this.homeDir,
    accountEmail: accountEmail ?? this.accountEmail,
    status: status ?? this.status,
    statusDetail: statusDetail ?? this.statusDetail,
    models: models ?? this.models,
    quotaWindows: quotaWindows ?? this.quotaWindows,
    lastRefreshedAt: lastRefreshedAt ?? this.lastRefreshedAt,
    remoteNodeId: remoteNodeId ?? this.remoteNodeId,
    remoteNodeName: remoteNodeName ?? this.remoteNodeName,
  );

  /// Sanitized public catalog view exposed to remote paired mobile clients.
  /// Never contains local filesystem paths or raw credentials.
  Map<String, dynamic> toPublicCatalogJson() => {
    'id': id,
    'engine': engine.code,
    'alias': displayAlias,
    if (accountEmail.isNotEmpty) 'accountEmail': accountEmail,
    'status': status.code,
    'statusDetail': statusDetail,
    'models': [for (final m in models) m.toJson()],
    if (quotaWindows.isNotEmpty)
      'quotaWindows': [for (final q in quotaWindows) q.toJson()],
    if (lastRefreshedAt != null)
      'lastRefreshedAt': lastRefreshedAt!.toUtc().toIso8601String(),
  };

  Map<String, dynamic> toJson() => {
    'id': id,
    'engine': engine.code,
    'alias': alias,
    'useSystemHome': useSystemHome,
    'homeDir': homeDir,
    if (accountEmail.isNotEmpty) 'accountEmail': accountEmail,
    'status': status.code,
    'statusDetail': statusDetail,
    'models': [for (final m in models) m.toJson()],
    if (quotaWindows.isNotEmpty)
      'quotaWindows': [for (final q in quotaWindows) q.toJson()],
    if (lastRefreshedAt != null)
      'lastRefreshedAt': lastRefreshedAt!.toUtc().toIso8601String(),
    if (remoteNodeId.isNotEmpty) 'remoteNodeId': remoteNodeId,
    if (remoteNodeName.isNotEmpty) 'remoteNodeName': remoteNodeName,
  };

  factory AgentAccount.fromJson(
    Map<String, dynamic> m, {
    String? overrideRemoteNodeId,
    String? overrideRemoteNodeName,
  }) {
    final modelsList = <AgentModelOption>[];
    if (m['models'] is List) {
      for (final item in m['models'] as List) {
        if (item is Map) {
          final opt = AgentModelOption.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (opt.slug.isNotEmpty) modelsList.add(opt);
        }
      }
    }
    final quotas = <AgentQuotaWindow>[];
    if (m['quotaWindows'] is List) {
      for (final item in m['quotaWindows'] as List) {
        if (item is Map) {
          quotas.add(
            AgentQuotaWindow.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    return AgentAccount(
      id: '${m['id'] ?? ''}'.trim(),
      engine: AgentEngineKind.fromCode('${m['engine'] ?? ''}'),
      alias: '${m['alias'] ?? ''}'.trim(),
      useSystemHome: m['useSystemHome'] == true,
      homeDir: '${m['homeDir'] ?? ''}'.trim(),
      accountEmail: '${m['accountEmail'] ?? ''}'.trim(),
      status: AgentAuthStatus.fromCode('${m['status'] ?? ''}'),
      statusDetail: '${m['statusDetail'] ?? ''}'.trim(),
      models: List<AgentModelOption>.unmodifiable(modelsList),
      quotaWindows: List<AgentQuotaWindow>.unmodifiable(quotas),
      lastRefreshedAt: DateTime.tryParse('${m['lastRefreshedAt'] ?? ''}'),
      remoteNodeId:
          overrideRemoteNodeId ?? '${m['remoteNodeId'] ?? ''}'.trim(),
      remoteNodeName:
          overrideRemoteNodeName ?? '${m['remoteNodeName'] ?? ''}'.trim(),
    );
  }
}

/// Paired or Tailscale-discovered desktop PureNote host serving AGY & Codex.
@immutable
class RemoteBridgeNode {
  const RemoteBridgeNode({
    required this.id,
    required this.name,
    required this.endpoint,
    this.lanEndpoint = '',
    this.tailscaleIp = '',
    this.hostname = '',
    this.online = false,
    this.allowWriteFiles = false,
    this.lastSeenAt,
    this.lastError = '',
    this.accounts = const [],
  });

  final String id;
  final String name;
  final String endpoint;
  final String lanEndpoint;
  final String tailscaleIp;
  final String hostname;
  final bool online;
  final bool allowWriteFiles;
  final DateTime? lastSeenAt;
  final String lastError;
  final List<AgentAccount> accounts;

  List<String> get candidateEndpoints {
    final out = <String>[];
    void add(String raw) {
      final clean = raw.trim().replaceAll(RegExp(r'/+$'), '');
      if (clean.isNotEmpty && !out.contains(clean)) {
        out.add(clean);
      }
    }

    // Prefer LAN endpoint for sub-second response when on same Wi-Fi, then Tailscale endpoint.
    add(lanEndpoint);
    add(endpoint);
    return out;
  }

  RemoteBridgeNode copyWith({
    String? name,
    String? endpoint,
    String? lanEndpoint,
    String? tailscaleIp,
    String? hostname,
    bool? online,
    bool? allowWriteFiles,
    DateTime? lastSeenAt,
    String? lastError,
    List<AgentAccount>? accounts,
  }) => RemoteBridgeNode(
    id: id,
    name: name ?? this.name,
    endpoint: endpoint ?? this.endpoint,
    lanEndpoint: lanEndpoint ?? this.lanEndpoint,
    tailscaleIp: tailscaleIp ?? this.tailscaleIp,
    hostname: hostname ?? this.hostname,
    online: online ?? this.online,
    allowWriteFiles: allowWriteFiles ?? this.allowWriteFiles,
    lastSeenAt: lastSeenAt ?? this.lastSeenAt,
    lastError: lastError ?? this.lastError,
    accounts: accounts ?? this.accounts,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'endpoint': endpoint,
    if (lanEndpoint.isNotEmpty) 'lanEndpoint': lanEndpoint,
    if (tailscaleIp.isNotEmpty) 'tailscaleIp': tailscaleIp,
    if (hostname.isNotEmpty) 'hostname': hostname,
    'online': online,
    'allowWriteFiles': allowWriteFiles,
    if (lastSeenAt != null) 'lastSeenAt': lastSeenAt!.toUtc().toIso8601String(),
    if (lastError.isNotEmpty) 'lastError': lastError,
    'accounts': [for (final a in accounts) a.toJson()],
  };

  factory RemoteBridgeNode.fromJson(Map<String, dynamic> m) {
    final id = '${m['id'] ?? ''}'.trim();
    final name = '${m['name'] ?? ''}'.trim();
    final accs = <AgentAccount>[];
    if (m['accounts'] is List) {
      for (final item in m['accounts'] as List) {
        if (item is Map) {
          accs.add(
            AgentAccount.fromJson(
              Map<String, dynamic>.from(item),
              overrideRemoteNodeId: id,
              overrideRemoteNodeName: name,
            ),
          );
        }
      }
    }
    return RemoteBridgeNode(
      id: id,
      name: name,
      endpoint: '${m['endpoint'] ?? ''}'.trim(),
      lanEndpoint: '${m['lanEndpoint'] ?? ''}'.trim(),
      tailscaleIp: '${m['tailscaleIp'] ?? ''}'.trim(),
      hostname: '${m['hostname'] ?? ''}'.trim(),
      online: m['online'] == true,
      allowWriteFiles: m['allowWriteFiles'] == true,
      lastSeenAt: DateTime.tryParse('${m['lastSeenAt'] ?? ''}'),
      lastError: '${m['lastError'] ?? ''}'.trim(),
      accounts: List<AgentAccount>.unmodifiable(accs),
    );
  }
}

/// Canonical model identifier codec for desktop & remote CLI agents.
/// Format:
/// - Local:  `agent:local:<engine>:<accountId>:<modelSlug>`
/// - Remote: `agent:remote:<nodeId>:<engine>:<accountId>:<modelSlug>`
@immutable
class ParsedAgentModelRef {
  const ParsedAgentModelRef({
    required this.isRemote,
    required this.engine,
    required this.accountId,
    required this.modelSlug,
    this.nodeId = '',
  });

  final bool isRemote;
  final AgentEngineKind engine;
  final String accountId;
  final String modelSlug;
  final String nodeId;

  String encode() => isRemote
      ? 'agent:remote:$nodeId:${engine.code}:$accountId:$modelSlug'
      : 'agent:local:${engine.code}:$accountId:$modelSlug';

  static String encodeLocal({
    required AgentEngineKind engine,
    required String accountId,
    required String modelSlug,
  }) => 'agent:local:${engine.code}:$accountId:$modelSlug';

  static String encodeRemote({
    required String nodeId,
    required AgentEngineKind engine,
    required String accountId,
    required String modelSlug,
  }) => 'agent:remote:$nodeId:${engine.code}:$accountId:$modelSlug';

  static bool isAgentModelId(String? raw) =>
      (raw ?? '').trim().startsWith('agent:');

  static ParsedAgentModelRef? tryParse(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (!trimmed.startsWith('agent:')) return null;
    final parts = trimmed.split(':');
    if (parts.length < 5) return null;
    final scope = parts[1];
    if (scope == 'local' && parts.length >= 5) {
      final engine = AgentEngineKind.tryFromCode(parts[2]);
      if (engine == null) return null;
      final accountId = parts[3].trim();
      final slug = parts.sublist(4).join(':').trim();
      if (accountId.isEmpty || slug.isEmpty) return null;
      return ParsedAgentModelRef(
        isRemote: false,
        engine: engine,
        accountId: accountId,
        modelSlug: slug,
      );
    }
    if (scope == 'remote' && parts.length >= 6) {
      final nodeId = parts[2].trim();
      final engine = AgentEngineKind.tryFromCode(parts[3]);
      if (engine == null || nodeId.isEmpty) return null;
      final accountId = parts[4].trim();
      final slug = parts.sublist(5).join(':').trim();
      if (accountId.isEmpty || slug.isEmpty) return null;
      return ParsedAgentModelRef(
        isRemote: true,
        nodeId: nodeId,
        engine: engine,
        accountId: accountId,
        modelSlug: slug,
      );
    }
    return null;
  }
}

/// Shareable pairing bundle encoded into a compact `purenote-agent://` string / QR payload.
@immutable
class AgentPairingBundle {
  const AgentPairingBundle({
    required this.name,
    required this.endpoint,
    required this.token,
    this.lanEndpoint = '',
    this.tailscaleIp = '',
  });

  final String name;
  final String endpoint;
  final String token;
  final String lanEndpoint;
  final String tailscaleIp;

  static const String schemePrefix = 'purenote-agent://';

  String encode() {
    final map = <String, dynamic>{
      'v': 1,
      'n': name,
      'e': endpoint,
      't': token,
      if (lanEndpoint.isNotEmpty) 'l': lanEndpoint,
      if (tailscaleIp.isNotEmpty) 'ts': tailscaleIp,
    };
    final b64 = base64Url.encode(utf8.encode(jsonEncode(map))).replaceAll('=', '');
    return '$schemePrefix$b64';
  }

  static AgentPairingBundle? tryParse(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.startsWith(schemePrefix)) return null;
    var b64 = trimmed.substring(schemePrefix.length).trim();
    if (b64.isEmpty) return null;
    while (b64.length % 4 != 0) {
      b64 += '=';
    }
    try {
      final decoded = jsonDecode(utf8.decode(base64Url.decode(b64)));
      if (decoded is! Map) return null;
      final endpoint = '${decoded['e'] ?? ''}'.trim();
      final token = '${decoded['t'] ?? ''}'.trim();
      if (endpoint.isEmpty) return null;
      return AgentPairingBundle(
        name: '${decoded['n'] ?? '电脑主机'}'.trim(),
        endpoint: endpoint,
        token: token,
        lanEndpoint: '${decoded['l'] ?? ''}'.trim(),
        tailscaleIp: '${decoded['ts'] ?? ''}'.trim(),
      );
    } catch (_) {
      return null;
    }
  }
}
