import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../deepseek_client.dart';
import '../local_llm/llm_model_registry.dart';
import '../sse.dart';
import 'agent_models.dart';
import 'cli_agent_adapter.dart';

/// Fast lean arguments for persistent `codex app-server --stdio` JSON-RPC 2.0 pool.
/// Disables heavy coding plugins and startup telemetry so warm turns stream token-by-token
/// in ~1.5-2s with zero exit tail stall.
const List<String> kCodexAppServerLeanArgs = <String>[
  'app-server',
  '--stdio',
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
  '-c',
  'analytics.enabled=false',
  '-c',
  'check_for_update_on_startup=false',
];

/// Account-scoped warm `codex app-server --stdio` pool supporting both read-only
/// and workspace-write sandbox modes cleanly.
class CodexAppServerPool {
  CodexAppServerPool({
    required this.runner,
    this.idleTimeout = const Duration(minutes: 8),
    this.inactivityTimeout = const Duration(seconds: 95),
    this.rpcHandshakeTimeout = const Duration(seconds: 20),
  });

  final CliProcessRunner runner;
  final Duration idleTimeout;
  final Duration inactivityTimeout;
  final Duration rpcHandshakeTimeout;

  final Map<String, _CodexAppServerSession> _sessions = {};
  bool _disposed = false;

  Future<void> prewarm({
    required String executable,
    required AgentAccount account,
    required String workingDirectory,
  }) async {
    if (_disposed || account.engine != AgentEngineKind.codex) return;
    final session = _getOrCreateSession(
      executable: executable,
      account: account,
      workingDirectory: workingDirectory,
    );
    try {
      await session.ensureInitialized();
    } catch (_) {
      // Prewarm failure is silent; actual chat retries or falls back to `codex exec`.
    }
  }

  Future<List<AgentQuotaWindow>> readRateLimits({
    required String executable,
    required AgentAccount account,
    required String workingDirectory,
  }) async {
    if (_disposed || account.engine != AgentEngineKind.codex) {
      return const [];
    }
    final session = _getOrCreateSession(
      executable: executable,
      account: account,
      workingDirectory: workingDirectory,
    );
    try {
      return await session.readRateLimits();
    } catch (_) {
      return const [];
    }
  }

  Future<void> streamChat({
    required String executable,
    required AgentAccount account,
    required AgentModelOption model,
    required List<AiMessage> messages,
    required String developerInstructions,
    required String formattedFallbackPrompt,
    required String workingDirectory,
    required bool allowWriteFiles,
    required void Function(ChatDelta delta) onDelta,
    AiThinkingLevel? thinkingLevel,
    AiCancelToken? cancelToken,
  }) async {
    if (_disposed) {
      throw StateError('CodexAppServerPool 已释放');
    }
    final session = _getOrCreateSession(
      executable: executable,
      account: account,
      workingDirectory: workingDirectory,
    );
    await session.streamTurn(
      model: model,
      messages: messages,
      developerInstructions: developerInstructions,
      formattedFallbackPrompt: formattedFallbackPrompt,
      workingDirectory: workingDirectory,
      allowWriteFiles: allowWriteFiles,
      thinkingLevel: thinkingLevel,
      onDelta: onDelta,
      cancelToken: cancelToken,
    );
  }

  _CodexAppServerSession _getOrCreateSession({
    required String executable,
    required AgentAccount account,
    required String workingDirectory,
  }) {
    final key =
        '${account.id}::${account.useSystemHome ? 'sys' : account.homeDir}';
    final existing = _sessions[key];
    if (existing != null &&
        !existing.isDisposed &&
        existing.executable == executable) {
      return existing;
    }
    if (existing != null) {
      unawaited(existing.close());
    }
    final env = <String, String>{};
    if (!account.useSystemHome && account.homeDir.trim().isNotEmpty) {
      env['CODEX_HOME'] = account.homeDir.trim();
    }
    final created = _CodexAppServerSession(
      runner: runner,
      executable: executable,
      workingDirectory: workingDirectory,
      environment: env,
      idleTimeout: idleTimeout,
      inactivityTimeout: inactivityTimeout,
      rpcHandshakeTimeout: rpcHandshakeTimeout,
    );
    _sessions[key] = created;
    return created;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final all = _sessions.values.toList(growable: false);
    _sessions.clear();
    for (final s in all) {
      await s.close();
    }
  }
}

