import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../sync/tsnet_service.dart';
import '../deepseek_client.dart';
import '../local_llm/llm_model_registry.dart';
import 'agent_account_manager.dart';
import 'agent_models.dart';
import 'remote_agent_bridge_client.dart';

/// Lightweight desktop HTTP + SSE host server serving local AGY & Codex agents
/// to mobile PureNote over Tailscale (`tsnet`) or paired LAN.
///
/// Security model:
/// 1. Same-Tailnet zero-config auth: strictly requires loopback connection (forwarded
///    inside userspace WireGuard by `tsnet`), no browser `Origin` CSRF header,
///    online `tsnet` node, and verified peer IP membership in `tsnet.status.peers`.
/// 2. Direct LAN / manual pairing auth: constant-time `Authorization: Bearer <token>`
///    verified against the DPAPI-encrypted bridge token.
/// 3. File write permission gate: controlled exclusively by desktop `allowWriteFilesProvider`
///    (default `false` = read-only). Remote callers can restrict to read-only, never escalate.
class DesktopAgentBridgeServer {
  DesktopAgentBridgeServer({
    required this.accountManager,
    this.isEnabledProvider,
    this.allowWriteFilesProvider,
    this.preferredPort = defaultPort,
  });

  static const int defaultPort = 47891;

  final AgentAccountManager accountManager;
  final bool Function()? isEnabledProvider;
  final bool Function()? allowWriteFilesProvider;
  final int preferredPort;

  HttpServer? _server;
  bool _exposedOnTsnet = false;
  int? _boundPort;
  final Map<String, AiCancelToken> _activeRequests = {};

  bool get isRunning => _server != null;
  int get port => _boundPort ?? preferredPort;
  bool get isExposedOnTsnet => _exposedOnTsnet;
  int get activeRequestCount => _activeRequests.length;
  bool get isEnabled => isEnabledProvider?.call() ?? true;
  bool get allowWriteFiles => allowWriteFilesProvider?.call() ?? false;

  Future<bool> start({bool bindAnyAddress = true}) async {
    if (_server != null) {
      ensureTsnetExposed();
      return true;
    }
    final bindAddr = bindAnyAddress
        ? InternetAddress.anyIPv4
        : InternetAddress.loopbackIPv4;
    try {
      _server = await HttpServer.bind(bindAddr, preferredPort, shared: true);
    } catch (_) {
      try {
        _server = await HttpServer.bind(bindAddr, 0, shared: true);
      } catch (_) {
        return false;
      }
    }
    _boundPort = _server!.port;
    _server!.listen(
      (req) => unawaited(_handleRequest(req)),
      onError: (Object _) {},
    );
    ensureTsnetExposed();
    return true;
  }

  /// Exposes the bound local HTTP server on Tailscale `tsnet` port [defaultPort]
  /// whenever `tsnet` is online. Safe to call repeatedly (idempotent).
  bool ensureTsnetExposed() {
    final bound = _boundPort;
    if (_server == null || bound == null) return false;
    final ts = accountManager.tsnet;
    if (!ts.isOnline) {
      _exposedOnTsnet = false;
      return false;
    }
    if (_exposedOnTsnet && ts.status.activeForwards.contains(defaultPort)) {
      return true;
    }
    final ok = ts.exposeLocalHttpServer(
      tsPort: defaultPort,
      localHttpPort: bound,
    );
    _exposedOnTsnet = ok;
    return ok;
  }

  void cancelAllActiveRequests() {
    for (final token in _activeRequests.values.toList()) {
      token.cancel();
    }
    _activeRequests.clear();
  }

  Future<void> stop() async {
    cancelAllActiveRequests();
    if (_exposedOnTsnet) {
      try {
        accountManager.tsnet.stopExposedServer(defaultPort);
      } catch (_) {}
      _exposedOnTsnet = false;
    }
    final srv = _server;
    _server = null;
    _boundPort = null;
    if (srv != null) {
      try {
        await srv.close(force: true);
      } catch (_) {}
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      final path = req.uri.path;
      if (!path.startsWith('/v1/agents/')) {
        await _sendError(req.response, HttpStatus.notFound, '未知路径');
        return;
      }

      if (!isEnabled) {
        await _sendError(
          req.response,
          HttpStatus.serviceUnavailable,
          '电脑端尚未开启远程智能体连接。',
        );
        return;
      }

      final expectedToken = await accountManager.readBridgeServerToken();
      if (!_isAuthorizedRequest(req, expectedToken)) {
        await _sendError(
          req.response,
          HttpStatus.unauthorized,
          '鉴权失败，请确认处于同一 Tailscale 网络或核对配对码。',
        );
        return;
      }

      if (req.method == 'GET' && path == '/v1/agents/health') {
        await _sendJson(req.response, {
          'ok': true,
          'service': 'PureNote Agent Bridge',
          'hostname': Platform.localHostname,
          'allowWriteFiles': allowWriteFiles,
        });
        return;
      }
      if (req.method == 'GET' && path == '/v1/agents/catalog') {
        final catalog = accountManager.buildPublicBridgeCatalog(
          allowWriteFiles: allowWriteFiles,
        );
        await _sendJson(req.response, catalog);
        return;
      }
      if (req.method == 'POST' && path == '/v1/agents/chat') {
        await _handleChatSse(req);
        return;
      }
      if (req.method == 'POST' && path == '/v1/agents/cancel') {
        await _handleCancel(req);
        return;
      }

      await _sendError(req.response, HttpStatus.notFound, '未知的智能体端点');
    } catch (err) {
      try {
        await _sendError(
          req.response,
          HttpStatus.internalServerError,
          '$err'.replaceFirst('Bad state: ', ''),
        );
      } catch (_) {}
    }
  }

