import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win32;

import '../deepseek_client.dart';
import '../local_llm/llm_model_registry.dart';
import '../sse.dart';
import 'agent_models.dart';
import 'cli_stream_parsers.dart';
import 'codex_app_server_client.dart';

/// Test-injectable running process handle.
abstract class CliRunningProcess {
  int get pid;
  IOSink get stdin;
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]);
}

class _DartRunningProcess implements CliRunningProcess {
  _DartRunningProcess(this._process);
  final Process _process;

  @override
  int get pid => _process.pid;

  @override
  IOSink get stdin => _process.stdin;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) =>
      _process.kill(signal);
}

/// Injectable process runner abstraction for local CLI discovery & invocation.
abstract class CliProcessRunner {
  Future<CliRunningProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  });

  Future<ProcessResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  });

  Future<String?> resolveExecutable(AgentEngineKind engine);
}

class DefaultCliProcessRunner implements CliProcessRunner {
  const DefaultCliProcessRunner({
    this.commandTimeout = const Duration(seconds: 30),
  });

  final Duration commandTimeout;

  static bool _isWindowsBatchScript(String executable) {
    final lower = executable.trim().toLowerCase();
    return Platform.isWindows &&
        (lower.endsWith('.cmd') || lower.endsWith('.bat'));
  }

  static String? _readWindowsRegistryString(
    int rootKey,
    String subKey,
    String valueName,
  ) {
    if (!Platform.isWindows) return null;
    final lpSubKey = subKey.toNativeUtf16();
    final lpValueName = valueName.toNativeUtf16();
    final phkResult = calloc<ffi.IntPtr>();
    try {
      final openRes = win32.RegOpenKeyEx(
        rootKey,
        lpSubKey,
        0,
        win32.KEY_READ,
        phkResult,
      );
      if (openRes != win32.ERROR_SUCCESS) return null;
      final hKey = phkResult.value;
      try {
        final lpcbData = calloc<ffi.Uint32>();
        final lpType = calloc<ffi.Uint32>();
        try {
          var qRes = win32.RegQueryValueEx(
            hKey,
            lpValueName,
            ffi.nullptr,
            lpType,
            ffi.nullptr,
            lpcbData,
          );
          if (qRes != win32.ERROR_SUCCESS || lpcbData.value == 0) {
            return null;
          }
          final type = lpType.value;
          if (type != win32.REG_SZ && type != win32.REG_EXPAND_SZ) {
            return null;
          }
          final byteLen = lpcbData.value;
          final buffer = calloc<ffi.Uint8>(byteLen + 2);
          try {
            qRes = win32.RegQueryValueEx(
              hKey,
              lpValueName,
              ffi.nullptr,
              lpType,
              buffer,
              lpcbData,
            );
            if (qRes != win32.ERROR_SUCCESS) return null;
            return buffer.cast<Utf16>().toDartString();
          } finally {
            calloc.free(buffer);
          }
        } finally {
          calloc.free(lpcbData);
          calloc.free(lpType);
        }
      } finally {
        win32.RegCloseKey(hKey);
      }
    } catch (_) {
      return null;
    } finally {
      calloc.free(lpSubKey);
      calloc.free(lpValueName);
      calloc.free(phkResult);
    }
  }

  static int? _readWindowsRegistryDword(
    int rootKey,
    String subKey,
    String valueName,
  ) {
    if (!Platform.isWindows) return null;
    final lpSubKey = subKey.toNativeUtf16();
    final lpValueName = valueName.toNativeUtf16();
    final phkResult = calloc<ffi.IntPtr>();
    try {
      final openRes = win32.RegOpenKeyEx(
        rootKey,
        lpSubKey,
        0,
        win32.KEY_READ,
        phkResult,
      );
      if (openRes != win32.ERROR_SUCCESS) return null;
      final hKey = phkResult.value;
      try {
        final data = calloc<ffi.Uint32>();
        final size = calloc<ffi.Uint32>()..value = 4;
        final lpType = calloc<ffi.Uint32>();
        try {
          final qRes = win32.RegQueryValueEx(
            hKey,
            lpValueName,
            ffi.nullptr,
            lpType,
            data.cast<ffi.Uint8>(),
            size,
          );
          if (qRes != win32.ERROR_SUCCESS) return null;
          return data.value;
        } finally {
          calloc.free(data);
          calloc.free(size);
          calloc.free(lpType);
        }
      } finally {
        win32.RegCloseKey(hKey);
      }
    } catch (_) {
      return null;
    } finally {
      calloc.free(lpSubKey);
      calloc.free(lpValueName);
      calloc.free(phkResult);
    }
  }

  static String _expandWindowsEnvVars(String raw) {
    if (!raw.contains('%')) return raw;
    final env = Platform.environment;
    return raw.replaceAllMapped(RegExp(r'%([^%]+)%'), (m) {
      final key = m.group(1) ?? '';
      for (final entry in env.entries) {
        if (entry.key.toLowerCase() == key.toLowerCase()) {
          return entry.value;
        }
      }
      return m.group(0)!;
    });
  }

