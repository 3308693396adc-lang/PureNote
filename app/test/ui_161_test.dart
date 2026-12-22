import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/settings/wallpaper_pref.dart';
import 'package:recording/theme/accent.dart';

void main() {
  test('accent and wallpaper settings round-trip without dropping old fields', () {
    final migrated = AppSettings.fromJson({
      'vaultPath': r'C:\vault',
      'futureFlag': true,
      'accent': 'red',
      'wallpapers': {
        'records': {'file': r'C:\wall\records.jpg', 'opacity': .4, 'blur': 3},
      },
    });
    expect(migrated.accent, 'obsidian');
    expect(accentColor('red', null), const Color(0xFF28354D));
    expect(
      accentColor(migrated.accent, migrated.accentHex),
      const Color(0xFF09090B),
    );
    expect(migrated.wallpaper('records').file, r'C:\wall\records.jpg');
    expect(migrated.wallpaper('assistant').enabled, isFalse);
    final savedMigrated = migrated.toJson();
    expect(savedMigrated['futureFlag'], isTrue);
    expect(savedMigrated['accent'], 'obsidian');

    final current = AppSettings.fromJson({
      'vaultPath': r'C:\vault',
      'paperThemeVersion': 3,
      'futureFlag': true,
      'accent': 'graphite',
    });
    expect(current.accent, 'graphite');
    expect(
      accentColor(current.accent, current.accentHex),
      const Color(0xFF28354D),
    );
    expect(current.toJson()['accent'], 'graphite');
    expect(normalizeAccentHex('#2f8f6b'), '2F8F6B');
    expect(normalizeAccentHex('nope'), isNull);
    expect(WallpaperPref.fromJson({'opacity': 2, 'blur': -1}).opacity, .72);
  });
}