  Future<void> _handleCancel(HttpRequest req) async {
    final body = await utf8.decoder.bind(req).join();
    var requestId = '';
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        requestId = '${decoded['requestId'] ?? ''}'.trim();
      }
    } catch (_) {}
    var cancelled = false;
    if (requestId.isNotEmpty) {
      final token = _activeRequests.remove(requestId);
      if (token != null) {
        token.cancel();
        cancelled = true;
      }
    }
    await _sendJson(req.response, {'ok': true, 'cancelled': cancelled});
  }

  Future<void> _handleChatSse(HttpRequest req) async {
    final rawBody = await utf8.decoder.bind(req).join();
    Map<String, dynamic> body;
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is! Map) {
        await _sendError(req.response, HttpStatus.badRequest, '请求体必须为 JSON 对象');
        return;
      }
      body = Map<String, dynamic>.from(decoded);
    } catch (_) {
      await _sendError(req.response, HttpStatus.badRequest, 'JSON 请求体解析失败');
      return;
    }

    final requestId = '${body['requestId'] ?? ''}'.trim().isNotEmpty
        ? '${body['requestId']}'.trim()
        : 'srv_${DateTime.now().microsecondsSinceEpoch}';
    final engine = AgentEngineKind.tryFromCode('${body['engine'] ?? ''}');
    final accountId = '${body['accountId'] ?? ''}'.trim();
    final modelSlug = '${body['model'] ?? ''}'.trim();
    final thinkingLevel = AiThinkingLevel.parse(
      '${body['thinkingLevel'] ?? body['reasoningEffort'] ?? ''}',
    );
    final systemPrompt = body['systemPrompt'] is String
        ? body['systemPrompt'] as String
        : null;

    // Effective write permission: remote can only narrow (false), never escalate above desktop setting.
    final requestedWrite = body['allowWriteFiles'] is bool
        ? body['allowWriteFiles'] as bool
        : true;
    final effectiveAllowWrite = allowWriteFiles && requestedWrite;

    if (engine == null ||
        !engine.isCliEngine ||
        accountId.isEmpty ||
        modelSlug.isEmpty) {
      await _sendError(req.response, HttpStatus.badRequest, '缺少有效的引擎、账号或模型参数');
      return;
    }

    final account = accountManager.findLocalAccount(accountId);
    if (account == null || account.engine != engine) {
      await _sendError(req.response, HttpStatus.notFound, '电脑端未找到指定智能体账号');
      return;
    }

    final modelOpt =
        account.models.where((m) => m.slug == modelSlug).firstOrNull ??
        AgentModelOption(
          slug: modelSlug,
          displayName: modelSlug,
          supportedThinkingLevels: const [
            AiThinkingLevel.low,
            AiThinkingLevel.medium,
            AiThinkingLevel.high,
            AiThinkingLevel.xhigh,
          ],
          defaultThinkingLevel: AiThinkingLevel.medium,
        );

    final messages = _parseMessages(body['messages']);
    if (messages.isEmpty) {
      await _sendError(req.response, HttpStatus.badRequest, '消息列表不能为空');
      return;
    }

    final cancelToken = AiCancelToken();
    _activeRequests[requestId] = cancelToken;

    final resp = req.response;
    resp.statusCode = HttpStatus.ok;
    resp.bufferOutput = false;
    resp.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/event-stream; charset=utf-8',
    );
    resp.headers.set(HttpHeaders.cacheControlHeader, 'no-cache, no-transform');
    resp.headers.set(HttpHeaders.connectionHeader, 'keep-alive');
    resp.headers.set('X-Accel-Buffering', 'no');

    var streamClosed = false;
    unawaited(
      resp.done
          .then((_) {
            streamClosed = true;
            cancelToken.cancel();
          })
          .catchError((_) {
            streamClosed = true;
            cancelToken.cancel();
          }),
    );

    void writeSse(String event, Map<String, dynamic> data) {
      if (streamClosed) return;
      try {
        resp.write('event: $event\ndata: ${jsonEncode(data)}\n\n');
      } catch (_) {
        streamClosed = true;
        cancelToken.cancel();
      }
    }

    try {
      await accountManager.adapter.streamChat(
        account: account,
        model: modelOpt,
        messages: messages,
        systemPrompt: systemPrompt,
        thinkingLevel: thinkingLevel,
        allowWriteFiles: effectiveAllowWrite,
        cancelToken: cancelToken,
        onDelta: (delta) {
          if (delta.content.isNotEmpty || delta.reasoning.isNotEmpty) {
            writeSse('delta', {
              if (delta.content.isNotEmpty) 'content': delta.content,
              if (delta.reasoning.isNotEmpty) 'reasoning': delta.reasoning,
            });
          }
          if (delta.done) {
            writeSse('done', {
              'finishReason': delta.finishReason ?? 'stop',
              if (delta.usage != null) 'usage': delta.usage,
            });
          }
        },
      );
    } on AiRequestCancelled {
      writeSse('done', {'finishReason': 'cancelled'});
    } catch (err) {
      writeSse('error', {
        'message': '$err'.replaceFirst('Bad state: ', '').trim(),
      });
    } finally {
      _activeRequests.remove(requestId);
      if (!streamClosed) {
        streamClosed = true;
        try {
          if (!cancelToken.isCancelled) {
            await resp.flush();
          }
          await resp.close();
        } catch (_) {}
      }
    }
  }

  static List<AiMessage> _parseMessages(Object? raw) {
    if (raw is! List) return const [];
    final out = <AiMessage>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final role = '${item['role'] ?? 'user'}'.trim();
      final contentRaw = item['content'];
      final images = <String>[];
      var text = '';
      if (contentRaw is String) {
        text = contentRaw;
      } else if (contentRaw is List) {
        final buf = StringBuffer();
        for (final part in contentRaw) {
          if (part is! Map) continue;
          final type = '${part['type'] ?? ''}';
          if (type == 'text') {
            buf.writeln('${part['text'] ?? ''}');
          } else if (type == 'image_url' && part['image_url'] is Map) {
            final url = '${(part['image_url'] as Map)['url'] ?? ''}'.trim();
            if (url.startsWith('data:image/')) {
              images.add(url);
            }
          }
        }
        text = buf.toString().trim();
      }
      if (text.isNotEmpty || images.isNotEmpty) {
        out.add(
          AiMessage(
            role: role.isEmpty ? 'user' : role,
            content: text,
            imageDataUrls: images,
          ),
        );
      }
    }
    return out;
  }

  bool _isAuthorizedRequest(HttpRequest req, String? expected) {
    final authHeader =
        (req.headers.value(HttpHeaders.authorizationHeader) ?? '').trim();
    if (authHeader.isNotEmpty) {
      return _verifyBearerToken(req, expected);
    }
    // Same-Tailnet zero-config verification over userspace WireGuard tunnel:
    // rejects CSRF browser Origin headers, requires loopback forwarded by tsnet,
    // and validates claimed peer IP against host's live Tailscale peer list.
    final origin = req.headers.value('origin');
    if (origin != null && origin.trim().isNotEmpty) return false;
    final remoteAddr = req.connectionInfo?.remoteAddress;
    if (remoteAddr == null || !remoteAddr.isLoopback) return false;
    final ts = accountManager.tsnet;
    if (!ts.isOnline) return false;
    final claimedIp =
        (req.headers.value(RemoteAgentBridgeClient.tailnetPeerIpHeader) ?? '')
            .trim();
    if (claimedIp.isEmpty || !TsnetService.isTailscaleHost(claimedIp)) {
      return false;
    }
    return ts.status.peers.any((p) => p.tailscaleIps.contains(claimedIp));
  }

  static bool _verifyBearerToken(HttpRequest req, String? expected) {
    final secret = (expected ?? '').trim();
    if (secret.isEmpty) return false;
    final auth = (req.headers.value(HttpHeaders.authorizationHeader) ?? '')
        .trim();
    if (!auth.startsWith('Bearer ')) return false;
    final provided = auth.substring('Bearer '.length).trim();
    return _constantTimeEquals(provided, secret);
  }

  static bool _constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    if (aBytes.length != bBytes.length) return false;
    var diff = 0;
    for (var i = 0; i < aBytes.length; i++) {
      diff |= aBytes[i] ^ bBytes[i];
    }
    return diff == 0;
  }

  static Future<void> _sendJson(
    HttpResponse resp,
    Map<String, dynamic> data,
  ) async {
    final encoded = utf8.encode(jsonEncode(data));
    resp.statusCode = HttpStatus.ok;
    resp.headers.contentType = ContentType.json;
    resp.headers.contentLength = encoded.length;
    resp.add(encoded);
    await resp.close();
  }

  static Future<void> _sendError(
    HttpResponse resp,
    int statusCode,
    String message,
  ) async {
    final encoded = utf8.encode(jsonEncode({'ok': false, 'error': message}));
    resp.statusCode = statusCode;
    resp.headers.contentType = ContentType.json;
    resp.headers.contentLength = encoded.length;
    resp.add(encoded);
    await resp.close();
  }
}