  static List<String> _collectWindowsSearchDirs() {
    final seen = <String>{};
    final dirs = <String>[];
    void addPathList(String? rawPath) {
      if (rawPath == null || rawPath.trim().isEmpty) return;
      for (final part in rawPath.split(';')) {
        var clean = _expandWindowsEnvVars(part.trim());
        if (clean.startsWith('"') && clean.endsWith('"') && clean.length >= 2) {
          clean = clean.substring(1, clean.length - 1).trim();
        }
        if (clean.isEmpty) continue;
        final key = p.normalize(clean).toLowerCase();
        if (seen.add(key)) {
          dirs.add(clean);
        }
      }
    }

    addPathList(Platform.environment['PATH'] ?? Platform.environment['Path']);
    addPathList(
      _readWindowsRegistryString(
        win32.HKEY_CURRENT_USER,
        'Environment',
        'Path',
      ),
    );
    addPathList(
      _readWindowsRegistryString(
        win32.HKEY_LOCAL_MACHINE,
        r'SYSTEM\CurrentControlSet\Control\Session Manager\Environment',
        'Path',
      ),
    );
    return dirs;
  }

  static Map<String, String>? _buildEffectiveEnvironment(
    Map<String, String>? customEnv,
  ) {
    if (!Platform.isWindows) return customEnv;
    final merged = <String, String>{...?customEnv};
    final searchDirs = _collectWindowsSearchDirs();
    if (searchDirs.isNotEmpty &&
        !merged.keys.any((k) => k.toLowerCase() == 'path')) {
      merged['PATH'] = searchDirs.join(';');
    }

    final sysEnv = Platform.environment;
    final hasProxyInEnv =
        sysEnv.keys.any(
          (k) =>
              k.toLowerCase() == 'https_proxy' ||
              k.toLowerCase() == 'http_proxy' ||
              k.toLowerCase() == 'all_proxy',
        ) ||
        merged.keys.any(
          (k) =>
              k.toLowerCase() == 'https_proxy' ||
              k.toLowerCase() == 'http_proxy' ||
              k.toLowerCase() == 'all_proxy',
        );
    if (!hasProxyInEnv) {
      final proxyEnabled = _readWindowsRegistryDword(
        win32.HKEY_CURRENT_USER,
        r'Software\Microsoft\Windows\CurrentVersion\Internet Settings',
        'ProxyEnable',
      );
      final proxyServer = _readWindowsRegistryString(
        win32.HKEY_CURRENT_USER,
        r'Software\Microsoft\Windows\CurrentVersion\Internet Settings',
        'ProxyServer',
      )?.trim();
      if (proxyEnabled == 1 && proxyServer != null && proxyServer.isNotEmpty) {
        var resolvedProxy = proxyServer;
        if (resolvedProxy.contains('=')) {
          for (final seg in resolvedProxy.split(';')) {
            final kv = seg.split('=');
            if (kv.length == 2 &&
                (kv[0].trim().toLowerCase() == 'https' ||
                    kv[0].trim().toLowerCase() == 'http')) {
              resolvedProxy = kv[1].trim();
              break;
            }
          }
        }
        if (!resolvedProxy.contains('://')) {
          resolvedProxy = 'http://$resolvedProxy';
        }
        merged['HTTP_PROXY'] = resolvedProxy;
        merged['HTTPS_PROXY'] = resolvedProxy;
        merged['NO_PROXY'] = 'localhost,127.0.0.1,::1';
      }
    }
    return merged.isEmpty ? null : merged;
  }

