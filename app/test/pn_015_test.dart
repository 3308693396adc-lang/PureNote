import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/direct/aliyun_direct_client.dart';
import 'package:recording/cloud/direct/direct_credentials_store.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _Storage extends DirectoryVaultFs {
  _Storage(super.root);
  bool rejectFile = false;
  @override
  Future<void> move(String from, String to) async {
    if (await Directory(resolve(from)).exists() ||
        (rejectFile && from.endsWith('b.md'))) {
      throw VaultAccessException('Failed to move to destination');
    }
    await super.move(from, to);
  }
}

void main() {
  for (final reject in [false, true]) {
    test(
      'SAF book transfer with rejected directory, file failure $reject',
      () async {
        final dir = await Directory.systemTemp.createTemp();
        addTearDown(() => dir.delete(recursive: true));
        final fs = _Storage(dir)..rejectFile = reject;
        await fs.ensureDir('English/Unit/Empty');
        for (final name in ['a', 'b']) {
          await fs.writeStringAtomic('English/Unit/$name.md', name);
        }
        final repo = VaultRepository(fs);
        await repo.init();
        if (reject) {
          await expectLater(
            repo.trashNotebook('English'),
            throwsA(isA<VaultAccessException>()),
          );
        } else {
          await repo.trashNotebook('English');
          expect(await fs.exists('English'), isFalse);
          final item = (await repo.trash()).single;
          expect(
            await fs.readString(
              '.recording/trash/${item.id}/payload/English/Unit/a.md',
            ),
            'a',
          );
          await repo.restoreTrash(item.id);
        }
        expect(await fs.exists('English/Unit/Empty'), isTrue);
        expect(await fs.readString('English/Unit/a.md'), 'a');
        expect(await fs.readString('English/Unit/b.md'), 'b');
      },
    );
  }
  for (final status in [400, 429, 403]) {
    test('Aliyun drive info HTTP $status', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final url = 'http://127.0.0.1:${server.port}';
      final calls = <String>[];
      server.listen((r) async {
        final body = jsonDecode(await utf8.decoder.bind(r).join());
        final renew = r.uri.path == '/renew';
        calls.add(
          '${r.method} ${r.uri.path} ${renew ? body['grant_type'] : r.headers.value('authorization')}',
        );
        final fail = calls.length == 1;
        r.response.statusCode = fail ? status : 200;
        r.response.write(
          jsonEncode(
            fail
                ? {'code': status == 400 ? 'AccessTokenInvalid' : 'Forbidden'}
                : renew
                ? {'access_token': 'new', 'expires_in': 3600}
                : {'resource_drive_id': 'drive'},
          ),
        );
        await r.response.close();
      });
      final client = AliyunDirectClient(
        apiBaseUrl: url,
        credentials: AliyunDirectCredentials(
          accessToken: 'old',
          refreshToken: 'test',
          oauthTokenUrl: '$url/renew',
        ),
      );
      addTearDown(client.close);
      if (status == 403) {
        await expectLater(
          client.verifyAndResolveDrive(),
          throwsA(
            isA<HttpException>().having(
              (e) => e.message,
              'status',
              contains('403'),
            ),
          ),
        );
      } else {
        expect((await client.verifyAndResolveDrive()).driveId, 'drive');
      }
      const info = 'POST /adrive/v1.0/user/getDriveInfo Bearer';
      expect(calls, [
        '$info old',
        if (status == 400) 'POST /renew refresh_token',
        if (status != 403) '$info ${status == 400 ? 'new' : 'old'}',
      ]);
    });
  }
}
