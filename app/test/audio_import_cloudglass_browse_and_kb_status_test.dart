import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/cloudglass_bridge.dart';
import 'package:recording/settings/app_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        pathChannel,
        (call) async => Directory.systemTemp.path,
      );

  test(
    'AppSettings migrates legacy PureSeries cloud sync root to Pure Series/PureNote cleanly',
    () async {
      final legacy = AppSettings.fromJson({
        'pureCloudSyncRoot': '/gdrive/PureSeries/PureNote',
        'recordingPrompt': 'legacy-keep-passthrough',
        'aiVoiceCallEnabled': true,
      });
      expect(legacy.pureCloudSyncRoot, '/gdrive/Pure Series/PureNote');
      final out = legacy.toJson();
      expect(out['pureCloudSyncRoot'], '/gdrive/Pure Series/PureNote');
      expect(out['recordingPrompt'], 'legacy-keep-passthrough');
      expect(out['aiVoiceCallEnabled'], isTrue);
      expect(AppSettings().pureCloudSyncRoot, '/gdrive/Pure Series/PureNote');
    },
  );

  test(
    'PureCloud CompanionBridge v1 allows browsing global root / and Pure Series/PureNote directory',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final recordedPaths = <String>[];

      server.listen((req) async {
        recordedPaths.add(req.uri.toString());
        if (req.uri.path == '/v1/health') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'ok': true,
                'service': 'PureCloud Companion Bridge',
                'version': '1.0.0',
                'allow_full_browse': true,
                'bound_roots': {
                  'notes_root': '/gdrive/Pure Series/PureNote',
                  'media_root': '/quark/Pure Series/PureView',
                },
              }),
            );
        } else if (req.uri.path == '/v1/fs/list') {
          final pth = req.uri.queryParameters['path'] ?? '/';
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json;
          if (pth == '/') {
            req.response.write(
              jsonEncode({
                'ok': true,
                'path': '/',
                'items': [
                  {'name': 'quark', 'full_path': '/quark', 'is_dir': true, 'size': 0},
                  {'name': 'aliyun', 'full_path': '/aliyun', 'is_dir': true, 'size': 0},
                  {'name': 'gdrive', 'full_path': '/gdrive', 'is_dir': true, 'size': 0},
                ],
              }),
            );
          } else if (pth == '/gdrive/Pure Series/PureNote') {
            req.response.write(
              jsonEncode({
                'ok': true,
                'path': '/gdrive/Pure Series/PureNote',
                'items': [
                  {
                    'name': '_recording_sync_manifest.json',
                    'full_path': '/gdrive/Pure Series/PureNote/_recording_sync_manifest.json',
                    'is_dir': false,
                    'size': 2048,
                  },
                ],
              }),
            );
          } else {
            req.response.write(jsonEncode({'ok': true, 'path': pth, 'items': []}));
          }
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final client = CloudGlassBridgeClient(
        config: CloudGlassBridgeConfig(
          baseUrl: 'http://127.0.0.1:${server.port}',
          token: 'cgb_v100_test_token',
          vaultSyncRoot: '/gdrive/Pure Series/PureNote',
          mediaLibraryRoot: '/quark/Pure Series/PureView',
          useCompanionV1: true,
        ),
      );
      try {
        final roots = await client.listDirectory('/');
        expect(roots.map((e) => e.fullPath), containsAll(['/quark', '/aliyun', '/gdrive']));

        final noteFolder = await client.listDirectory('/gdrive/Pure Series/PureNote');
        expect(noteFolder.single.name, '_recording_sync_manifest.json');
        expect(noteFolder.single.isDir, isFalse);
        expect(recordedPaths, hasLength(2));
        expect(recordedPaths.first, contains('/v1/fs/list'));
      } finally {
        client.close();
      }
    },
  );
}
