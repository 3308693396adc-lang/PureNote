import json
from pathlib import Path
import re
import tempfile
import shutil
import unittest
from unittest.mock import patch
import zipfile

import release_guard as guard


class UpgradeGuardTests(unittest.TestCase):
    def test_arm64_candidate_and_public_name_have_the_same_strict_abi_gate(self):
        contract = guard.check_contract(guard.ROOT)
        version = (guard.ROOT / 'app/pubspec.yaml').read_text(encoding='utf-8')
        name, code = re.search(r'^version: (.+)\+(\d+)$', version, re.M).groups()
        cert = 'certificate SHA-256 digest: ' + contract['android_certificate_sha256']
        badge = f"package: name='{contract['android_application_id']}' versionCode='{code}' versionName='{name}'"

        def verify(path):
            with patch.object(guard.subprocess, 'check_output', side_effect=[cert, badge]):
                return guard.verify_apk(guard.ROOT, path, 'apksigner', 'aapt')

        with tempfile.TemporaryDirectory(prefix='purenote-abi-') as temp:
            candidate = Path(temp) / 'Recording-android.apk'
            public = Path(temp) / 'PureNote-android-arm64.apk'
            universal = Path(temp) / 'Recording-android-universal.apk'
            libs = ('libflutter.so', 'libapp.so', 'libpdfium.so', 'libpdfrx_pdfium_gate.so',
                    'libllama.so', 'libllamadart.so')
            with zipfile.ZipFile(candidate, 'w') as archive:
                for lib in libs:
                    archive.writestr('lib/arm64-v8a/' + lib, b'fixture')
                for asset in guard.REQUIRED_APK_FLUTTER_ASSETS:
                    data = b'[{"family":"MaterialIcons"}]' if asset.endswith('FontManifest.json') else b'x' * 2048
                    archive.writestr(asset, data)
            shutil.copyfile(candidate, public)
            self.assertEqual(verify(candidate), verify(public))
            self.assertEqual(verify(public)['version_code'], int(code))
            with zipfile.ZipFile(public, 'a') as archive:
                for abi in ('armeabi-v7a', 'x86_64'):
                    for lib in libs:
                        archive.writestr(f'lib/{abi}/{lib}', b'fixture')
            with self.assertRaisesRegex(ValueError, 'ABI inventory'):
                verify(public)
            shutil.copyfile(public, universal)
            self.assertEqual(verify(universal)['version_code'], int(code))

    def test_default_release_builds_only_windows_setup_and_android_arm64(self):
        script = (guard.ROOT / 'tool/build_release.ps1').read_text(encoding='utf-8-sig')
        apk_builds = [line for line in script.splitlines() if '$Flutter build apk ' in line]
        self.assertEqual(len(apk_builds), 1)
        self.assertIn('--target-platform android-arm64 ', apk_builds[0])
        self.assertIn("$env:RECORDING_ANDROID_ABI = 'arm64-v8a'", script)
        self.assertEqual(script.count('$Flutter build windows --release'), 1)
        self.assertNotIn('Recording-windows-portable.zip', script)
        self.assertNotIn('Recording-android-universal.apk', script)
        self.assertIn("'PureNote-android-arm64.apk' = 'PureNote-android-arm64.apk'", script)
        self.assertIn("'PureNote-windows-x64-setup.exe'", script)
        self.assertIn('verify-apk --root $seriesRoot --app note --apk $apk --require-strictly-greater-than-live', script)

    def test_snapshot_detects_loss_change_and_empty_book(self):
        with tempfile.TemporaryDirectory(prefix='recording-guard-') as temp:
            root = Path(temp)
            (root / 'empty book').mkdir()
            (root / 'history.md').write_text('真实历史数据', encoding='utf-8')
            before = guard.directory_snapshot(root)
            self.assertTrue(guard.compare(before, guard.directory_snapshot(root))['passed'])
            (root / 'history.md').write_text('changed', encoding='utf-8')
            (root / 'empty book').rmdir()
            after = guard.directory_snapshot(root)
            self.assertFalse(guard.compare(before, after)['passed'])
            self.assertEqual(guard.compare(before, after)['missing_directories'], ['empty book'])
            (root / 'history.md').unlink()
            self.assertEqual(guard.compare(before, guard.directory_snapshot(root))['missing'], ['history.md'])

    def test_portable_update_preserves_user_files_and_refuses_traversal(self):
        with tempfile.TemporaryDirectory(prefix='recording-guard-') as temp:
            root = Path(temp)
            target = root / 'installed'; target.mkdir()
            (target / 'my-record.md').write_bytes(b'do not replace')
            archive = root / 'update.zip'
            with zipfile.ZipFile(archive, 'w') as z:
                for name in guard.PAYLOAD: z.writestr('windows/' + name, b'new program')
            guard.portable_apply(archive, target)
            self.assertEqual((target / 'my-record.md').read_bytes(), b'do not replace')
            self.assertEqual((target / 'PureNote.exe').read_bytes(), b'new program')
            with zipfile.ZipFile(archive, 'a') as z: z.writestr('windows/../../escape.txt', b'bad')
            before = guard.directory_snapshot(target)
            with self.assertRaises(ValueError): guard.portable_apply(archive, target)
            self.assertEqual(before, guard.directory_snapshot(target))
            self.assertFalse((root / 'escape.txt').exists())

    def test_candidate_cannot_pass_with_missing_or_mismatched_upgrade_evidence(self):
        c = guard.read_json(guard.ROOT / 'release/upgrade_contract.json')
        old = {'application_id': c['android_application_id'], 'certificate_sha256': c['android_certificate_sha256'], 'version_code': 3}
        evidence = {'old_apk': old, 'new_apk': dict(old, version_code=4), 'checks': {k: True for k in guard.REQUIRED_CHECKS}}
        self.assertEqual(guard.gate(evidence, c)['status'], 'deliverable')
        evidence['checks']['android_physical_device'] = False
        self.assertEqual(guard.gate(evidence, c)['status'], 'candidate_not_accepted')
        evidence['checks']['android_physical_device'] = True
        evidence['new_apk']['version_code'] = 3
        self.assertIn('increasing_version_code', guard.gate(evidence, c)['pending'])
        evidence['new_apk']['certificate_sha256'] = 'wrong'
        self.assertIn('stable_certificate', guard.gate(evidence, c)['pending'])

    def test_calendar_releases_require_calendar_acceptance_in_addition_to_upgrade(self):
        c = guard.read_json(guard.ROOT / 'release/upgrade_contract.json')
        old = {'application_id': c['android_application_id'], 'certificate_sha256': c['android_certificate_sha256'], 'version_code': 5}
        evidence = {'old_apk': old, 'new_apk': dict(old, version_code=6), 'checks': {k: True for k in guard.REQUIRED_CHECKS}}
        self.assertEqual(set(guard.gate(evidence,c)['pending']),set(guard.CALENDAR_CHECKS))
        evidence['checks'].update({k: True for k in guard.CALENDAR_CHECKS})
        self.assertEqual(guard.gate(evidence,c)['status'],'deliverable')

    def test_reservation_is_monotonic_even_when_previous_build_failed(self):
        with tempfile.TemporaryDirectory(prefix='recording-guard-') as temp:
            root = Path(temp)
            (root / 'release').mkdir(); (root / 'app/lib').mkdir(parents=True)
            guard.write_json(root / 'release/build_history.json', {'last_allocated': 7, 'builds': []})
            (root / 'app/pubspec.yaml').write_text('name: recording\nversion: 1.0.2+3\n', encoding='utf-8')
            first = guard.reserve(root, '1.0.3')
            second = guard.reserve(root, '1.0.3')
            self.assertEqual((first['code'], second['code']), (8, 9))
            self.assertIn('1.0.3+9', (root / 'app/pubspec.yaml').read_text())
            self.assertIn('AppBuild 9', (root / 'release/version.iss').read_text())

    def test_audio_release_requires_real_audio_acceptance(self):
        c = guard.read_json(guard.ROOT / 'release/upgrade_contract.json')
        old = {'application_id': c['android_application_id'], 'certificate_sha256': c['android_certificate_sha256'], 'version_code': 8}
        checks = {k: True for k in (*guard.REQUIRED_CHECKS, *guard.CALENDAR_CHECKS)}
        evidence = {'old_apk': old, 'new_apk': dict(old, version_code=9), 'checks': checks}
        self.assertEqual(set(guard.gate(evidence,c)['pending']), set(guard.AUDIO_CHECKS))
        checks.update({k: True for k in guard.AUDIO_CHECKS})
        self.assertEqual(guard.gate(evidence,c)['status'], 'deliverable')
        checks['android_physical_recording'] = False
        self.assertIn('android_physical_recording', guard.gate(evidence,c)['pending'])

    def test_books_release_requires_drag_performance_and_real_display_evidence(self):
        c=guard.read_json(guard.ROOT/'release/upgrade_contract.json')
        old={'application_id':c['android_application_id'],'certificate_sha256':c['android_certificate_sha256'],'version_code':12}
        checks={k:True for k in (*guard.REQUIRED_CHECKS,*guard.CALENDAR_CHECKS,*guard.AUDIO_CHECKS)}
        evidence={'old_apk':old,'new_apk':dict(old,version_code=13),'checks':checks}
        self.assertEqual(set(guard.gate(evidence,c)['pending']),set(guard.BOOKS_CHECKS))
        checks.update({k:True for k in guard.BOOKS_CHECKS})
        checks['performance_targets']=False
        self.assertEqual(guard.gate(evidence,c)['pending'],['performance_targets'])

    def test_abi_inventory_requires_a_complete_engine_and_asr_per_architecture(self):
        with tempfile.TemporaryDirectory(prefix='recording-abi-') as temp:
            apk = Path(temp) / 'arm64.apk'
            with zipfile.ZipFile(apk, 'w') as z:
                for name in [
                    'libflutter.so',
                    'libapp.so',
                    'libpdfium.so',
                    'libpdfrx_pdfium_gate.so',
                    'libllamadart.so',
                    'libllama.so',
                ]:
                    z.writestr('lib/arm64-v8a/' + name, b'qa')
            self.assertEqual(set(guard.verify_apk_abis(apk, {'arm64-v8a'})), {'arm64-v8a'})
            with self.assertRaises(ValueError):
                guard.verify_apk_abis(apk, {'x86_64'})
            with zipfile.ZipFile(apk, 'a') as z:
                z.writestr('lib/x86_64/libflutter.so', b'qa')
            with self.assertRaises(ValueError):
                guard.verify_apk_abis(apk, {'arm64-v8a', 'x86_64'})
            # Removed recording/ASR libraries must be rejected even if core libs exist.
            stale_apk = Path(temp) / 'stale_audio.apk'
            with zipfile.ZipFile(stale_apk, 'w') as z:
                for name in [
                    'libflutter.so',
                    'libapp.so',
                    'libpdfium.so',
                    'libpdfrx_pdfium_gate.so',
                    'libllamadart.so',
                    'libllama.so',
                    'libsherpa-onnx-c-api.so',
                ]:
                    z.writestr('lib/arm64-v8a/' + name, b'qa')
            with self.assertRaises(ValueError):
                guard.verify_apk_abis(stale_apk, {'arm64-v8a'})

    def test_apk_flutter_assets_guard_blocks_missing_icons_and_recording_artifacts(self):
        with tempfile.TemporaryDirectory(prefix='recording-assets-') as temp:
            broken = Path(temp) / 'missing_assets.apk'
            with zipfile.ZipFile(broken, 'w') as z:
                z.writestr('AndroidManifest.xml', b'manifest')
            with self.assertRaisesRegex(ValueError, 'PN-BUG-001'):
                guard.verify_apk_flutter_assets(broken)

            manifest = json.dumps([
                {'family': 'MaterialIcons', 'fonts': [{'asset': 'fonts/MaterialIcons-Regular.otf'}]},
            ])
            good = Path(temp) / 'good_assets.apk'
            with zipfile.ZipFile(good, 'w') as z:
                z.writestr('assets/flutter_assets/AssetManifest.bin', b'bin')
                z.writestr('assets/flutter_assets/FontManifest.json', manifest.encode('utf-8'))
                z.writestr('assets/flutter_assets/fonts/MaterialIcons-Regular.otf', b'F' * 2048)
                z.writestr('assets/flutter_assets/assets/editor/editor.js', b'editor')
                z.writestr('assets/flutter_assets/assets/editor/index.html', b'<html></html>')
                z.writestr('assets/flutter_assets/assets/icon/app_icon.png', b'png')
                z.writestr('assets/flutter_assets/assets/fonts/DroidSansFallback.ttf', b'ttf')
            self.assertEqual(guard.verify_apk_flutter_assets(good), 7)

            with zipfile.ZipFile(good, 'a') as z:
                z.writestr('assets/flutter_assets/assets/licenses/SENSEVOICE_MODEL_LICENSE.txt', b'old')
            with self.assertRaisesRegex(ValueError, 'removed recording/ASR'):
                guard.verify_apk_flutter_assets(good)

    def test_current_identity_contract(self):
        guard.check_contract(guard.ROOT)

    def test_new_payload_requires_audio_libraries_but_old_portable_remains_an_upgrade_source(self):
        self.assertTrue(guard.REMOVED_AUDIO_PAYLOAD.isdisjoint(guard.PAYLOAD))
        self.assertNotIn('record_windows_plugin.dll', guard.PAYLOAD)
        self.assertNotIn('audioplayers_windows_plugin.dll', guard.PAYLOAD)
        self.assertNotIn('sherpa-onnx-c-api.dll', guard.PAYLOAD)
        self.assertNotIn('onnxruntime.dll', guard.PAYLOAD)
        with tempfile.TemporaryDirectory(prefix='recording-guard-') as temp:
            root = Path(temp)
            binary = root / 'binary'
            for name in guard.LEGACY_PAYLOAD:
                path = binary / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b'legacy')
            with self.assertRaises(ValueError):
                guard.validate_payload(binary)
            archive = root / 'old.zip'
            with zipfile.ZipFile(archive, 'w') as z:
                for name in guard.LEGACY_PAYLOAD:
                    z.writestr('windows/' + name, b'legacy')
            target = root / 'old-portable'
            target.mkdir()
            guard.portable_apply(archive, target)
            self.assertTrue((target / 'recording.exe').exists())
            prev_archive = root / 'prev-169.zip'
            with zipfile.ZipFile(prev_archive, 'w') as z:
                for name in guard.PDF_CJK_FONT_BASE_PAYLOAD:
                    z.writestr('windows/' + name, b'prev169')
            guard.portable_apply(prev_archive, target)
            self.assertTrue((target / 'data/flutter_assets/assets/fonts/DroidSansFallback.ttf').exists())

    def test_pdf_payload_is_required_and_phase1_portable_is_still_supported(self):
        self.assertTrue({'pdfium.dll', 'pdfrx_pdfium_gate.dll'} <= guard.PAYLOAD)
        with tempfile.TemporaryDirectory(prefix='recording-pdf-payload-') as temp:
            root = Path(temp)
            archive = root / 'phase1.zip'
            with zipfile.ZipFile(archive, 'w') as z:
                for name in guard.PHASE1_PAYLOAD:
                    z.writestr('windows/' + name, b'phase1')
            target = root / 'portable'
            target.mkdir()
            (target / 'user-note.md').write_text('keep')
            guard.portable_apply(archive, target)
            self.assertEqual((target / 'user-note.md').read_text(), 'keep')

    def test_brand_icon_payload_is_required_and_math_base_portable_is_still_supported(self):
        self.assertIn('data/flutter_assets/assets/icon/app_icon.png', guard.PAYLOAD)
        with tempfile.TemporaryDirectory(prefix='recording-brand-icon-') as temp:
            root = Path(temp)
            archive = root / 'math-base.zip'
            with zipfile.ZipFile(archive, 'w') as z:
                for name in guard.MATH_BASE_PAYLOAD:
                    z.writestr('windows/' + name, b'math-base')
            target = root / 'portable'
            target.mkdir()
            (target / 'user-note.md').write_text('keep')
            guard.portable_apply(archive, target)
            self.assertEqual((target / 'user-note.md').read_text(), 'keep')

    def test_local_llm_payload_is_required_and_brand_icon_portable_is_still_supported(self):
        self.assertTrue({'llamadart.dll', 'llama.dll', 'ggml.dll', 'ggml-cpu.dll', 'tsnet_bridge.dll'} <= guard.PAYLOAD)
        self.assertFalse(any(name.lower().endswith('.gguf') for name in guard.PAYLOAD))
        with tempfile.TemporaryDirectory(prefix='recording-local-llm-') as temp:
            root = Path(temp)
            archive = root / 'brand-icon.zip'
            with zipfile.ZipFile(archive, 'w') as z:
                for name in guard.BRAND_ICON_BASE_PAYLOAD:
                    z.writestr('windows/' + name, b'brand-icon')
            target = root / 'portable'
            target.mkdir()
            (target / 'user-note.md').write_text('keep')
            guard.portable_apply(archive, target)
            self.assertEqual((target / 'user-note.md').read_text(), 'keep')
            # Also verify upgrade from LOCAL_LLM_BASE_PAYLOAD portable ZIP
            archive2 = root / 'llm-base.zip'
            with zipfile.ZipFile(archive2, 'w') as z:
                for name in guard.LOCAL_LLM_BASE_PAYLOAD:
                    z.writestr('windows/' + name, b'llm-base')
            guard.portable_apply(archive2, target)
            self.assertEqual((target / 'user-note.md').read_text(), 'keep')

    def test_changed_windows_user_data_identity_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix='recording-guard-') as temp:
            root = Path(temp)
            for name in ['release/upgrade_contract.json', 'installer/Recording.iss',
                         'app/android/app/build.gradle.kts', 'app/windows/runner/Runner.rc',
                         'app/lib/settings/app_settings.dart', 'app/lib/main.dart',
                         'app/windows/runner/main.cpp']:
                target = root / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(guard.ROOT / name, target)
            resource = root / 'app/windows/runner/Runner.rc'
            resource.write_text(resource.read_text(encoding='utf-8').replace('"PureNote"', '"another-company"', 1), encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'user data identity'):
                guard.check_contract(root)
            # Restoring Runner.rc and dropping ImpellerSwitch::Disabled or RedirectionGuard escape must fail contract check.
            shutil.copy2(guard.ROOT / 'app/windows/runner/Runner.rc', resource)
            main_cpp = root / 'app/windows/runner/main.cpp'
            main_cpp.write_text(main_cpp.read_text(encoding='utf-8').replace('ImpellerSwitch::Disabled', 'ImpellerSwitch::Default'), encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Impeller'):
                guard.check_contract(root)
            shutil.copy2(guard.ROOT / 'app/windows/runner/main.cpp', main_cpp)
            main_cpp.write_text(main_cpp.read_text(encoding='utf-8').replace('TryEscapeRedirectionTrustPolicy', 'RemovedEscape'), encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'RedirectionGuard'):
                guard.check_contract(root)


class ScanReleaseTests(unittest.TestCase):
    def test_scan_release_requires_real_capabilities_and_preserves_old_gates(self):
        c=json.loads((guard.ROOT/'release/upgrade_contract.json').read_text())
        old={'application_id':c['android_application_id'],'certificate_sha256':c['android_certificate_sha256'],'version_code':15}
        checks={k:True for k in (*guard.REQUIRED_CHECKS,*guard.CALENDAR_CHECKS,*guard.AUDIO_CHECKS,*guard.BOOKS_CHECKS)}
        evidence={'old_apk':old,'new_apk':dict(old,version_code=16),'checks':checks}
        self.assertEqual(set(guard.gate(evidence,c)['pending']),set(guard.SCAN_CHECKS))
        checks.update({k:True for k in guard.SCAN_CHECKS});checks['ocr_offline_no_gms']=False
        self.assertEqual(guard.gate(evidence,c)['pending'],['ocr_offline_no_gms'])

    def test_phase1_requires_explicit_editor_ocr_chat_and_focus_evidence(self):
        c=json.loads((guard.ROOT/'release/upgrade_contract.json').read_text())
        old={'application_id':c['android_application_id'],'certificate_sha256':c['android_certificate_sha256'],'version_code':22}
        checks={k:True for k in (*guard.REQUIRED_CHECKS,*guard.CALENDAR_CHECKS,*guard.AUDIO_CHECKS,*guard.BOOKS_CHECKS,*guard.SCAN_CHECKS)}
        evidence={'old_apk':old,'new_apk':dict(old,version_code=23),'checks':checks}
        self.assertEqual(set(guard.gate(evidence,c)['pending']),set(guard.PHASE1_CHECKS))

if __name__ == '__main__': unittest.main()
