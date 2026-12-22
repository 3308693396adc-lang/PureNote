import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'llm_model_registry.dart';

enum LocalModelStatus {
  notDownloaded,
  downloading,
  paused,
  verifying,
  ready,
  error,
}

@immutable
class LocalModelState {
  const LocalModelState({
    required this.spec,
    this.status = LocalModelStatus.notDownloaded,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.bytesPerSecond = 0,
    this.activeSourceLabel = '',
    this.errorMessage = '',
    this.filePath = '',
  });

  final LlmModelSpec spec;
  final LocalModelStatus status;
  final int downloadedBytes;
  final int totalBytes;
  final double bytesPerSecond;
  final String activeSourceLabel;
  final String errorMessage;
  final String filePath;

  int get effectiveTotalBytes =>
      totalBytes > 0 ? totalBytes : spec.expectedBytes;

  double get progress {
    if (status == LocalModelStatus.ready) return 1.0;
    final total = effectiveTotalBytes;
    if (total <= 0) return 0.0;
    return (downloadedBytes / total).clamp(0.0, 1.0);
  }

  bool get isReady => status == LocalModelStatus.ready && filePath.isNotEmpty;
  bool get isDownloading => status == LocalModelStatus.downloading;
  bool get isPaused => status == LocalModelStatus.paused;
  bool get isVerifying => status == LocalModelStatus.verifying;

  LocalModelState copyWith({
    LocalModelStatus? status,
    int? downloadedBytes,
    int? totalBytes,
    double? bytesPerSecond,
    String? activeSourceLabel,
    String? errorMessage,
    String? filePath,
  }) => LocalModelState(
    spec: spec,
    status: status ?? this.status,
    downloadedBytes: downloadedBytes ?? this.downloadedBytes,
    totalBytes: totalBytes ?? this.totalBytes,
    bytesPerSecond: bytesPerSecond ?? this.bytesPerSecond,
    activeSourceLabel: activeSourceLabel ?? this.activeSourceLabel,
    errorMessage: errorMessage ?? this.errorMessage,
    filePath: filePath ?? this.filePath,
  );
}

class _ActiveDownloadControl {
  bool paused = false;
  bool cancelled = false;
  HttpClientRequest? currentRequest;
  HttpClient? httpClient;

  void abortTransport() {
    try {
      currentRequest?.abort();
    } catch (_) {}
    try {
      httpClient?.close(force: true);
    } catch (_) {}
  }
}

/// Manages on-demand local GGUF model storage, resumable HTTP Range downloads
/// (ModelScope primary + hf-mirror automatic fallback), integrity verification,
/// atomic rename, and deletion.
class LocalModelManager extends ChangeNotifier {
  LocalModelManager({
    this.modelsDirectoryProvider,
    this.httpClientFactory,
    this.verifySha256 = true,
    this.onBeforeDeleteModel,
    List<LlmModelSpec>? catalogOverride,
  }) : _catalog = catalogOverride ?? LlmModelRegistry.localModels {
    for (final spec in _catalog) {
      _states[spec.id] = LocalModelState(
        spec: spec,
        totalBytes: spec.expectedBytes,
      );
    }
  }

  static final LocalModelManager instance = LocalModelManager();

  final Future<Directory> Function()? modelsDirectoryProvider;
  final HttpClient Function()? httpClientFactory;
  final List<LlmModelSpec> _catalog;

  LlmModelSpec? _specById(String modelId) {
    for (final spec in _catalog) {
      if (spec.id == modelId) return spec;
    }
    return LlmModelRegistry.byId(modelId);
  }

  /// SHA-256 verification runs in a background isolate after download.
  /// Tests with synthetic payloads can disable it while keeping byte-size check.
  final bool verifySha256;

  /// Invoked before removing a ready model from disk so the runtime manager can
  /// unload it from RAM first (critical on Windows where mmap locks the file).
  Future<void> Function(String modelId)? onBeforeDeleteModel;

  final Map<String, LocalModelState> _states = {};
  final Map<String, _ActiveDownloadControl> _controls = {};
  Directory? _cachedModelsDir;
  bool _initialized = false;

  bool get initialized => _initialized;

