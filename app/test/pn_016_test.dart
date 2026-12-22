import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/direct/aliyun_direct_client.dart';
import 'package:recording/cloud/direct/direct_credentials_store.dart';

void main() {
  for (final code in [200, 500, 302, 404]) {
    test('OpenList QR refresh HTTP $code', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';
      const token = 'fixture+/= &?%1234567890123456789012345678901234567890';
      final requests = <Uri>[];
      final methods = <String>[];
      server.listen((req) async {
        requests.add(req.uri);
        methods.add(req.method);
        await req.drain<void>();
        final response = req.response;
        response.statusCode = req.method != 'GET' ? 404 : code;
        if (code == 302) response.headers.set('location', '$base/redirect');
        response.write(
          jsonEncode(
            code == 200
                ? {
                    'access_token': 'access',
                    'refresh_token': 'rotated',
                    'expires_in': 7200,
                  }
                : {
                    'text': code == 500
                        ? 'invalid refresh_token'
                        : 'echo ${req.uri}',
                  },
          ),
        );
        await response.close();
      });
      AliyunDirectCredentials? saved;
      final client = AliyunDirectClient(
        credentials: const AliyunDirectCredentials(refreshToken: token),
        openListRenewUrl: '$base/alicloud/renewapi',
        onCredentialsUpdated: (c) async {
          saved = c;
        },
      );
      addTearDown(client.close);
      if (code == 200) {
        expect(await client.ensureAccessToken(), 'access');
        expect(saved?.refreshToken, 'rotated');
        expect(await client.ensureAccessToken(), 'access');
      } else {
        await expectLater(
          client.ensureAccessToken(),
          throwsA(
            isA<HttpException>()
                .having(
                  (e) => e.message,
                  'reason',
                  contains(code == 500 ? '重新' : 'HTTP $code'),
                )
                .having(
                  (e) => e.toString(),
                  'redacted',
                  isNot(contains('fixture')),
                ),
          ),
        );
        expect(saved, isNull);
      }
      expect(methods, ['GET']);
      expect(requests.single.path, '/alicloud/renewapi');
      expect(requests.single.queryParameters, {
        'refresh_ui': token,
        'server_use': 'true',
        'driver_txt': 'alicloud_qr',
      });
    });
  }
}