class _CodexAppServerSession {
  _CodexAppServerSession({
    required this.runner,
    required this.executable,
    required this.workingDirectory,
    required this.environment,
    required this.idleTimeout,
    required this.inactivityTimeout,
    required this.rpcHandshakeTimeout,
  });

  final CliProcessRunner runner;
  final String executable;
  final String workingDirectory;
  final Map<String, String> environment;
  final Duration idleTimeout;
  final Duration inactivityTimeout;
  final Duration rpcHandshakeTimeout;

  CliRunningProcess? _proc;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  final StringBuffer _stderrTail = StringBuffer();

  bool _initialized = false;
  bool _disposed = false;
  bool get isDisposed => _disposed;

  int _nextRpcId = 1;
  final Map<int, Completer<Map<String, dynamic>>> _pendingRpcs = {};
  void Function(Map<String, dynamic> notification)? _activeNotificationHandler;

  Future<void> _serialChain = Future<void>.value();
  Timer? _idleTimer;

  String? _cachedThreadId;
  String? _cachedModelSlug;
  String? _cachedDevInstructions;
  String? _cachedSandboxMode;
  String? _cachedCwd;
  List<String> _cachedTranscriptFingerprints = const [];

  void _touchIdleTimer() {
    _idleTimer?.cancel();
    if (_disposed || _proc == null) return;
    _idleTimer = Timer(idleTimeout, () {
      if (_activeNotificationHandler == null && _pendingRpcs.isEmpty) {
        unawaited(_resetProcess());
      }
    });
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _serialChain = _serialChain
        .catchError((_) {})
        .then((_) async {
          try {
            final res = await action();
            if (!completer.isCompleted) completer.complete(res);
          } catch (e, st) {
            if (!completer.isCompleted) completer.completeError(e, st);
          }
        });
    return completer.future;
  }

  Future<void> ensureInitialized() => _enqueue(() => _ensureInitializedLocked());

  Future<List<AgentQuotaWindow>> readRateLimits() => _enqueue(() async {
    await _ensureInitializedLocked();
    final resp = await _sendRpcLocked(
      'account/rateLimits/read',
      const <String, dynamic>{},
      timeout: const Duration(seconds: 10),
    );
    final result = resp['result'];
    if (result is! Map) return const [];
    final rl = result['rateLimits'];
    if (rl is! Map) return const [];
    final out = <AgentQuotaWindow>[];
    void parseWindow(Object? raw, String fallbackLabel) {
      if (raw is! Map) return;
      final used = (raw['usedPercent'] as num?)?.round();
      if (used == null) return;
      final remaining = (100 - used).clamp(0, 100);
      final mins = (raw['windowDurationMins'] as num?)?.toInt() ?? 0;
      final label = mins > 0 && mins <= 360
          ? 'Five Hour Limit Remaining'
          : (mins >= 5000 ? 'Weekly Limit Remaining' : fallbackLabel);
      DateTime? resetsAt;
      final resetSec = (raw['resetsAt'] as num?)?.toInt();
      if (resetSec != null && resetSec > 0) {
        resetsAt = DateTime.fromMillisecondsSinceEpoch(
          resetSec * 1000,
          isUtc: true,
        );
      }
      out.add(
        AgentQuotaWindow(
          group: 'Codex',
          label: label,
          remainingPercent: remaining,
          resetsAt: resetsAt,
        ),
      );
    }

    parseWindow(rl['primary'], 'Five Hour Limit Remaining');
    parseWindow(rl['secondary'], 'Weekly Limit Remaining');
    _touchIdleTimer();
    return out;
  });

  Future<void> _ensureInitializedLocked() async {
    if (_disposed) throw StateError('Codex app-server 会话已关闭');
    if (_proc != null && _initialized) {
      _touchIdleTimer();
      return;
    }
    await _resetProcess();
    if (environment.containsKey('CODEX_HOME')) {
      await Directory(environment['CODEX_HOME']!).create(recursive: true);
    }
    final proc = await runner.start(
      executable,
      kCodexAppServerLeanArgs,
      workingDirectory: workingDirectory,
      environment: environment.isEmpty ? null : environment,
    );
    _proc = proc;
    _stderrTail.clear();

    _stderrSub = proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen((chunk) {
          if (_stderrTail.length < 4096) {
            _stderrTail.write(chunk);
          }
        });

    _stdoutSub = proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          _handleStdoutLine,
          onDone: () => _handleProcessUnexpectedEnd('Codex 常驻进程已结束'),
          onError: (Object err) => _handleProcessUnexpectedEnd('$err'),
        );

