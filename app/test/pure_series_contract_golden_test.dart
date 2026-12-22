import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/cloud/cloudglass_bridge.dart';
import 'package:recording/cloud/cloudglass_vault_sync.dart';

Directory _resolveGoldenFixturesDir() {
  final envExplicit = Platform.environment['PURE_SERIES_GOLDEN_DIR'];
  if (envExplicit != null && Directory(envExplicit).existsSync()) {
    return Directory(envExplicit);
  }
  final envRoot = Platform.environment['PURE_SERIES_ROOT'];
  if (envRoot != null) {
    final c = Directory(p.join(envRoot, 'contracts', 'golden_fixtures'));
    if (c.existsSync()) return c;
  }
  final candidates = <String>[
    p.join(Directory.current.path, '..', '..', 'contracts', 'golden_fixtures'),
    p.join(Directory.current.path, '..', 'contracts', 'golden_fixtures'),
    p.join(Directory.current.path, '..', '.governance', 'contracts', 'golden_fixtures'),
    p.join(Directory.current.path, '.governance', 'contracts', 'golden_fixtures'),
    if ((Platform.environment['PURE_SERIES_ROOT'] ?? '').isNotEmpty)
      p.join(Platform.environment['PURE_SERIES_ROOT']!, 'contracts', 'golden_fixtures'),
  ];
  for (final cand in candidates) {
    final dir = Directory(cand);
    if (dir.existsSync()) return dir;
  }
  throw StateError('无法定位共享 Golden Fixtures 目录 contracts/golden_fixtures');
}

Map<String, dynamic> _loadGolden(String fileName) {
  final dir = _resolveGoldenFixturesDir();
  final file = File(p.join(dir.path, fileName));
  expect(file.existsSync(), isTrue, reason: 'Golden fixture 必须存在: ${file.path}');
  return Map<String, dynamic>.from(
    jsonDecode(file.readAsStringSync()) as Map,
  );
}

void main() {
  group('Pure Series 跨端契约 Golden 消费校验 (PureNote)', () {
    HttpOverrides? prevOverrides;

    setUp(() {
      prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
    });

    tearDown(() {
      HttpOverrides.global = prevOverrides;
    });

    test('01_pairing_uri_v3: 解析标准 cgbridge://connect 多通道配对串', () {
      final g = _loadGolden('01_pairing_uri_v3.json');
      final uri = g['pairing_uri'] as String;
      final expected = Map<String, dynamic>.from(g['expected'] as Map);

      final parsed = CloudGlassBridgeConfig.parsePairingString(uri);
      expect(parsed, isNotNull);
      expect(parsed!.token, equals(expected['token']));
      expect(parsed.lanEndpoint, equals(expected['lan_endpoint']));
      expect(parsed.tsEndpoint, equals(expected['ts_endpoint']));
      expect(parsed.localFallbackUrl, equals(expected['local_endpoint']));
      expect(parsed.vaultSyncRoot, equals(expected['purenote_root']));
    });

    test('02/03/04: 真实本地 HTTP 回放校验 /v1/health、/v1/fs/list?refresh=1 与 /v1/sync/watch', () async {
      final healthGolden = _loadGolden('02_health_response_v2.json');
      final fsListGolden = _loadGolden('03_fs_list_refresh_response.json');
      final watchGolden = _loadGolden('04_sync_watch_restart_self_heal.json');
      final watchCases = (watchGolden['cases'] as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();

      final recordedPaths = <String>[];
      final recordedQueries = <Map<String, String>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        recordedPaths.add(req.uri.path);
        recordedQueries.add(Map<String, String>.from(req.uri.queryParameters));
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path == '/v1/health') {
          req.response.statusCode = 200;
          req.response.write(jsonEncode(healthGolden['response']));
        } else if (req.uri.path == '/v1/fs/list') {
          req.response.statusCode = 200;
          req.response.write(jsonEncode(fsListGolden['response']));
        } else if (req.uri.path == '/v1/sync/watch') {
          final sinceRev = int.parse(req.uri.queryParameters['since_rev'] ?? '0');
          final matched = watchCases.firstWhere(
            (c) => (c['since_rev'] as num).toInt() == sinceRev,
            orElse: () => watchCases.first,
          );
          req.response.statusCode = 200;
          req.response.write(jsonEncode(matched['expected_response']));
        } else {
          req.response.statusCode = 404;
          req.response.write(jsonEncode({'ok': false}));
        }
        await req.response.close();
      });

      final baseUrl = 'http://127.0.0.1:${server.port}';
      final client = CloudGlassBridgeClient(
        config: CloudGlassBridgeConfig(
          baseUrl: baseUrl,
          localFallbackUrl: baseUrl,
          token: 'cgb_golden_fixture_token_1234567890',
          vaultSyncRoot: '/gdrive/Pure Series/PureNote',
          useCompanionV1: true,
        ),
      );
      addTearDown(client.close);

      final status = await client.probeStatus(allowAutoStartTsnet: false);
      expect(status.reachable, isTrue);
      expect(status.purenoteRevision, equals(42));
      expect(status.mountedDrives.length, equals(3));
      final quark = status.mountedDrives.firstWhere((d) => d.mountPath == '/quark');
      expect(quark.kind, equals('quark'));
      expect(quark.authExpired, isTrue);

      final entries = await client.listDirectory('/gdrive/Pure Series', refresh: true);
      expect(
        entries.map((e) => e.name).toList(),
        equals(['PureNote', 'PureRead', 'PureView']),
      );
      final listReqIdx = recordedPaths.indexOf('/v1/fs/list');
      expect(listReqIdx, greaterThanOrEqualTo(0));
      expect(recordedQueries[listReqIdx]['refresh'], equals('1'));

      final watchRes = await client.watchRemoteRevision(
        sinceRev: 99,
        timeoutMs: 1000,
      );
      expect(watchRes.ok, isTrue);
      expect(watchRes.changed, isTrue);
      expect(watchRes.revision, equals(5));
      expect(recordedPaths, containsAll(['/v1/health', '/v1/fs/list', '/v1/sync/watch']));
    });

    test('06_purenote_sync_manifest_v2: 同名多清单按 (revision, updatedAtMs) 择优与文件条目解析', () {
      final g = _loadGolden('06_purenote_sync_manifest_v2.json');
      final candidates = (g['duplicate_candidates'] as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();

      candidates.sort((a, b) {
        final ma = Map<String, dynamic>.from(a['manifest'] as Map);
        final mb = Map<String, dynamic>.from(b['manifest'] as Map);
        final revCmp = (mb['revision'] as num).compareTo(ma['revision'] as num);
        if (revCmp != 0) return revCmp;
        return (mb['updatedAtMs'] as num).compareTo(ma['updatedAtMs'] as num);
      });

      final winner = candidates.first;
      expect(winner['file_id'], equals(g['expected_authoritative_file_id']));
      final winManifest = Map<String, dynamic>.from(winner['manifest'] as Map);
      expect(winManifest['revision'], equals(g['expected_authoritative_revision']));
      final filesMap = Map<String, dynamic>.from(winManifest['files'] as Map);
      final parsedEntry = CloudSyncFileEntry.fromJson(filesMap['默认笔记本/学习笔记.md']);
      expect(parsedEntry, isNotNull);
      expect(parsedEntry!.size, equals(256));
      expect(
        (winManifest['tombstones'] as Map)['默认笔记本/已删旧记录.md'],
        isA<int>(),
      );
    });
  });
}