  @override
  Future<CliRunningProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    final effectiveEnv = _buildEffectiveEnvironment(environment);
    final effectiveWorkDir =
        (workingDirectory != null && workingDirectory.trim().isNotEmpty)
        ? workingDirectory
        : Directory.systemTemp.path;
    final proc = await Process.start(
      executable,
      arguments,
      workingDirectory: effectiveWorkDir,
      environment: effectiveEnv,
      runInShell: _isWindowsBatchScript(executable),
    );
    return _DartRunningProcess(proc);
  }

  @override
  Future<ProcessResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    final proc = await start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    );
    try {
      await proc.stdin.close();
    } catch (_) {}

    final outBuf = StringBuffer();
    final errBuf = StringBuffer();
    final outFuture = proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .forEach(outBuf.write);
    final errFuture = proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .forEach(errBuf.write);

    int exitCode;
    try {
      exitCode = await proc.exitCode.timeout(commandTimeout);
      await Future.wait([
        outFuture.catchError((_) {}),
        errFuture.catchError((_) {}),
      ]).timeout(const Duration(seconds: 2), onTimeout: () => const []);
    } on TimeoutException {
      try {
        proc.kill(ProcessSignal.sigkill);
      } catch (_) {}
      if (Platform.isWindows && proc.pid > 0) {
        try {
          await Process.run('taskkill', ['/PID', '${proc.pid}', '/T', '/F']);
        } catch (_) {}
      }
      exitCode = -124;
    }
    return ProcessResult(
      proc.pid,
      exitCode,
      outBuf.toString(),
      errBuf.toString(),
    );
  }

  static Future<String?> _validateCandidateFile(String candidatePath) async {
    if (candidatePath.trim().isEmpty) return null;
    try {
      final f = File(candidatePath);
      if (await f.exists()) {
        try {
          final resolved = await f.resolveSymbolicLinks();
          if (resolved.isNotEmpty && await File(resolved).exists()) {
            return resolved;
          }
        } catch (_) {}
        return f.path;
      }
    } catch (_) {}
    return null;
  }

  @override
  Future<String?> resolveExecutable(AgentEngineKind engine) async {
    if (!engine.isCliEngine || kIsWeb || Platform.isAndroid || Platform.isIOS) {
      return null;
    }
    final baseName = switch (engine) {
      AgentEngineKind.codex => 'codex',
      AgentEngineKind.agy => 'agy',
      _ => '',
    };
    if (baseName.isEmpty) return null;

    if (Platform.isWindows) {
      final env = Platform.environment;
      final localAppData = env['LOCALAPPDATA'] ?? '';
      final appData = env['APPDATA'] ?? '';
      final userProfile = env['USERPROFILE'] ?? '';

      final candidates = <String>[];
      switch (engine) {
        case AgentEngineKind.codex:
          if (localAppData.isNotEmpty) {
            candidates.add(
              p.join(
                localAppData,
                'Programs',
                'OpenAI',
                'Codex',
                'bin',
                'codex.exe',
              ),
            );
          }
          if (userProfile.isNotEmpty) {
            candidates.add(
              p.join(
                userProfile,
                '.codex',
                'packages',
                'standalone',
                'current',
                'bin',
                'codex.exe',
              ),
            );
            final releasesDir = Directory(
              p.join(
                userProfile,
                '.codex',
                'packages',
                'standalone',
                'releases',
              ),
            );
            try {
              if (await releasesDir.exists()) {
                final subDirs = <Directory>[];
                await for (final ent in releasesDir.list(followLinks: false)) {
                  if (ent is Directory) subDirs.add(ent);
                }
                subDirs.sort((a, b) => b.path.compareTo(a.path));
                for (final d in subDirs) {
                  candidates.add(p.join(d.path, 'bin', 'codex.exe'));
                }
              }
            } catch (_) {}
            candidates.add(p.join(userProfile, '.codex', 'bin', 'codex.exe'));
          }
          if (appData.isNotEmpty) {
            candidates.add(p.join(appData, 'npm', 'codex.cmd'));
          }
        case AgentEngineKind.agy:
          if (localAppData.isNotEmpty) {
            candidates.add(p.join(localAppData, 'agy', 'bin', 'agy.exe'));
            candidates.add(
              p.join(localAppData, 'Programs', 'Antigravity', 'bin', 'agy.exe'),
            );
            candidates.add(
              p.join(
                localAppData,
                'Programs',
                'Antigravity',
                'resources',
                'app',
                'bin',
                'agy.exe',
              ),
            );
          }
          if (userProfile.isNotEmpty) {
            candidates.add(p.join(userProfile, '.agy', 'bin', 'agy.exe'));
          }
          if (appData.isNotEmpty) {
            candidates.add(p.join(appData, 'npm', 'agy.cmd'));
          }
        default:
          break;
      }

      for (final cand in candidates) {
        final hit = await _validateCandidateFile(cand);
        if (hit != null) return hit;
      }

      final searchDirs = _collectWindowsSearchDirs();
      for (final ext in const ['.exe', '.cmd', '.bat']) {
        for (final dir in searchDirs) {
          final hit = await _validateCandidateFile(
            p.join(dir, '$baseName$ext'),
          );
          if (hit != null) return hit;
        }
      }

      try {
        final sysRoot = env['SystemRoot'] ?? r'C:\Windows';
        final whereExe = p.join(sysRoot, 'System32', 'where.exe');
        final where = await run(
          await File(whereExe).exists() ? whereExe : 'where.exe',
          [baseName],
        );
        if (where.exitCode == 0) {
          for (final line in const LineSplitter().convert('${where.stdout}')) {
            final clean = line.trim();
            final lower = clean.toLowerCase();
            if (lower.endsWith('.exe') ||
                lower.endsWith('.cmd') ||
                lower.endsWith('.bat')) {
              final hit = await _validateCandidateFile(clean);
              if (hit != null) return hit;
            }
          }
        }
      } catch (_) {}
      return null;
    }

    try {
      final which = await run('which', [baseName]);
      if (which.exitCode == 0) {
        final clean = '${which.stdout}'.trim().split('\n').first.trim();
        if (clean.isNotEmpty && await File(clean).exists()) return clean;
      }
    } catch (_) {}
    return null;
  }
}

@immutable
class CliInvocationSpec {
  const CliInvocationSpec({
    required this.executable,
    required this.arguments,
    required this.workingDirectory,
    required this.environment,
    this.stdinText,
    this.cleanupPaths = const [],
  });