    unawaited(
      proc.exitCode.then((code) {
        if (_proc == proc) {
          _handleProcessUnexpectedEnd('Codex 常驻进程退出 (code=$code)');
        }
      }),
    );

    final initResp = await _sendRpcLocked(
      'initialize',
      const {
        'clientInfo': {'name': 'purenote', 'version': '1.0.0'},
      },
      timeout: rpcHandshakeTimeout,
    );
    if (initResp.containsKey('error')) {
      await _resetProcess();
      throw StateError('Codex app-server 初始化失败: ${initResp['error']}');
    }
    _initialized = true;
    _touchIdleTimer();
  }

  void _handleStdoutLine(String rawLine) {
    final line = rawLine.trim();
    if (line.isEmpty || !line.startsWith('{')) return;
    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map) return;
      msg = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }

    final rawId = msg['id'];
    if (rawId is int && _pendingRpcs.containsKey(rawId)) {
      final c = _pendingRpcs.remove(rawId);
      if (c != null && !c.isCompleted) {
        c.complete(msg);
      }
      return;
    }

    if (msg['method'] is String) {
      _activeNotificationHandler?.call(msg);
    }
  }

  void _handleProcessUnexpectedEnd(String reason) {
    _initialized = false;
    _cachedThreadId = null;
    _cachedTranscriptFingerprints = const [];
    final pending = _pendingRpcs.values.toList(growable: false);
    _pendingRpcs.clear();
    for (final c in pending) {
      if (!c.isCompleted) {
        c.completeError(StateError(reason));
      }
    }
    _activeNotificationHandler?.call({
      'method': '_internal/process_ended',
      'params': {'reason': reason},
    });
  }

  Future<Map<String, dynamic>> _sendRpcLocked(
    String method,
    Map<String, dynamic> params, {
    required Duration timeout,
  }) async {
    final proc = _proc;
    if (proc == null) throw StateError('Codex 常驻进程未运行');
    final id = _nextRpcId++;
    final completer = Completer<Map<String, dynamic>>();
    _pendingRpcs[id] = completer;

    final payload = jsonEncode({
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    });
    proc.stdin.add(utf8.encode('$payload\n'));
    await proc.stdin.flush();

    try {
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      _pendingRpcs.remove(id);
      throw TimeoutException('Codex RPC $method 超时');
    }
  }

  void _sendRpcFireAndForget(String method, Map<String, dynamic> params) {
    final proc = _proc;
    if (proc == null) return;
    final id = _nextRpcId++;
    try {
      final payload = jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      });
      proc.stdin.add(utf8.encode('$payload\n'));
      unawaited(proc.stdin.flush().catchError((_) {}));
    } catch (_) {}
  }

  static List<String> _fingerprintsOf(List<AiMessage> msgs) => [
    for (final m in msgs) '${m.role}:${m.content.trim()}',
  ];

  bool _canReuseCachedThread({
    required String modelSlug,
    required String developerInstructions,
    required String sandboxMode,
    required String cwd,
    required List<AiMessage> messages,
  }) {
    if (_cachedThreadId == null || _cachedThreadId!.isEmpty) return false;
    if (_cachedModelSlug != modelSlug) return false;
    if (_cachedDevInstructions != developerInstructions) return false;
    if (_cachedSandboxMode != sandboxMode) return false;
    if (_cachedCwd != cwd) return false;
    if (messages.length < 3 || messages.last.role != 'user') return false;
    if (_cachedTranscriptFingerprints.isEmpty) return false;
    final prior = _fingerprintsOf(messages.sublist(0, messages.length - 1));
    if (prior.length != _cachedTranscriptFingerprints.length) return false;
    for (var i = 0; i < prior.length; i++) {
      if (prior[i] != _cachedTranscriptFingerprints[i]) return false;
    }
    return true;
  }

  Future<void> streamTurn({
    required AgentModelOption model,
    required List<AiMessage> messages,
    required String developerInstructions,
    required String formattedFallbackPrompt,
    required String workingDirectory,
    required bool allowWriteFiles,
    required void Function(ChatDelta delta) onDelta,
    AiThinkingLevel? thinkingLevel,
    AiCancelToken? cancelToken,
  }) {
    return _enqueue(() async {
      final token = cancelToken ?? AiCancelToken();
      if (token.isCancelled) throw const AiRequestCancelled();

      await _ensureInitializedLocked();
      if (token.isCancelled) throw const AiRequestCancelled();

      final effectiveLevel = model.resolveThinkingLevel(thinkingLevel);
      final modelSlug = model.resolveCliModelArg(effectiveLevel);
      final sandboxMode = allowWriteFiles ? 'workspace-write' : 'read-only';

      String threadId;
      String turnPromptText;
      final reused = _canReuseCachedThread(
        modelSlug: modelSlug,
        developerInstructions: developerInstructions,
        sandboxMode: sandboxMode,
        cwd: workingDirectory,
        messages: messages,
      );

      if (reused) {
        threadId = _cachedThreadId!;
        turnPromptText = messages.last.content.trim();
      } else {
        final threadResp = await _sendRpcLocked(
          'thread/start',
          {
            'model': modelSlug,
            'cwd': workingDirectory,
            'approvalPolicy': 'never',
            'sandbox': sandboxMode,
            'ephemeral': true,
            if (developerInstructions.isNotEmpty)
              'developerInstructions': developerInstructions,
          },
          timeout: rpcHandshakeTimeout,
        );
        if (threadResp.containsKey('error')) {
          throw StateError('Codex 创建对话线程失败: ${threadResp['error']}');
        }
        final result = threadResp['result'];
        final resolvedTid = result is Map
            ? ((result['thread'] is Map ? result['thread']['id'] : null) ??
                      result['threadId'] ??
                      result['id'])
                  ?.toString()
            : null;
        if (resolvedTid == null || resolvedTid.isEmpty) {
          throw StateError('Codex thread/start 未返回有效 threadId');
        }
        threadId = resolvedTid;
        turnPromptText = formattedFallbackPrompt;
      }

      if (token.isCancelled) throw const AiRequestCancelled();

      final turnDone = Completer<void>();
      final replyBuf = StringBuffer();
      var sawOutput = false;
      String? activeTurnId;
      Map<String, dynamic>? latestUsage;
      Timer? watchdog;

      void resetWatchdog() {
        watchdog?.cancel();
        watchdog = Timer(inactivityTimeout, () {
          if (!turnDone.isCompleted) {
            turnDone.completeError(TimeoutException('Codex 常驻流式响应超时'));
          }
        });
      }

      resetWatchdog();

      _activeNotificationHandler = (msg) {
        final method = '${msg['method'] ?? ''}';
        final params = msg['params'] is Map
            ? Map<String, dynamic>.from(msg['params'] as Map)
            : const <String, dynamic>{};

        if (method == '_internal/process_ended') {
          if (!turnDone.isCompleted) {
            turnDone.completeError(
              StateError('${params['reason'] ?? 'Codex 常驻进程异常退出'}'),
            );
          }
          return;
        }

        final evThreadId = params['threadId']?.toString();
        if (evThreadId != null &&
            evThreadId.isNotEmpty &&
            evThreadId != threadId) {
          return;
        }

        resetWatchdog();

        if (method == 'turn/started') {
          final t = params['turn'];
          if (t is Map && t['id'] != null) {
            activeTurnId = '${t['id']}';
          }
          return;
        }

        if (method == 'item/agentMessage/delta') {
          final deltaText = '${params['delta'] ?? ''}';
          if (deltaText.isNotEmpty) {
            sawOutput = true;
            replyBuf.write(deltaText);
            onDelta(ChatDelta(content: deltaText));
          }
          return;
        }

        if (method == 'item/reasoning/summaryTextDelta' ||
            method == 'item/reasoning/textDelta') {
          final deltaText = '${params['delta'] ?? ''}';
          if (deltaText.isNotEmpty) {
            onDelta(ChatDelta(reasoning: deltaText));
          }
          return;
        }

        if (method == 'item/completed') {
          final item = params['item'];
          if (item is Map &&
              '${item['type'] ?? ''}'.toLowerCase() == 'agentmessage' &&
              !sawOutput) {
            final text = '${item['text'] ?? ''}';
            if (text.isNotEmpty) {
              sawOutput = true;
              replyBuf.write(text);
              onDelta(ChatDelta(content: text));
            }
          }
          return;
        }

        if (method == 'thread/tokenUsage/updated') {
          final u = params['tokenUsage'];
          final last = u is Map ? (u['last'] ?? u['total']) : null;
          final ctxWindow = u is Map
              ? ((u['modelContextWindow'] as num?)?.toInt() ??
                    (u['contextWindow'] as num?)?.toInt() ??
                    0)
              : 0;
          if (last is Map) {
            final inp = (last['inputTokens'] as num?)?.toInt() ?? 0;
            final out = (last['outputTokens'] as num?)?.toInt() ?? 0;
            final cached =
                (last['cachedInputTokens'] as num?)?.toInt() ??
                (last['cached_input_tokens'] as num?)?.toInt() ??
                0;
            final tot = (last['totalTokens'] as num?)?.toInt() ?? (inp + out);
            latestUsage = {
              'input': inp,
              'output': out,
              'total': tot,
              'cached': cached,
              'contextTokens': inp,
              if (ctxWindow > 0) 'contextWindow': ctxWindow,
            };
          }
          return;
        }

        if (method == 'turn/completed') {
          final turn = params['turn'];
          final status = turn is Map ? '${turn['status'] ?? ''}' : '';
          if (status == 'failed' || status == 'error') {
            final err = turn is Map ? turn['error'] : null;
            final errMsg = err is Map
                ? '${err['message'] ?? err}'
                : '${err ?? 'Codex 执行失败'}';
            if (!turnDone.isCompleted) {
              turnDone.completeError(StateError(errMsg));
            }
            return;
          }
          if (!turnDone.isCompleted) {
            turnDone.complete();
          }
        }
      };

      unawaited(
        token.whenCancelled.then((_) {
          if (activeTurnId != null && activeTurnId!.isNotEmpty) {
            _sendRpcFireAndForget('turn/interrupt', {
              'threadId': threadId,
              'turnId': activeTurnId,
            });
          }
          if (!turnDone.isCompleted) {
            turnDone.completeError(const AiRequestCancelled());
          }
        }),
      );

      try {
        final startResp = await _sendRpcLocked(
          'turn/start',
          {
            'threadId': threadId,
            'model': modelSlug,
            if (effectiveLevel != null) 'effort': effectiveLevel.wireValue,
            'input': [
              {'type': 'text', 'text': turnPromptText},
            ],
          },
          timeout: rpcHandshakeTimeout,
        );
        if (startResp.containsKey('error')) {
          throw StateError('Codex turn/start 失败: ${startResp['error']}');
        }
        final res = startResp['result'];
        if (res is Map && res['turn'] is Map && res['turn']['id'] != null) {
          activeTurnId ??= '${res['turn']['id']}';
        }

        await turnDone.future;

        if (!sawOutput) {
          throw StateError('Codex 未返回有效内容');
        }
        onDelta(
          ChatDelta(done: true, finishReason: 'stop', usage: latestUsage),
        );

        _cachedThreadId = threadId;
        _cachedModelSlug = modelSlug;
        _cachedDevInstructions = developerInstructions;
        _cachedSandboxMode = sandboxMode;
        _cachedCwd = workingDirectory;
        _cachedTranscriptFingerprints = [
          ..._fingerprintsOf(messages),
          'assistant:${replyBuf.toString().trim()}',
        ];
        _touchIdleTimer();
      } on AiRequestCancelled {
        _cachedThreadId = null;
        _cachedTranscriptFingerprints = const [];
        rethrow;
      } catch (_) {
        _cachedThreadId = null;
        _cachedTranscriptFingerprints = const [];
        if (!sawOutput) {
          await _resetProcess();
        }
        rethrow;
      } finally {
        watchdog?.cancel();
        _activeNotificationHandler = null;
      }
    });
  }

  Future<void> _resetProcess() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    _initialized = false;
    _cachedThreadId = null;
    _cachedTranscriptFingerprints = const [];

    final subOut = _stdoutSub;
    final subErr = _stderrSub;
    _stdoutSub = null;
    _stderrSub = null;
    unawaited(subOut?.cancel().catchError((_) {}) ?? Future<void>.value());
    unawaited(subErr?.cancel().catchError((_) {}) ?? Future<void>.value());

    final proc = _proc;
    _proc = null;
    if (proc != null) {
      try {
        proc.kill(ProcessSignal.sigkill);
      } catch (_) {}
      if (Platform.isWindows && proc.pid > 0) {
        try {
          await Process.run('taskkill', ['/PID', '${proc.pid}', '/T', '/F']);
        } catch (_) {}
      }
    }
  }

  Future<void> close() async {
    _disposed = true;
    await _resetProcess();
  }
}
