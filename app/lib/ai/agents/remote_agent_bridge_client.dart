import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../sync/tsnet_service.dart';
import '../deepseek_client.dart';
import '../local_llm/llm_model_registry.dart';
import '../sse.dart';
import 'agent_models.dart';

/// Remote desktop agent bridge client used by mobile PureNote (or secondary
/// desktops) to talk to a desktop PureNote host over Tailscale (`tsnet`) or LAN.
class RemoteAgentBridgeClient {
  RemoteAgentBridgeClient({
    TsnetService? tsnet,
    this.httpClientFactory,
    this.catalogTimeout = const Duration(seconds: 4),
    this.chatInactivityTimeout = const Duration(seconds: 150),
  }) : _tsnet = tsnet ?? TsnetService.instance;

  final TsnetService _tsnet;
  final HttpClient Function()? httpClientFactory;
  final Duration catalogTimeout;
  final Duration chatInactivityTimeout;

  static const String tailnetPeerIpHeader = 'x-purenote-tailnet-ip';
  static const String tailnetPeerHostHeader = 'x-purenote-tailnet-host';

  HttpClient _createClient(Duration connectTimeout) {
    final client = httpClientFactory?.call() ?? HttpClient();
    client.connectionTimeout = connectTimeout;
    return client;
  }