  final String executable;
  final List<String> arguments;
  final String workingDirectory;
  final Map<String, String> environment;
  final String? stdinText;
  final List<String> cleanupPaths;
}

/// Unified desktop official CLI adapter for AGY (Antigravity) & Codex.
///
/// Key guarantees:
/// - Supports multi-account isolation for BOTH AGY (`USERPROFILE`/`HOME`) and Codex (`CODEX_HOME`);
/// - Supports user-controlled file permission mode:
///   - `allowWriteFiles == false` (default): agent CAN read computer files, strictly CANNOT edit/write/delete;
///   - `allowWriteFiles == true`: agent can read & edit files inside workspace/computer as approved;
/// - Uses persistent `codex app-server --stdio` for instant streaming on Codex text chats;
/// - Fast-returns immediately on `turn.completed` / `result` with zero stop-button tail stall.
class CliAgentAdapter {
  CliAgentAdapter({
    required this.appDataDir,
    CliProcessRunner? runner,
    this.workspaceRootProvider,
    this.inactivityTimeout = const Duration(seconds: 180),
    bool? enableCodexAppServer,
  }) : runner = runner ?? const DefaultCliProcessRunner(),
       _enableCodexAppServer =
           enableCodexAppServer ??
           ((runner == null || runner is DefaultCliProcessRunner) &&
               !kIsWeb &&
               (Platform.isWindows || Platform.isMacOS || Platform.isLinux));

  bool get isCodexAppServerEnabled => _enableCodexAppServer;

  final Directory appDataDir;
  final CliProcessRunner runner;
  final String Function()? workspaceRootProvider;
  final Duration inactivityTimeout;
  final bool _enableCodexAppServer;

  CodexAppServerPool? _codexAppServerPool;
  final Map<String, _AgyResumableSession> _agySessions = {};
  final Set<String> _agyServerWarmStarted = {};

  CodexAppServerPool _getCodexAppServerPool() => _codexAppServerPool ??=
      CodexAppServerPool(runner: runner, inactivityTimeout: inactivityTimeout);

  Directory get sandboxDir =>
      Directory(p.join(appDataDir.path, 'agent_sandbox'));

  Directory get promptScratchDir =>
      Directory(p.join(appDataDir.path, 'agent_prompt_tmp'));

  Future<Directory> ensureCleanSandboxDir() async {
    if (!await sandboxDir.exists()) {
      await sandboxDir.create(recursive: true);
    }
    return sandboxDir;
  }

  /// Resolves the working directory for CLI runs.
  /// Prefers the user's active PureNote vault directory (so the agent can read files on
  /// the computer seamlessly) and falls back to the clean sandbox dir if unavailable.
  Future<String> resolveWorkingDirectory() async {
    final configured = (workspaceRootProvider?.call() ?? '').trim();
    if (configured.isNotEmpty) {
      try {
        final dir = Directory(configured);
        if (await dir.exists()) return dir.path;
      } catch (_) {}
    }
    return (await ensureCleanSandboxDir()).path;
  }

  /// Builds isolated environment variables for a given local [account].
  /// - System accounts (`useSystemHome == true`) leave user credentials untouched.
  /// - Isolated AGY accounts set `USERPROFILE` + `HOME` to their dedicated profile dir,
  ///   keeping `LOCALAPPDATA` / `APPDATA` / `SystemRoot` intact so official `agy` works seamlessly.
  /// - Isolated Codex accounts set `CODEX_HOME` to their dedicated profile dir.
  static Future<Map<String, String>> buildAccountEnvironment(
    AgentAccount account,
  ) async {
    final env = <String, String>{};
    if (account.useSystemHome || account.homeDir.trim().isEmpty) {
      return env;
    }
    final home = Directory(account.homeDir.trim());
    await home.create(recursive: true);
    if (account.engine == AgentEngineKind.codex) {
      env['CODEX_HOME'] = home.path;
    } else if (account.engine == AgentEngineKind.agy) {
      env['USERPROFILE'] = home.path;
      env['HOME'] = home.path;
    }
    return env;
  }

  Future<void> prewarmCodex(AgentAccount account) async {
    if (!_enableCodexAppServer || account.engine != AgentEngineKind.codex) {
      return;
    }
    final exe = await runner.resolveExecutable(AgentEngineKind.codex);
    if (exe == null || exe.isEmpty) return;
    final workDir = await resolveWorkingDirectory();
    await _getCodexAppServerPool().prewarm(
      executable: exe,
      account: account,
      workingDirectory: workDir,
    );
  }

  /// Queries official Codex 5-hour & weekly rate limits over the warm app-server.
  Future<List<AgentQuotaWindow>> readCodexRateLimits(
    AgentAccount account,
  ) async {
    if (!_enableCodexAppServer || account.engine != AgentEngineKind.codex) {
      return const [];
    }
    final exe = await runner.resolveExecutable(AgentEngineKind.codex);
    if (exe == null || exe.isEmpty) return const [];
    final workDir = await resolveWorkingDirectory();
    return _getCodexAppServerPool().readRateLimits(
      executable: exe,
      account: account,
      workingDirectory: workDir,
    );
  }