  LocalModelState stateOf(String modelId) {
    final existing = _states[modelId];
    if (existing != null) return existing;
    final spec = _specById(modelId);
    if (spec == null) {
      throw ArgumentError('Unknown local model id: $modelId');
    }
    return LocalModelState(spec: spec, totalBytes: spec.expectedBytes);
  }

  List<LocalModelState> get allStates => [
    for (final spec in _catalog) stateOf(spec.id),
  ];

  Set<String> get downloadedModelIds => {
    for (final entry in _states.entries)
      if (entry.value.isReady) entry.key,
  };

  bool isDownloaded(String modelId) => _states[modelId]?.isReady ?? false;

  String? resolvedFilePath(String modelId) {
    final state = _states[modelId];
    if (state != null && state.isReady) return state.filePath;
    return null;
  }

  /// Resolves the app-private `models/` directory without creating empty files.
  /// Android uses app-specific external storage (`Android/data/<pkg>/files/models`)
  /// with fallback to app support dir; Windows uses app support dir `models/`.
  Future<Directory> modelsDirectory({bool create = false}) async {
    if (_cachedModelsDir != null) {
      if (create && !await _cachedModelsDir!.exists()) {
        await _cachedModelsDir!.create(recursive: true);
      }
      return _cachedModelsDir!;
    }
    Directory dir;
    if (modelsDirectoryProvider != null) {
      dir = await modelsDirectoryProvider!();
    } else if (Platform.isAndroid) {
      final external = await getExternalStorageDirectory();
      final base = external ?? await getApplicationSupportDirectory();
      dir = Directory(p.join(base.path, 'models'));
    } else {
      final support = await getApplicationSupportDirectory();
      dir = Directory(p.join(support.path, 'models'));
    }
    if (create && !await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cachedModelsDir = dir;
    return dir;
  }

  /// Scans disk for already-downloaded `.gguf` and resumable `.gguf.part` files.
  /// Does not create any files or consume disk space when nothing is downloaded.
  Future<void> refresh() async {
    final dir = await modelsDirectory(create: false);
    final dirExists = await dir.exists();
    for (final spec in _catalog) {
      if (_controls.containsKey(spec.id)) continue;
      final finalFile = File(p.join(dir.path, spec.fileName));
      final partFile = File(p.join(dir.path, '${spec.fileName}.part'));

      if (dirExists && await finalFile.exists()) {
        final len = await finalFile.length();
        if (spec.expectedBytes <= 0 || len == spec.expectedBytes) {
          _states[spec.id] = LocalModelState(
            spec: spec,
            status: LocalModelStatus.ready,
            downloadedBytes: len,
            totalBytes: len,
            filePath: finalFile.path,
          );
          continue;
        }
      }

      if (dirExists && await partFile.exists()) {
        final partialLen = await partFile.length();
        if (partialLen > 0) {
          _states[spec.id] = LocalModelState(
            spec: spec,
            status: LocalModelStatus.paused,
            downloadedBytes: partialLen,
            totalBytes: spec.expectedBytes,
          );
          continue;
        }
      }

      _states[spec.id] = LocalModelState(
        spec: spec,
        status: LocalModelStatus.notDownloaded,
        downloadedBytes: 0,
        totalBytes: spec.expectedBytes,
      );
    }
    _initialized = true;
    notifyListeners();
  }

  /// Starts or resumes downloading [modelId] with HTTP Range (`206 Partial Content`)
  /// support and automatic fallback from ModelScope to hf-mirror.
  Future<void> startOrResumeDownload(String modelId) async {
    final spec = _specById(modelId);
    if (spec == null || !spec.isLocal) {
      throw ArgumentError('Not a downloadable local model: $modelId');
    }
    if (_controls.containsKey(modelId)) return;

    final dir = await modelsDirectory(create: true);
    final finalFile = File(p.join(dir.path, spec.fileName));
    if (await finalFile.exists()) {
      final len = await finalFile.length();
      if (spec.expectedBytes <= 0 || len == spec.expectedBytes) {
        _setState(
          modelId,
          LocalModelState(
            spec: spec,
            status: LocalModelStatus.ready,
            downloadedBytes: len,
            totalBytes: len,
            filePath: finalFile.path,
          ),
        );
        return;
      }
    }

    final partFile = File(p.join(dir.path, '${spec.fileName}.part'));
    final control = _ActiveDownloadControl();
    _controls[modelId] = control;

    final existingPart = await partFile.exists() ? await partFile.length() : 0;
    _setState(
      modelId,
      LocalModelState(
        spec: spec,
        status: LocalModelStatus.downloading,
        downloadedBytes: existingPart,
        totalBytes: spec.expectedBytes,
        activeSourceLabel: _sourceLabelOf(spec.primaryUrl),
      ),
    );

    try {
      final urls = spec.allDownloadUrls;
      if (urls.isEmpty) {
        throw StateError('未配置有效的模型下载地址');
      }
      Object? lastError;
      var downloaded = false;

      for (var i = 0; i < urls.length; i++) {
        if (control.paused || control.cancelled) break;
        final url = urls[i];
        final sourceLabel = _sourceLabelOf(url);
        final currentBytes =
            await partFile.exists() ? await partFile.length() : 0;
        _setState(
          modelId,
          stateOf(modelId).copyWith(
            status: LocalModelStatus.downloading,
            downloadedBytes: currentBytes,
            activeSourceLabel: sourceLabel,
            errorMessage: '',
          ),
        );
        try {
          await _downloadFromUrl(
            spec: spec,
            url: url,
            sourceLabel: sourceLabel,
            partFile: partFile,
            control: control,
          );
          if (control.paused || control.cancelled) break;
          downloaded = true;
          break;
        } catch (error) {
          if (control.paused || control.cancelled) break;
          lastError = error;
          // Automatically fall through to the next mirror URL.
        }
      }

      if (control.cancelled) {
        if (await partFile.exists()) {
          try {
            await partFile.delete();
          } catch (_) {}
        }
        _setState(
          modelId,
          LocalModelState(
            spec: spec,
            status: LocalModelStatus.notDownloaded,
            downloadedBytes: 0,
            totalBytes: spec.expectedBytes,
          ),
        );
        return;
      }

      if (control.paused) {
        final partialLen = await partFile.exists() ? await partFile.length() : 0;
        _setState(
          modelId,
          stateOf(modelId).copyWith(
            status: partialLen > 0
                ? LocalModelStatus.paused
                : LocalModelStatus.notDownloaded,
            downloadedBytes: partialLen,
            bytesPerSecond: 0,
            errorMessage: '',
          ),
        );
        return;
      }

      if (!downloaded) {
        final partialLen = await partFile.exists() ? await partFile.length() : 0;
        _setState(
          modelId,
          stateOf(modelId).copyWith(
            status: LocalModelStatus.error,
            downloadedBytes: partialLen,
            bytesPerSecond: 0,
            errorMessage: _friendlyDownloadError(lastError),
          ),
        );
        return;
      }

      // Integrity verification: exact byte length + optional SHA-256 in isolate.
      final finalLength = await partFile.exists() ? await partFile.length() : 0;
      _setState(
        modelId,
        stateOf(modelId).copyWith(
          status: LocalModelStatus.verifying,
          downloadedBytes: finalLength,
          bytesPerSecond: 0,
        ),
      );

      if (spec.expectedBytes > 0 && finalLength != spec.expectedBytes) {
        try {
          await partFile.delete();
        } catch (_) {}
        _setState(
          modelId,
          LocalModelState(
            spec: spec,
            status: LocalModelStatus.error,
            downloadedBytes: 0,
            totalBytes: spec.expectedBytes,
            errorMessage:
                '文件大小校验失败（期望 ${spec.expectedBytes} 字节，实际 $finalLength 字节），已清理损坏分片，请重试。',
          ),
        );
        return;
      }

      if (verifySha256 && spec.expectedSha256.trim().isNotEmpty) {
        final actualHash = await _computeFileSha256(partFile.path);
        if (actualHash.toLowerCase() != spec.expectedSha256.toLowerCase()) {
          try {
            await partFile.delete();
          } catch (_) {}
          _setState(
            modelId,
            LocalModelState(
              spec: spec,
              status: LocalModelStatus.error,
              downloadedBytes: 0,
              totalBytes: spec.expectedBytes,
              errorMessage: '模型文件 SHA256 完整性校验未通过，已清理损坏文件，请重新下载。',
            ),
          );
          return;
        }
      }

      // Atomic promotion `.gguf.part` -> `.gguf`.
      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await partFile.rename(finalFile.path);

      _setState(
        modelId,
        LocalModelState(
          spec: spec,
          status: LocalModelStatus.ready,
          downloadedBytes: finalLength,
          totalBytes: finalLength,
          filePath: finalFile.path,
        ),
      );
    } finally {
      _controls.remove(modelId);
    }
  }

  /// Pauses an active download while preserving `.gguf.part` for Range resume.
  void pauseDownload(String modelId) {
    final control = _controls[modelId];
    if (control == null) return;
    control.paused = true;
    control.abortTransport();
  }

  /// Cancels an active or paused download and removes the `.gguf.part` file.
  Future<void> cancelDownload(String modelId) async {
    final control = _controls[modelId];
    if (control != null) {
      control.cancelled = true;
      control.abortTransport();
      return;
    }
    final spec = _specById(modelId);
    if (spec == null || !spec.isLocal) return;
    final dir = await modelsDirectory(create: false);
    final partFile = File(p.join(dir.path, '${spec.fileName}.part'));
    if (await partFile.exists()) {
      await partFile.delete();
    }
    _setState(
      modelId,
      LocalModelState(
        spec: spec,
        status: LocalModelStatus.notDownloaded,
        downloadedBytes: 0,
        totalBytes: spec.expectedBytes,
      ),
    );
  }

  /// Completely removes the downloaded `.gguf` (and any leftover `.part`) file
  /// from disk after unloading it from RAM.
  Future<void> deleteModel(String modelId) async {
    final spec = _specById(modelId);
    if (spec == null || !spec.isLocal) return;

    final control = _controls[modelId];
    if (control != null) {
      control.cancelled = true;
      control.abortTransport();
      // Wait briefly for download task to exit and close its file sink.
      for (var i = 0; i < 30 && _controls.containsKey(modelId); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    if (onBeforeDeleteModel != null) {
      await onBeforeDeleteModel!(modelId);
    }

    final dir = await modelsDirectory(create: false);
    final finalFile = File(p.join(dir.path, spec.fileName));
    final partFile = File(p.join(dir.path, '${spec.fileName}.part'));

    if (await partFile.exists()) {
      await partFile.delete();
    }
    if (await finalFile.exists()) {
      await finalFile.delete();
    }

    _setState(
      modelId,
      LocalModelState(
        spec: spec,
        status: LocalModelStatus.notDownloaded,
        downloadedBytes: 0,
        totalBytes: spec.expectedBytes,
      ),
    );
  }

  Future<void> _downloadFromUrl({
    required LlmModelSpec spec,
    required String url,
    required String sourceLabel,
    required File partFile,
    required _ActiveDownloadControl control,
  }) async {
    var existingBytes = await partFile.exists() ? await partFile.length() : 0;
    if (spec.expectedBytes > 0 && existingBytes == spec.expectedBytes) {
      return;
    }
    if (spec.expectedBytes > 0 && existingBytes > spec.expectedBytes) {
      await partFile.delete();
      existingBytes = 0;
    }

    final client = httpClientFactory?.call() ?? HttpClient();
    client.connectionTimeout = const Duration(seconds: 20);
    control.httpClient = client;

    IOSink? sink;
    try {
      final response = await _openWithRedirects(
        client: client,
        initialUri: Uri.parse(url),
        rangeStart: existingBytes,
        control: control,
      );

      if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
          existingBytes > 0 &&
          (spec.expectedBytes <= 0 || existingBytes == spec.expectedBytes)) {
        return;
      }

      final isPartial = response.statusCode == HttpStatus.partialContent;
      final isOk = response.statusCode == HttpStatus.ok;
      if (!isPartial && !isOk) {
        throw HttpException(
          'HTTP ${response.statusCode} while downloading ${spec.displayName}',
        );
      }

      var written = isPartial ? existingBytes : 0;
      var totalBytes = spec.expectedBytes;
      if (isPartial) {
        final parsedTotal = _parseContentRangeTotal(
          response.headers.value(HttpHeaders.contentRangeHeader),
        );
        if (parsedTotal != null && parsedTotal > 0) {
          totalBytes = parsedTotal;
        } else if (response.contentLength > 0) {
          totalBytes = existingBytes + response.contentLength;
        }
      } else if (response.contentLength > 0) {
        totalBytes = response.contentLength;
      }

      sink = partFile.openWrite(
        mode: isPartial ? FileMode.append : FileMode.writeOnly,
      );

      final clock = Stopwatch()..start();
      var lastEmitMs = 0;
      var windowBytes = 0;
      var windowStartMs = 0;
      var currentSpeed = 0.0;

      var unflushedBytes = 0;
      await for (final chunk in response.timeout(const Duration(seconds: 45))) {
        if (control.paused || control.cancelled) break;
        sink.add(chunk);
        written += chunk.length;
        windowBytes += chunk.length;
        unflushedBytes += chunk.length;
        if (unflushedBytes >= 2 * 1024 * 1024) {
          await sink.flush();
          unflushedBytes = 0;
        }

        final nowMs = clock.elapsedMilliseconds;
        if (nowMs - lastEmitMs >= 200) {
          final elapsedSec = (nowMs - windowStartMs) / 1000.0;
          if (elapsedSec > 0.05) {
            currentSpeed = windowBytes / elapsedSec;
          }
          if (nowMs - windowStartMs >= 1500) {
            windowBytes = 0;
            windowStartMs = nowMs;
          }
          lastEmitMs = nowMs;
          _setState(
            spec.id,
            stateOf(spec.id).copyWith(
              status: LocalModelStatus.downloading,
              downloadedBytes: written,
              totalBytes: totalBytes,
              bytesPerSecond: currentSpeed,
              activeSourceLabel: sourceLabel,
            ),
          );
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (!control.paused && !control.cancelled) {
        _setState(
          spec.id,
          stateOf(spec.id).copyWith(
            downloadedBytes: written,
            totalBytes: totalBytes,
            bytesPerSecond: 0,
          ),
        );
      }
    } finally {
      if (sink != null) {
        try {
          await sink.flush();
          await sink.close();
        } catch (_) {}
      }
      control.currentRequest = null;
      control.httpClient = null;
      client.close(force: true);
    }
  }

  /// Manually follows up to 8 HTTP redirects so `Range` and `User-Agent`
  /// headers are preserved across ModelScope API -> Aliyun CDN hops.
  Future<HttpClientResponse> _openWithRedirects({
    required HttpClient client,
    required Uri initialUri,
    required int rangeStart,
    required _ActiveDownloadControl control,
  }) async {
    var uri = initialUri;
    for (var hop = 0; hop < 8; hop++) {
      final request = await client.getUrl(uri);
      control.currentRequest = request;
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, 'PureNote/1.0');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (rangeStart > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$rangeStart-');
      }
      final response = await request.close().timeout(const Duration(seconds: 30));
      if (response.isRedirect ||
          response.statusCode == 301 ||
          response.statusCode == 302 ||
          response.statusCode == 303 ||
          response.statusCode == 307 ||
          response.statusCode == 308) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location == null || location.isEmpty) {
          throw const HttpException('Redirect response missing Location header');
        }
        uri = uri.resolve(location);
        continue;
      }
      return response;
    }
    throw const HttpException('Too many redirects while downloading model');
  }

  static int? _parseContentRangeTotal(String? header) {
    if (header == null) return null;
    final slash = header.lastIndexOf('/');
    if (slash < 0 || slash + 1 >= header.length) return null;
    return int.tryParse(header.substring(slash + 1).trim());
  }

  static String _sourceLabelOf(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('modelscope.cn')) return '魔搭社区 CDN';
    if (lower.contains('hf-mirror.com')) return '国内镜像备源';
    return '直连源';
  }

  static String _friendlyDownloadError(Object? error) {
    if (error == null) return '下载未完成，请检查网络后重试。';
    if (error is TimeoutException) return '下载超时，已保留断点，点击继续即可续传。';
    if (error is SocketException) return '网络连接中断，已保留断点，点击继续即可续传。';
    return '下载失败（已保留断点）：$error';
  }

  void _setState(String modelId, LocalModelState next) {
    _states[modelId] = next;
    notifyListeners();
  }

  static Future<String> _computeFileSha256(String filePath) {
    return Isolate.run(() async {
      final digest = await sha256.bind(File(filePath).openRead()).first;
      return digest.toString();
    });
  }
}
