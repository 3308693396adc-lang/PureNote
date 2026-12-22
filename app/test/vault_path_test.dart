import 'package:flutter_test/flutter_test.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/vault/vault_fs.dart';

void main() {
  test('vault paths reject traversal', () {
    expect(normalizeVaultRelative(r'记录\未命名.md'), '记录/未命名.md');
    expect(normalizeVaultRelative('.recording/meta.json'), '.recording/meta.json');
    expect(normalizeVaultRelative(''), '');
    expect(() => normalizeVaultRelative('../secret.md'), throwsArgumentError);
    expect(() => normalizeVaultRelative('/etc/passwd'), throwsArgumentError);
    expect(() => normalizeVaultRelative('a/./b.md'), throwsArgumentError);
  });

  test('settings json keeps the folder grant and omits the api key', () {
    final settings = AppSettings(
      vaultPath: r'C:\Users\Example\Documents\Recording',
      vaultUri: 'content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FRecording',
      vaultLabel: 'Documents/Recording',
    );
    final json = settings.toJson();
    expect(json['vaultLabel'], 'Documents/Recording');
    expect(json['vaultUri'], contains('Documents'));
    expect(json.keys, isNot(contains('apiKey')));
    expect(json.keys, isNot(contains('key')));
    expect(json.values.join(), isNot(contains('sk-')));
  });
}