  /// Starts the shared local `agy server` daemon once in the background so
  /// subsequent AGY turns skip cold language-server startup.
  Future<void> prewarmAgy(AgentAccount account) async {
    if (!_enableCodexAppServer || account.engine != AgentEngineKind.agy) {
      return;
    }
    final key =
        '${account.id}::${account.useSystemHome ? 'sys' : account.homeDir}';
    if (!_agyServerWarmStarted.add(key)) return;
    final exe = await runner.resolveExecutable(AgentEngineKind.agy);
    if (exe == null || exe.isEmpty) return;
    try {
      final env = await buildAccountEnvironment(account);
      final sb = await ensureCleanSandboxDir();
      final status = await runner
          .run(
            exe,
            const ['server', 'status'],
            workingDirectory: sb.path,
            environment: env.isEmpty ? null : env,
          )
          .timeout(const Duration(seconds: 6));
      if ('${status.stdout}'.toLowerCase().contains('running')) return;
      await runner
          .run(
            exe,
            const ['server', 'start'],
            workingDirectory: sb.path,
            environment: env.isEmpty ? null : env,
          )
          .timeout(const Duration(seconds: 12));
    } catch (_) {
      // Non-fatal: `agy` falls back cleanly to embedded server when needed.
    }
  }

  Future<void> dispose() async {
    _agySessions.clear();
    await _codexAppServerPool?.dispose();
    _codexAppServerPool = null;
  }

  static List<String> _messageFingerprints(List<AiMessage> msgs) => [
    for (final m in msgs) '${m.role}:${m.content.trim()}',
  ];

  String _agySessionKey({
    required AgentAccount account,
    required String modelArg,
    required bool allowWriteFiles,
    required String systemPrompt,
  }) =>
      '${account.id}|$modelArg|${allowWriteFiles ? 'rw' : 'ro'}|${systemPrompt.hashCode}';

  String? _matchReusableAgyConversationId({
    required String sessionKey,
    required List<AiMessage> messages,
  }) {
    final cached = _agySessions[sessionKey];
    if (cached == null || cached.conversationId.isEmpty) return null;
    if (messages.length < 3 || messages.last.role != 'user') return null;
    final prior = _messageFingerprints(messages.sublist(0, messages.length - 1));
    if (prior.length != cached.fingerprints.length) return null;
    for (var i = 0; i < prior.length; i++) {
      if (prior[i] != cached.fingerprints[i]) return null;
    }
    return cached.conversationId;
  }

  Future<CliInvocationSpec> buildInvocation({
    required String executable,
    required AgentAccount account,
    required AgentModelOption model,
    required List<AiMessage> messages,
    String? systemPrompt,
    AiThinkingLevel? thinkingLevel,
    bool allowWriteFiles = false,
    String? resumeAgyConversationId,
  }) async {
    final workDir = await resolveWorkingDirectory();
    final effectiveLevel = model.resolveThinkingLevel(thinkingLevel);
    final env = await buildAccountEnvironment(account);
    final cleanupPaths = <String>[];

    final effectiveSystem = _buildEffectiveSystemPrompt(
      baseSystemPrompt: systemPrompt,
      model: model,
      effectiveLevel: effectiveLevel,
      allowWriteFiles: allowWriteFiles,
    );

    switch (account.engine) {
      case AgentEngineKind.codex:
        final args = <String>[
          'exec',
          '--json',
          '--ignore-user-config',
          '--ignore-rules',
          '--disable',
          'plugins',
          '--disable',
          'remote_plugin',
          '--disable',
          'apps',
          '--disable',
          'shell_snapshot',
          '--disable',
          'api_key_model_discovery',
          '--sandbox',
          allowWriteFiles ? 'workspace-write' : 'read-only',
          '--skip-git-repo-check',
          '--ephemeral',
          '-C',
          workDir,
          '-m',
          model.resolveCliModelArg(effectiveLevel),
          if (effectiveLevel != null) ...[
            '-c',
            'model_reasoning_effort="${effectiveLevel.wireValue}"',
          ],
          '-c',
          'analytics.enabled=false',
          '-c',
          'check_for_update_on_startup=false',
          if (effectiveSystem.isNotEmpty) ...[
            '-c',
            'developer_instructions=${_encodeTomlString(effectiveSystem)}',
          ],
        ];

        final imgFiles = await _materializeImagesIfAny(messages);
        for (final f in imgFiles) {
          args.addAll(['-i', f.path]);
          cleanupPaths.add(f.path);
        }
        args.add('-');

        return CliInvocationSpec(
          executable: executable,
          arguments: args,
          workingDirectory: workDir,
          environment: env,
          stdinText: _formatConversationOnly(messages),
          cleanupPaths: cleanupPaths,
        );

      case AgentEngineKind.agy:
        final resuming =
            resumeAgyConversationId != null &&
            resumeAgyConversationId.trim().isNotEmpty;
        final fullPrompt = resuming
            ? messages.last.content.trim()
            : _formatTranscriptPrompt(
                systemPrompt: effectiveSystem,
                messages: messages,
                maxChars: 24000,
              );
        final args = <String>[
          '--output-format',
          'stream-json',
          if (resuming) ...['--resume', resumeAgyConversationId.trim()],
          if (!allowWriteFiles) ...[
            '--sandbox',
            '--mode',
            'plan',
          ] else ...[
            '--mode',
            'accept-edits',
          ],
          '--model',
          model.resolveCliModelArg(effectiveLevel),
          if (effectiveLevel != null) ...['--effort', effectiveLevel.wireValue],
          '-p=$fullPrompt',
        ];
        return CliInvocationSpec(
          executable: executable,
          arguments: args,
          workingDirectory: workDir,
          environment: env,
          cleanupPaths: cleanupPaths,
        );

      default:
        throw UnsupportedError('引擎 ${account.engine.code} 不属于 CLI 智能体适配器');
    }
  }

