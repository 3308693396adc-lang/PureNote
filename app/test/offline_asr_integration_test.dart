import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Directory _repoRoot() {
  final cwd = Directory.current;
  if (File(p.join(cwd.path, 'pubspec.yaml')).existsSync()) {
    return cwd.parent;
  }
  return cwd;
}

void main() {
  test(
    'PN-BUG-001: pubspec, proguard and Android Gradle preserve MaterialIcons/editor assets and exclude offline ASR',
    () {
      final repo = _repoRoot();
      final pubspec = File(p.join(repo.path, 'app', 'pubspec.yaml')).readAsStringSync();
      final proguard = File(p.join(repo.path, 'app', 'android', 'app', 'proguard-rules.pro')).readAsStringSync();
      final mainKt = File(
        p.join(repo.path, 'app', 'android', 'app', 'src', 'main', 'kotlin', 'app', 'recording', 'recording', 'MainActivity.kt'),
      ).readAsStringSync();

      expect(pubspec, contains('uses-material-design: true'));
      expect(pubspec, contains('assets/editor/editor.js'));
      expect(pubspec, contains('assets/editor/index.html'));
      expect(pubspec, contains('assets/fonts/DroidSansFallback.ttf'));
      expect(pubspec, isNot(contains('sherpa_onnx')));
      expect(pubspec, isNot(contains('SENSEVOICE_MODEL_LICENSE')));
      expect(proguard, isNot(contains('sherpa.onnx')));
      expect(proguard, isNot(contains('llfbandit.record')));
      expect(proguard, isNot(contains('audioplayers')));
      expect(mainKt, isNot(contains('AudioRouteBridge')));
      expect(mainKt, isNot(contains('VideoMediaBridge')));
      expect(mainKt, isNot(contains('SystemTtsBridge')));
    },
  );

  test(
    'PN-BUG-001: build_release.ps1 reuses persistent virtual drive and clears cross-drive Flutter release cache before APK build',
    () {
      final repo = _repoRoot();
      final buildScript = File(p.join(repo.path, 'tool', 'build_release.ps1')).readAsStringSync();
      final guardScript = File(p.join(repo.path, 'tool', 'release_guard.py')).readAsStringSync();

      expect(buildScript, contains('Clear-StaleFlutterAndroidReleaseCache'));
      expect(buildScript, contains('MaterialIcons-Regular.otf'));
      expect(buildScript, contains('outputs.json'));
      expect(guardScript, contains('verify_apk_flutter_assets'));
      expect(guardScript, contains('REQUIRED_APK_FLUTTER_ASSETS'));
      expect(guardScript, contains('REMOVED_AUDIO_PAYLOAD'));
    },
  );
}