  void _attachAuthHeaders(HttpClientRequest req, String authToken) {
    if (authToken.trim().isNotEmpty) {
      req.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${authToken.trim()}',
      );
    }
    if (_tsnet.isOnline) {
      final selfIp = _tsnet.status.primaryIp.trim();
      final selfHost = _tsnet.status.hostname.trim();
      if (selfIp.isNotEmpty) {
        req.headers.set(tailnetPeerIpHeader, selfIp);
      }
      if (selfHost.isNotEmpty) {
        req.headers.set(tailnetPeerHostHeader, selfHost);
      }
    }
  }

  Future<
    ({
      String hostname,
      String activeEndpoint,
      bool allowWriteFiles,
      List<AgentAccount> accounts,
    })
  >
  fetchCatalog({
    required RemoteBridgeNode node,
    required String authToken,
  }) async {
    final candidates = node.candidateEndpoints;
    if (candidates.isEmpty) {
      throw StateError('远程电脑地址为空');
    }
    Object? lastError;
    for (final rawEndpoint in candidates) {
      try {
        final resolvedBase = _tsnet.resolveEndpointUrl(rawEndpoint);
        if (resolvedBase.isEmpty) continue;
        final res = await _fetchCatalogOnce(
          node: node,
          rawEndpoint: rawEndpoint,
          resolvedBase: resolvedBase,
          authToken: authToken,
        );
        return res;
      } catch (err) {
        lastError = err;
        final msg = '$err';
        if (msg.contains('鉴权失败')) rethrow;
      }
    }
    if (lastError != null) throw lastError;
    throw StateError('无法连接电脑端 PureNote');
  }

  Future<
    ({
      String hostname,
      String activeEndpoint,
      bool allowWriteFiles,
      List<AgentAccount> accounts,
    })
  >
  _fetchCatalogOnce({
    required RemoteBridgeNode node,
    required String rawEndpoint,
    required String resolvedBase,
    required String authToken,
  }) async {
    final client = _createClient(catalogTimeout);
    try {
      final uri = Uri.parse('$resolvedBase/v1/agents/catalog');
      final req = await client.getUrl(uri).timeout(catalogTimeout);
      _attachAuthHeaders(req, authToken);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final resp = await req.close().timeout(catalogTimeout);
      final body = await resp
          .transform(const Utf8Decoder(allowMalformed: true))
          .timeout(catalogTimeout)
          .join();
      if (resp.statusCode == HttpStatus.unauthorized ||
          resp.statusCode == HttpStatus.forbidden) {
        throw StateError('远程桥接鉴权失败，请确认已登录同一 Tailscale 账号或核对配对码。');
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw StateError('电脑端节点不可用 (HTTP ${resp.statusCode})');
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map || decoded['ok'] != true) {
        throw StateError('电脑端目录格式异常');
      }
      final hostname = '${decoded['hostname'] ?? node.name}'.trim();
      final allowWriteFiles = decoded['allowWriteFiles'] == true;
      final accounts = <AgentAccount>[];
      if (decoded['accounts'] is List) {
        for (final item in decoded['accounts'] as List) {
          if (item is Map) {
            accounts.add(
              AgentAccount.fromJson(
                Map<String, dynamic>.from(item),
                overrideRemoteNodeId: node.id,
                overrideRemoteNodeName: node.name.isNotEmpty
                    ? node.name
                    : hostname,
              ),
            );
          }
        }
      }
      return (
        hostname: hostname,
        activeEndpoint: rawEndpoint,
        allowWriteFiles: allowWriteFiles,
        accounts: accounts,
      );
    } on TimeoutException {
      throw StateError('电脑端未响应（可能未开机或休眠）');
    } on SocketException {
      throw StateError('无法连接电脑端（主机离线或网络不可达）');
    } finally {
      client.close(force: true);
    }
  }

  Future<void> streamChat({
    required RemoteBridgeNode node,
    required String authToken,
    required AgentEngineKind engine,
    required String accountId,
    required String modelSlug,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    String? systemPrompt,
    AiThinkingLevel? thinkingLevel,
    bool? allowWriteFilesOverride,
    AiCancelToken? cancelToken,
  }) async {
    final token = cancelToken ?? AiCancelToken();
    if (token.isCancelled) throw const AiRequestCancelled();

    final rawEndpoint = node.endpoint.trim().isNotEmpty
        ? node.endpoint
        : node.lanEndpoint;
    final resolvedBase = _tsnet.resolveEndpointUrl(rawEndpoint);
    if (resolvedBase.isEmpty) {
      throw StateError('电脑端地址为空，请检查智能体连接设置或切换至 DeepSeek API。');
    }

    final requestId =
        'req_${DateTime.now().microsecondsSinceEpoch}_${accountId.hashCode.abs()}';
    final client = _createClient(const Duration(seconds: 12));
    HttpClientRequest? activeReq;
    var cancelled = false;

    unawaited(
      token.whenCancelled.then((_) {
        cancelled = true;
        try {
          activeReq?.abort(const AiRequestCancelled());
        } catch (_) {}
        try {
          client.close(force: true);
        } catch (_) {}
        unawaited(
          _sendRemoteCancel(
            resolvedBase: resolvedBase,
            authToken: authToken,
            requestId: requestId,
          ),
        );
      }),
    );

    try {
      final uri = Uri.parse('$resolvedBase/v1/agents/chat');
      final req = await client
          .postUrl(uri)
          .timeout(const Duration(seconds: 12));
      activeReq = req;
      if (token.isCancelled) throw const AiRequestCancelled();

      _attachAuthHeaders(req, authToken);
      req.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      req.headers.contentType = ContentType.json;

      final payload = jsonEncode({
        'requestId': requestId,
        'engine': engine.code,
        'accountId': accountId,
        'model': modelSlug,
        if (thinkingLevel != null) 'thinkingLevel': thinkingLevel.wireValue,
        'allowWriteFiles': ?allowWriteFilesOverride,
        'systemPrompt': ?systemPrompt,
        'messages': [for (final m in messages) m.toJson()],
      });
      req.add(utf8.encode(payload));

      final resp = await req.close().timeout(chatInactivityTimeout);
      if (resp.statusCode == HttpStatus.unauthorized ||
          resp.statusCode == HttpStatus.forbidden) {
        throw StateError('电脑端鉴权失败，请检查 Tailscale 登录状态或重新配对。');
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final errBody = await resp
            .transform(const Utf8Decoder(allowMalformed: true))
            .timeout(const Duration(seconds: 8))
            .join();
        var msg = '远程智能体请求失败 (HTTP ${resp.statusCode})';
        try {
          final parsed = jsonDecode(errBody);
          if (parsed is Map && parsed['error'] != null) {
            msg = '${parsed['error']}';
          }
        } catch (_) {}
        throw StateError(msg);
      }

      var sawDone = false;
      var currentEvent = '';
      final dataLines = <String>[];

      void dispatchEvent(String evNameRaw, String dataStrRaw) {
        final evName = evNameRaw.trim().toLowerCase();
        final dataStr = dataStrRaw.trim();
        if (dataStr.isEmpty) return;
        if (dataStr == '[DONE]') {
          if (!sawDone) {
            sawDone = true;
            onDelta(const ChatDelta(done: true, finishReason: 'stop'));
          }
          return;
        }
        final Map<String, dynamic> obj;
        try {
          final decoded = jsonDecode(dataStr);
          if (decoded is! Map) return;
          obj = Map<String, dynamic>.from(decoded);
        } catch (_) {
          return;
        }

        if (evName == 'error' || obj['error'] != null) {
          throw StateError('${obj['message'] ?? obj['error'] ?? '远程推理失败'}');
        }
        if (evName == 'done') {
          Map<String, dynamic>? usage;
          if (obj['usage'] is Map) {
            final u = obj['usage'] as Map;
            final inp =
                ((u['input'] ?? u['promptTokens'] ?? u['prompt_tokens'])
                        as num?)
                    ?.toInt() ??
                0;
            final out =
                ((u['output'] ?? u['completionTokens'] ?? u['completion_tokens'])
                        as num?)
                    ?.toInt() ??
                0;
            final tot =
                ((u['total'] ?? u['totalTokens'] ?? u['total_tokens']) as num?)
                    ?.toInt() ??
                (inp + out);
            usage = {'input': inp, 'output': out, 'total': tot};
          }
          sawDone = true;
          onDelta(
            ChatDelta(
              done: true,
              finishReason: '${obj['finishReason'] ?? 'stop'}',
              usage: usage,
            ),
          );
          return;
        }
        final content = '${obj['content'] ?? ''}';
        final reasoning = '${obj['reasoning'] ?? ''}';
        if (content.isNotEmpty || reasoning.isNotEmpty) {
          onDelta(ChatDelta(content: content, reasoning: reasoning));
        }
      }

      void flushPendingEvent() {
        if (dataLines.isEmpty) {
          currentEvent = '';
          return;
        }
        final joined = dataLines.join('\n');
        final ev = currentEvent;
        currentEvent = '';
        dataLines.clear();
        dispatchEvent(ev, joined);
      }

      await for (final line
          in resp
              .transform(const Utf8Decoder(allowMalformed: true))
              .transform(const LineSplitter())
              .timeout(chatInactivityTimeout)) {
        if (token.isCancelled || cancelled) throw const AiRequestCancelled();
        if (line.isEmpty) {
          flushPendingEvent();
          continue;
        }
        if (line.startsWith('event:')) {
          currentEvent = line.substring(6).trim();
        } else if (line.startsWith('data:')) {
          dataLines.add(line.substring(5).trimLeft());
        }
      }
      flushPendingEvent();
      if (!sawDone) {
        onDelta(const ChatDelta(done: true, finishReason: 'stop'));
      }
    } on TimeoutException {
      throw StateError('电脑端（${node.name}）响应超时，可能已休眠或断网，可切换至 DeepSeek API。');
    } on SocketException {
      throw StateError('电脑端（${node.name}）当前离线，可切换至 DeepSeek API 继续对话。');
    } catch (err) {
      if (token.isCancelled || cancelled || err is AiRequestCancelled) {
        throw const AiRequestCancelled();
      }
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _sendRemoteCancel({
    required String resolvedBase,
    required String authToken,
    required String requestId,
  }) async {
    final client = _createClient(const Duration(seconds: 3));
    try {
      final req = await client
          .postUrl(Uri.parse('$resolvedBase/v1/agents/cancel'))
          .timeout(const Duration(seconds: 3));
      _attachAuthHeaders(req, authToken);
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode({'requestId': requestId})));
      final resp = await req.close().timeout(const Duration(seconds: 3));
      await resp.drain<void>();
    } catch (_) {
    } finally {
      client.close(force: true);
    }
  }
}