  Future<void> streamChat({
    required AgentAccount account,
    required AgentModelOption model,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    String? systemPrompt,
    AiThinkingLevel? thinkingLevel,
    bool allowWriteFiles = false,
    AiCancelToken? cancelToken,
  }) async {
    final token = cancelToken ?? AiCancelToken();
    if (token.isCancelled) throw const AiRequestCancelled();

    final executable = await runner.resolveExecutable(account.engine);
    if (executable == null || executable.isEmpty) {
      throw StateError(
        '未在电脑上检测到 ${account.engine.label} CLI，请确认已安装后重试。',
      );
    }

    final hasImages = messages.any((m) => m.hasImages);
    if (_enableCodexAppServer &&
        account.engine == AgentEngineKind.codex &&
        !hasImages) {
      var appServerSawContent = false;
      try {
        final workDir = await resolveWorkingDirectory();
        final effectiveLevel = model.resolveThinkingLevel(thinkingLevel);
        final devInstructions = _buildEffectiveSystemPrompt(
          baseSystemPrompt: systemPrompt,
          model: model,
          effectiveLevel: effectiveLevel,
          allowWriteFiles: allowWriteFiles,
        );
        await _getCodexAppServerPool().streamChat(
          executable: executable,
          account: account,
          model: model,
          messages: messages,
          developerInstructions: devInstructions,
          formattedFallbackPrompt: _formatConversationOnly(messages),
          workingDirectory: workDir,
          allowWriteFiles: allowWriteFiles,
          thinkingLevel: effectiveLevel,
          cancelToken: token,
          onDelta: (d) {
            if (d.content.isNotEmpty) appServerSawContent = true;
            onDelta(d);
          },
        );
        return;
      } on AiRequestCancelled {
        rethrow;
      } catch (_) {
        if (appServerSawContent || token.isCancelled) rethrow;
      }
    }

    String? agySessionKey;
    String? resumeAgyConvId;
    if (account.engine == AgentEngineKind.agy && !hasImages) {
      unawaited(prewarmAgy(account));
      final effectiveLevel = model.resolveThinkingLevel(thinkingLevel);
      final effectiveSystem = _buildEffectiveSystemPrompt(
        baseSystemPrompt: systemPrompt,
        model: model,
        effectiveLevel: effectiveLevel,
        allowWriteFiles: allowWriteFiles,
      );
      agySessionKey = _agySessionKey(
        account: account,
        modelArg: model.resolveCliModelArg(effectiveLevel),
        allowWriteFiles: allowWriteFiles,
        systemPrompt: effectiveSystem,
      );
      resumeAgyConvId = _matchReusableAgyConversationId(
        sessionKey: agySessionKey,
        messages: messages,
      );
    }

    Future<void> runSingleShot({String? resumeConvId}) async {
      final spec = await buildInvocation(
        executable: executable,
        account: account,
        model: model,
        messages: messages,
        systemPrompt: systemPrompt,
        thinkingLevel: thinkingLevel,
        allowWriteFiles: allowWriteFiles,
        resumeAgyConversationId: resumeConvId,
      );

      final parser = _createParser(account.engine);
      CliRunningProcess? process;
      var killedByCancel = false;
      var sawOutput = false;
      var sawDone = false;
      final replyBuf = StringBuffer();
      String? parserError;
      final stderrBuf = StringBuffer();

      Future<void> terminateProcess(CliRunningProcess proc) async {
        try {
          proc.kill(ProcessSignal.sigkill);
        } catch (_) {}
        if (Platform.isWindows && proc.pid > 0) {
          try {
            await Process.run('taskkill', ['/PID', '${proc.pid}', '/T', '/F']);
          } catch (_) {}
        }
      }

      try {
        if (token.isCancelled) throw const AiRequestCancelled();
        process = await runner.start(
          spec.executable,
          spec.arguments,
          workingDirectory: spec.workingDirectory,
          environment: spec.environment.isEmpty ? null : spec.environment,
        );

        final activeProcess = process;
        unawaited(
          token.whenCancelled.then((_) {
            killedByCancel = true;
            unawaited(terminateProcess(activeProcess));
          }),
        );

        if (spec.stdinText != null) {
          activeProcess.stdin.add(utf8.encode(spec.stdinText!));
          await activeProcess.stdin.flush();
        }
        try {
          await activeProcess.stdin.close();
        } catch (_) {}

        final stderrFuture = activeProcess.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .forEach((chunk) {
              if (stderrBuf.length < 16 * 1024) {
                stderrBuf.write(chunk);
              }
            });

        void consumeParsed(CliParsedLineResult res) {
          if (res.errorMessage != null && res.errorMessage!.isNotEmpty) {
            parserError = res.errorMessage;
          }
          for (final delta in res.deltas) {
            if (delta.content.isNotEmpty) {
              sawOutput = true;
              replyBuf.write(delta.content);
            }
            if (delta.reasoning.isNotEmpty) {
              sawOutput = true;
            }
            if (delta.done) sawDone = true;
            onDelta(delta);
          }
        }

        final lineStream = activeProcess.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .timeout(inactivityTimeout);

        await for (final line in lineStream) {
          if (token.isCancelled) {
            killedByCancel = true;
            await terminateProcess(activeProcess);
            throw const AiRequestCancelled();
          }
          consumeParsed(parser.parseLine(line));
          if (sawDone && sawOutput) {
            break;
          }
        }

        if (token.isCancelled || killedByCancel) {
          throw const AiRequestCancelled();
        }

        void rememberAgySessionIfApplicable() {
          if (agySessionKey != null && parser is AgyStreamJsonParser) {
            final cid = parser.conversationId;
            if (cid != null && cid.isNotEmpty) {
              _agySessions[agySessionKey] = _AgyResumableSession(
                conversationId: cid,
                fingerprints: [
                  ..._messageFingerprints(messages),
                  'assistant:${replyBuf.toString().trim()}',
                ],
              );
            }
          }
        }

        if (sawDone && sawOutput) {
          rememberAgySessionIfApplicable();
          unawaited(() async {
            try {
              await activeProcess.exitCode.timeout(
                const Duration(seconds: 2),
                onTimeout: () {
                  unawaited(terminateProcess(activeProcess));
                  return 0;
                },
              );
            } catch (_) {}
          }());
          return;
        }

        await stderrFuture.catchError((_) {});
        final exitCode = await activeProcess.exitCode.timeout(
          const Duration(seconds: 15),
          onTimeout: () {
            unawaited(terminateProcess(activeProcess));
            return -1;
          },
        );

        if (token.isCancelled || killedByCancel) {
          throw const AiRequestCancelled();
        }

        if (parserError != null && !sawOutput) {
          throw StateError(_sanitizeCliError(account.engine, parserError!));
        }

        if (exitCode != 0 && !sawOutput) {
          final errText = stderrBuf.toString().trim();
          throw StateError(
            _sanitizeCliError(
              account.engine,
              errText.isNotEmpty
                  ? errText
                  : '${account.engine.label} 进程异常退出 (code=$exitCode)',
            ),
          );
        }

        if (!sawDone) {
          consumeParsed(parser.finish());
        }
        if (!sawDone && sawOutput) {
          onDelta(const ChatDelta(done: true, finishReason: 'stop'));
        }
        if (!sawOutput) {
          final errText = stderrBuf.toString().trim();
          throw StateError(
            _sanitizeCliError(
              account.engine,
              errText.isNotEmpty
                  ? errText
                  : '${account.engine.label} 未返回有效内容，请检查账号登录状态后重试。',
            ),
          );
        }
        rememberAgySessionIfApplicable();
      } on TimeoutException {
        if (process != null) {
          await terminateProcess(process);
        }
        throw StateError('${account.engine.label} 响应超时，请稍后重试或降低思考程度。');
      } catch (err) {
        if (token.isCancelled || killedByCancel) {
          throw const AiRequestCancelled();
        }
        rethrow;
      } finally {
        for (final path in spec.cleanupPaths) {
          try {
            final f = File(path);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
      }
    }

    if (resumeAgyConvId != null && agySessionKey != null) {
      try {
        await runSingleShot(resumeConvId: resumeAgyConvId);
        return;
      } on AiRequestCancelled {
        _agySessions.remove(agySessionKey);
        rethrow;
      } catch (_) {
        _agySessions.remove(agySessionKey);
      }
    }
    await runSingleShot();
  }

  CliStreamLineParser _createParser(AgentEngineKind engine) => switch (engine) {
    AgentEngineKind.codex => CodexJsonlParser(),
    AgentEngineKind.agy => AgyStreamJsonParser(),
    _ => throw UnsupportedError('不支持的 CLI 引擎: ${engine.code}'),
  };

  Future<List<File>> _materializeImagesIfAny(List<AiMessage> messages) async {
    final files = <File>[];
    var idx = 0;
    for (final m in messages) {
      for (final dataUrl in m.allImageDataUrls) {
        final comma = dataUrl.indexOf(',');
        if (comma < 0) continue;
        final header = dataUrl.substring(0, comma).toLowerCase();
        final ext = header.contains('png')
            ? 'png'
            : (header.contains('webp') ? 'webp' : 'jpg');
        try {
          final bytes = base64Decode(dataUrl.substring(comma + 1));
          await promptScratchDir.create(recursive: true);
          final file = File(
            p.join(
              promptScratchDir.path,
              'img_${DateTime.now().microsecondsSinceEpoch}_${idx++}.$ext',
            ),
          );
          await file.writeAsBytes(bytes, flush: true);
          files.add(file);
        } catch (_) {}
      }
    }
    return files;
  }

  static String _encodeTomlString(String value) {
    final escaped = value
        .replaceAll(r'\', r'\\')
        .replaceAll('"', r'\"')
        .replaceAll('\r', '')
        .replaceAll('\n', r'\n');
    return '"$escaped"';
  }

  static String _buildEffectiveSystemPrompt({
    required String? baseSystemPrompt,
    required AgentModelOption model,
    required AiThinkingLevel? effectiveLevel,
    required bool allowWriteFiles,
  }) {
    final buf = StringBuffer();
    final effortDesc = effectiveLevel != null
        ? '，思考程度：${effectiveLevel.label(zh: true)} (${effectiveLevel.wireValue})'
        : '';
    buf.writeln(
      '当前运行模型为 ${model.displayName}（ID: ${model.slug}$effortDesc）。',
    );
    if (!allowWriteFiles) {
      buf.writeln(
        '【权限模式：只读】你可以读取电脑上的文件以回答问题，但严禁创建、修改、覆盖或删除任何本地文件，也不得执行改变文件系统的写操作命令。',
      );
    } else {
      buf.writeln(
        '【权限模式：允许读写】用户已显式开启文件修改权限，可按用户指令读取和修改电脑上的相关文件。',
      );
    }
    final cleanBase = (baseSystemPrompt ?? '').trim();
    if (cleanBase.isNotEmpty) {
      buf.writeln();
      buf.writeln(cleanBase);
    }
    return buf.toString().trim();
  }

  static String _formatConversationOnly(
    List<AiMessage> messages, {
    int? maxChars,
  }) {
    if (messages.isEmpty) return '';
    if (messages.length == 1 && messages.first.role == 'user') {
      final single = messages.first.content.trim();
      if (maxChars != null && single.length > maxChars) {
        return single.substring(0, maxChars);
      }
      return single;
    }

    final latest = messages.last.content.trim();
    final historyParts = <String>[];
    for (var i = 0; i < messages.length - 1; i++) {
      final m = messages[i];
      final roleLabel = m.role == 'assistant' ? '助手' : '用户';
      final content = m.content.trim();
      if (content.isEmpty) continue;
      final clipped = content.length > 1000
          ? '${content.substring(0, 1000)}…'
          : content;
      historyParts.add('[$roleLabel] $clipped');
    }

    final buf = StringBuffer();
    if (historyParts.isNotEmpty) {
      buf.writeln('【近期对话上下文】');
      for (final h in historyParts) {
        buf.writeln(h);
      }
      buf.writeln();
    }
    buf.writeln('【当前问题】');
    buf.write(latest);

    final full = buf.toString().trim();
    if (maxChars == null || full.length <= maxChars) return full;

    if (latest.length >= maxChars - 32) {
      return latest.substring(0, maxChars);
    }
    final remainingForHistory = maxChars - latest.length - 32;
    final trimmedHistory = historyParts.join('\n');
    final slice = trimmedHistory.length > remainingForHistory
        ? trimmedHistory.substring(trimmedHistory.length - remainingForHistory)
        : trimmedHistory;
    return '【近期对话上下文】\n$slice\n\n【当前问题】\n$latest';
  }

  static String _formatTranscriptPrompt({
    required String systemPrompt,
    required List<AiMessage> messages,
    int? maxChars,
  }) {
    final sys = systemPrompt.trim();
    final convBudget = maxChars == null
        ? null
        : (maxChars - sys.length - 64).clamp(1000, maxChars);
    final conv = _formatConversationOnly(messages, maxChars: convBudget);
    if (sys.isEmpty) return conv;
    return '$sys\n\n$conv';
  }

  static String _sanitizeCliError(AgentEngineKind engine, String raw) {
    final clean = CliModelDiscoveryParser.stripAnsi(raw).trim();
    final lower = clean.toLowerCase();
    if (lower.contains('not signed in') ||
        lower.contains('not logged in') ||
        lower.contains('unauthorized')) {
      return '${engine.label} 尚未登录或授权已过期，请在设置中重新登录。';
    }
    if (lower.contains('quota') ||
        lower.contains('rate limit') ||
        lower.contains('429')) {
      return '${engine.label} 当前账号额度已用尽或触发限流，可切换其他账号或稍后重试。';
    }
    final firstLine = const LineSplitter()
        .convert(clean)
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => clean);
    return firstLine.length > 180
        ? '${firstLine.substring(0, 180)}…'
        : firstLine;
  }
}

class _AgyResumableSession {
  const _AgyResumableSession({
    required this.conversationId,
    required this.fingerprints,
  });

  final String conversationId;
  final List<String> fingerprints;
}
