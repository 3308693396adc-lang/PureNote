"""Release identity, payload, and no-loss upgrade checks. Never reads a plaintext key."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import tarfile
import tempfile
from datetime import datetime, timezone
import zipfile

ROOT = Path(__file__).resolve().parents[1]
LEGACY_PAYLOAD = frozenset('''dartjni.dll
flutter_windows.dll
native_assets.json
recording.exe
webview_flutter_windows_plugin.dll
WebView2Loader.dll
data/app.so
data/icudtl.dat
data/flutter_assets/AssetManifest.bin
data/flutter_assets/FontManifest.json
data/flutter_assets/NativeAssetsManifest.json
data/flutter_assets/NOTICES.Z
data/flutter_assets/assets/editor/editor.js
data/flutter_assets/assets/editor/index.html
data/flutter_assets/fonts/MaterialIcons-Regular.otf
data/flutter_assets/packages/cupertino_icons/assets/CupertinoIcons.ttf
data/flutter_assets/shaders/ink_sparkle.frag
data/flutter_assets/shaders/stretch_effect.frag'''.splitlines())

# Explicit reviewed additions for local microphone, playback and offline ASR.
# Historical portable ZIPs remain valid for reproducible old-to-new upgrades.
PHASE1_PAYLOAD = LEGACY_PAYLOAD | frozenset(('record_windows_plugin.dll',
    'audioplayers_windows_plugin.dll', 'sherpa-onnx-c-api.dll', 'onnxruntime.dll',
    'data/flutter_assets/assets/licenses/SENSEVOICE_MODEL_LICENSE.txt',
    'data/flutter_assets/packages/record_web/assets/js/record.fixwebmduration.js',
    'data/flutter_assets/packages/record_web/assets/js/record.worklet.js'))

# Phase 2 PDF reader dependencies, identified in NativeAssetsManifest and the
# Flutter plugin registrant. Keep the previous exact payload as an update source.
BUILD49_PAYLOAD = PHASE1_PAYLOAD | frozenset(('pdfium.dll', 'pdfrx_pdfium_gate.dll',
    'url_launcher_windows_plugin.dll',
    'data/flutter_assets/packages/material_ui/shaders/ink_sparkle.frag'))

# flutter_math_fork 0.7.4: reviewed bundled fonts, not arbitrary new payloads.
MATH_PAYLOAD = frozenset(
    'data/flutter_assets/packages/flutter_math_fork/lib/katex_fonts/fonts/KaTeX_' + name + '.ttf'
    for name in ('AMS-Regular', 'Caligraphic-Bold', 'Caligraphic-Regular',
                 'Fraktur-Bold', 'Fraktur-Regular', 'Main-Bold', 'Main-BoldItalic',
                 'Main-Italic', 'Main-Regular', 'Math-BoldItalic', 'Math-Italic',
                 'SansSerif-Bold', 'SansSerif-Italic', 'SansSerif-Regular',
                 'Script-Regular', 'Size1-Regular', 'Size2-Regular',
                 'Size3-Regular', 'Size4-Regular', 'Typewriter-Regular'))
MATH_BASE_PAYLOAD = BUILD49_PAYLOAD | MATH_PAYLOAD

# Bundled app launcher icon used in home top bar and brand seals.
BRAND_ICON_PAYLOAD = frozenset(('data/flutter_assets/assets/icon/app_icon.png',))
BRAND_ICON_BASE_PAYLOAD = MATH_BASE_PAYLOAD | BRAND_ICON_PAYLOAD

# Local offline Qwen LLM runtime (llamadart / llama.cpp CPU compact + MSVC runtime).
# Weights (.gguf) are strictly downloaded on demand into user data, NEVER bundled.
LOCAL_LLM_PAYLOAD = frozenset((
    'ggml-base.dll',
    'ggml-cpu.dll',
    'ggml.dll',
    'llama-common.dll',
    'llama.dll',
    'llamadart.dll',
    'msvcp140.dll',
    'mtmd.dll',
    'vcomp140.dll',
    'vcruntime140.dll',
    'vcruntime140_1.dll',
))
LOCAL_LLM_BASE_PAYLOAD = BRAND_ICON_BASE_PAYLOAD | LOCAL_LLM_PAYLOAD

# Embedded userspace Tailscale (tsnet) Go c-shared bridge DLL (no system VPN conflict).
TSNET_PAYLOAD = frozenset(('tsnet_bridge.dll',))
TSNET_BASE_PAYLOAD = LOCAL_LLM_BASE_PAYLOAD | TSNET_PAYLOAD

# PDF preserved-export embedded CJK fallback font and Apache-2.0 license notice.
PDF_CJK_FONT_PAYLOAD = frozenset((
    'data/flutter_assets/assets/fonts/DroidSansFallback.ttf',
    'data/flutter_assets/assets/licenses/DROID_SANS_FALLBACK_NOTICE.txt',
))
PDF_CJK_FONT_BASE_PAYLOAD = TSNET_BASE_PAYLOAD | PDF_CJK_FONT_PAYLOAD

# Removed recording, playback and offline ASR plugins/assets (pure-notes build).
REMOVED_AUDIO_PAYLOAD = frozenset((
    'record_windows_plugin.dll',
    'audioplayers_windows_plugin.dll',
    'sherpa-onnx-c-api.dll',
    'onnxruntime.dll',
    'data/flutter_assets/assets/licenses/SENSEVOICE_MODEL_LICENSE.txt',
    'data/flutter_assets/packages/record_web/assets/js/record.fixwebmduration.js',
    'data/flutter_assets/packages/record_web/assets/js/record.worklet.js',
))
LEGACY_RECORDING_EXE_PAYLOAD = PDF_CJK_FONT_BASE_PAYLOAD - REMOVED_AUDIO_PAYLOAD
PAYLOAD = (LEGACY_RECORDING_EXE_PAYLOAD - frozenset(('recording.exe',))) | frozenset(('PureNote.exe',))

# Critical Flutter assets required in every Android APK (guards PN-BUG-001 icon/asset loss).
REQUIRED_APK_FLUTTER_ASSETS = frozenset((
    'assets/flutter_assets/AssetManifest.bin',
    'assets/flutter_assets/FontManifest.json',
    'assets/flutter_assets/fonts/MaterialIcons-Regular.otf',
    'assets/flutter_assets/assets/editor/editor.js',
    'assets/flutter_assets/assets/editor/index.html',
    'assets/flutter_assets/assets/icon/app_icon.png',
    'assets/flutter_assets/assets/fonts/DroidSansFallback.ttf',
))
FORBIDDEN_APK_RECORDING_TOKENS = (
    'libsherpa-onnx-c-api.so',
    'libsherpa-onnx-cxx-api.so',
    'libonnxruntime.so',
    'sensevoice_model_license.txt',
    'packages/record_web/',
)


def read_json(path):
    return json.loads(Path(path).read_text(encoding='utf-8-sig'))


def write_json(path, data):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + '.tmp')
    temporary.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    os.replace(temporary, path)


def digest(path):
    with Path(path).open('rb') as stream:
        return stream_digest(stream)


def stream_digest(stream):
    h = hashlib.sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b''):
        h.update(block)
    return h.hexdigest()


def safe_relative(name):
    if '\\' in name or ':' in name or name.startswith('/'):
        raise ValueError('Unsafe relative path')
    path = PurePosixPath(name)
    if '..' in path.parts or not path.parts:
        raise ValueError('Unsafe relative path')
    return path.as_posix()


def reserve(root, version):
    """Commit a code before work; failed builds consume it too. Exclusive lock prevents races."""
    if not re.fullmatch(r'\d+\.\d+\.\d+', version):
        raise ValueError('Expected numeric major.minor.patch')
    root = Path(root)
    lock = root / 'release/build.lock'
    lock.touch(exist_ok=False)
    # Keep an exclusive sentinel without holding a Windows file handle open.
    try:
        history = read_json(root / 'release/build_history.json')
        pubspec = root / 'app/pubspec.yaml'
        text = pubspec.read_text(encoding='utf-8')
        current = int(re.search(r'^version: [^\n]+\+(\d+)\s*$', text, re.M)[1])
        code = max(current, history['last_allocated']) + 1
        if code >= 2100000000:
            raise ValueError('Android versionCode limit reached')
        history['last_allocated'] = code
        history['builds'].append({'version': version, 'code': code, 'status': 'reserved_candidate',
                                  'utc': datetime.now(timezone.utc).isoformat()})
        # History is persisted first; an interrupted version update cannot reuse the code.
        write_json(root / 'release/build_history.json', history)
        pubspec.write_text(re.sub(r'^version: .+$', f'version: {version}+{code}', text, flags=re.M), encoding='utf-8')
        (root / 'app/lib/release_info.dart').write_text(
            f"// Generated by tool/release_guard.py reserve.\nconst releaseVersion = '{version}';\nconst releaseBuild = {code};\n", encoding='utf-8')
        (root / 'release/version.iss').write_text(
            f'#define AppVersion "{version}"\n#define AppBuild {code}\n', encoding='utf-8')
        return {'version': version, 'code': code, 'directory': str(root / f'dist/codex-{version}-build{code}')}
    finally:
        lock.unlink()


def check_contract(root):
    root = Path(root)
    c = read_json(root / 'release/upgrade_contract.json')
    gradle = (root / 'app/android/app/build.gradle.kts').read_text(encoding='utf-8')
    installer = (root / 'installer/Recording.iss').read_text(encoding='utf-8')
    if f'applicationId = "{c["android_application_id"]}"' not in gradle:
        raise ValueError('Android applicationId changed')
    if 'signingConfig = signingConfigs.getByName("release")' not in gradle:
        raise ValueError('Release signing configuration missing')
    if 'AppId={' + c['windows_app_id'] not in installer:
        raise ValueError('Windows AppId changed')
    if f'DefaultDirName={c["windows_default_directory"]}' not in installer:
        raise ValueError('Windows default directory changed')
    if '[UninstallDelete]' in installer or '[InstallDelete]' in installer:
        raise ValueError('Data-deleting installer sections require review')
    resource = (root / 'app/windows/runner/Runner.rc').read_text(encoding='utf-8')
    for field, expected in [
        ('CompanyName', c['windows_company_name']),
        ('ProductName', c['windows_product_name']),
        ('OriginalFilename', c.get('windows_executable', 'PureNote.exe')),
    ]:
        if not re.search(r'VALUE\s+"' + field + r'",\s*"' + re.escape(expected) + '"', resource):
            raise ValueError('Windows user data identity changed: ' + field)
    settings = (root / 'app/lib/settings/app_settings.dart').read_text(encoding='utf-8')
    if 'await getApplicationSupportDirectory()' not in settings or not re.search(r"File\(p.join\(dir.path,\s*'app.json'\)\)", settings):
        raise ValueError('Settings location changed; a compatible migration and contract review are required')
    main_dart_path = root / 'app/lib/main.dart'
    if main_dart_path.is_file():
        main_dart = main_dart_path.read_text(encoding='utf-8')
        if 'LegacyDataMigration.migrateWindowsSupportDirIfNeeded' not in main_dart:
            raise ValueError('Missing non-destructive Windows legacy support directory migration in main.dart')
    main_cpp_path = root / 'app/windows/runner/main.cpp'
    if main_cpp_path.is_file():
        main_cpp = main_cpp_path.read_text(encoding='utf-8')
        if 'ImpellerSwitch::Disabled' not in main_cpp:
            raise ValueError('Windows runner must disable experimental Impeller (PN-BUG-040)')
        if 'HasEnforcedRedirectionTrustPolicy' not in main_cpp or 'TryEscapeRedirectionTrustPolicy' not in main_cpp:
            raise ValueError('Windows runner must escape Inno Setup RedirectionGuard (PN-BUG-041)')
    return c


def directory_snapshot(root):
    root = Path(root).resolve(strict=True)
    result = {'root': str(root), 'directories': [], 'files': {}}
    for path in sorted(root.rglob('*')):
        if path.is_symlink():
            raise ValueError('Snapshot refuses symbolic links')
        relative = path.relative_to(root).as_posix()
        if path.is_dir():
            result['directories'].append(relative)
        elif path.is_file():
            result['files'][relative] = digest(path)
    return result


def android_snapshot(adb, serial, remote):
    result = {'root': remote, 'device': serial, 'directories': [], 'files': {}}
    parent, name = remote.rsplit('/', 1)
    if not re.fullmatch(r'/[A-Za-z0-9/_-]+', remote):
        raise ValueError('Unsupported remote path')
    with tempfile.TemporaryFile() as archive:
        subprocess.run([adb, '-s', serial, 'exec-out', 'tar', '-cf', '-', '-C', parent, name], stdout=archive, check=True)
        archive.seek(0)
        with tarfile.open(fileobj=archive) as tar:
            for member in tar:
                parts = PurePosixPath(member.name).parts
                if not parts or parts[0] != name or '..' in parts or member.issym() or member.islnk():
                    raise ValueError('Unsafe Android snapshot entry')
                if len(parts) == 1:
                    continue
                relative = safe_relative('/'.join(parts[1:]))
                if member.isfile():
                    result['files'][relative] = stream_digest(tar.extractfile(member))
                elif member.isdir():
                    result['directories'].append(relative)
    result['directories'].sort()
    return result


def compare(before, after):
    missing = sorted(set(before['files']) - set(after['files']))
    changed = sorted(p for p in before['files'] if p in after['files'] and before['files'][p] != after['files'][p])
    missing_dirs = sorted(set(before['directories']) - set(after['directories']))
    result = {'passed': not (missing or changed or missing_dirs), 'old_files': len(before['files']),
              'old_directories': len(before['directories']), 'missing': missing, 'changed': changed,
              'missing_directories': missing_dirs}
    return result


def validate_payload(directory):
    directory = Path(directory)
    paths = [p for p in directory.rglob('*') if p.is_file()]
    actual = {p.relative_to(directory).as_posix() for p in paths}
    if any(name.lower().endswith(('.gguf', '.gguf.part')) for name in actual):
        raise ValueError('GGUF model weights must not be bundled into installers')
    if actual != PAYLOAD or any(p.is_symlink() for p in directory.rglob('*')):
        raise ValueError(f'Unexpected or missing payload files: {sorted(actual ^ PAYLOAD)}')
    return paths


def portable_apply(archive_path, target):
    """Preflight entire ZIP; only replace program files. Unknown target content is retained."""
    target = Path(target).resolve(strict=True)
    with zipfile.ZipFile(archive_path) as archive:
        members = [m for m in archive.infolist() if not m.is_dir()]
        names = [safe_relative(m.filename) for m in members]
        allowed = tuple({'windows/' + p for p in payload}
                        for payload in (PAYLOAD, LEGACY_RECORDING_EXE_PAYLOAD, PDF_CJK_FONT_BASE_PAYLOAD, TSNET_BASE_PAYLOAD, LOCAL_LLM_BASE_PAYLOAD, BRAND_ICON_BASE_PAYLOAD, MATH_BASE_PAYLOAD, BUILD49_PAYLOAD, PHASE1_PAYLOAD, LEGACY_PAYLOAD))
        if len(names) != len(set(names)) or set(names) not in allowed:
            raise ValueError('ZIP does not match the program payload contract')
        for m in members:
            if (m.external_attr >> 16) & 0o170000 == 0o120000:
                raise ValueError('Symbolic links are not supported')
            destination = target / m.filename.removeprefix('windows/')
            if not destination.resolve().is_relative_to(target):
                raise ValueError('Target escaped portable directory')
            for parent in [destination, *destination.parents]:
                if parent == target.parent:
                    break
                if parent.is_symlink():
                    raise ValueError('Symbolic links are not supported')
        if archive.testzip() is not None:
            raise ValueError('ZIP CRC failed')
        for m in members:
            destination = target / m.filename.removeprefix('windows/')
            destination.parent.mkdir(parents=True, exist_ok=True)
            # Staging next to the destination keeps replacement on the same filesystem.
            with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False, prefix='.recording-update-') as tmp:
                temporary = Path(tmp.name)
                with archive.open(m) as source:
                    shutil.copyfileobj(source, tmp)
            try:
                os.replace(temporary, destination)
            finally:
                temporary.unlink(missing_ok=True)


def verify_apk_abis(apk, expected):
    with zipfile.ZipFile(apk) as archive:
        inventory = {}
        for name in archive.namelist():
            parts = PurePosixPath(name).parts
            if len(parts) == 3 and parts[0] == 'lib' and name.endswith('.so'):
                inventory.setdefault(parts[1], set()).add(parts[2])
        if set(inventory) != set(expected):
            raise ValueError('APK ABI inventory differs from the declared distribution')
        required = {'libflutter.so', 'libapp.so', 'libpdfium.so', 'libpdfrx_pdfium_gate.so'}
        for abi, libs in inventory.items():
            if not required.issubset(libs):
                raise ValueError(f'APK ABI {abi} is missing required Flutter/PDF libraries: {sorted(required - libs)}')
            if abi in {'arm64-v8a', 'x86_64'}:
                llm_required = {'libllamadart.so', 'libllama.so'}
                if not llm_required.issubset(libs):
                    raise ValueError(f'APK ABI {abi} is missing local LLM runtime libraries: {sorted(llm_required - libs)}')
            forbidden_libs = sorted(lib for lib in libs if lib in {'libsherpa-onnx-c-api.so', 'libsherpa-onnx-cxx-api.so', 'libonnxruntime.so'})
            if forbidden_libs:
                raise ValueError(f'APK ABI {abi} still bundles removed recording/ASR libraries: {forbidden_libs}')
        return {abi: sorted(libs) for abi, libs in inventory.items()}


def verify_apk_flutter_assets(apk):
    """Ensure Flutter assets (including MaterialIcons font & editor) are bundled and non-empty."""
    with zipfile.ZipFile(apk) as archive:
        infos = {info.filename: info for info in archive.infolist()}
        names = set(infos)
        missing = sorted(REQUIRED_APK_FLUTTER_ASSETS - names)
        if missing:
            raise ValueError(f'APK is missing required Flutter assets (PN-BUG-001): {missing}')
        for req in REQUIRED_APK_FLUTTER_ASSETS:
            if infos[req].file_size <= 0:
                raise ValueError(f'APK Flutter asset is empty: {req}')
        icon_font = 'assets/flutter_assets/fonts/MaterialIcons-Regular.otf'
        if infos[icon_font].file_size < 1024:
            raise ValueError(f'APK MaterialIcons font looks truncated ({infos[icon_font].file_size} bytes)')
        manifest = json.loads(archive.read('assets/flutter_assets/FontManifest.json').decode('utf-8'))
        families = {entry.get('family') for entry in manifest if isinstance(entry, dict)}
        if 'MaterialIcons' not in families:
            raise ValueError('APK FontManifest.json does not declare MaterialIcons family')
        forbidden_hits = sorted(
            name for name in names
            if any(tok in name.lower() for tok in FORBIDDEN_APK_RECORDING_TOKENS)
        )
        if forbidden_hits:
            raise ValueError(f'APK still bundles removed recording/ASR artifacts: {forbidden_hits[:10]}')
        return sum(1 for n in names if n.startswith('assets/flutter_assets/'))


def verify_apk(root, apk, apksigner, aapt):
    c = check_contract(root)
    cert = subprocess.check_output([apksigner, 'verify', '--print-certs', str(apk)], text=True, encoding='utf-8', errors='replace')
    certificate = re.search(r'certificate SHA-256 digest: ([0-9a-fA-F]+)', cert)
    if not certificate or certificate[1].lower() != c['android_certificate_sha256']:
        raise ValueError('APK signing certificate mismatch; do not uninstall the old app')
    badging = subprocess.check_output([aapt, 'dump', 'badging', str(apk)], text=True, encoding='utf-8', errors='replace')
    match = re.search(r"package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", badging)
    version = re.search(r'^version: (.+)\+(\d+)$', (Path(root) / 'app/pubspec.yaml').read_text(encoding='utf-8'), re.M)
    if not match or match[1] != c['android_application_id'] or int(match[2]) <= c['baseline_version_code']:
        raise ValueError('APK identity/version is incompatible')
    if (match[3], match[2]) != (version[1], version[2]):
        raise ValueError('APK actual version differs from source version')
    with zipfile.ZipFile(apk) as archive:
        if archive.testzip():
            raise ValueError('APK CRC failed')
        forbidden = {'deepseek.key', 'app.json', 'key.properties'}
        for name in archive.namelist():
            if name.lower().endswith(('.gguf', '.gguf.part')):
                raise ValueError('GGUF model weights must not be bundled into APK')
            if any(p.lower() in forbidden for p in PurePosixPath(name).parts) or name.lower().endswith(('.jks', '.keystore', '.p12')):
                raise ValueError('Private runtime/signing material in package')
    if int(match[2]) >= 13:
        arm64_names = {'Recording-android.apk', 'PureNote-android-arm64.apk'}
        expected = {'arm64-v8a'} if Path(apk).name in arm64_names else {'arm64-v8a', 'armeabi-v7a', 'x86_64'}
        verify_apk_abis(apk, expected)
    flutter_assets_count = verify_apk_flutter_assets(apk)
    return {'application_id': match[1], 'version_code': int(match[2]), 'version': match[3],
            'certificate_sha256': certificate[1].lower(), 'crc_passed': True,
            'flutter_assets_count': flutter_assets_count}


REQUIRED_CHECKS = ('android_install_r', 'android_data_unchanged', 'android_settings_retained',
                   'android_edit_save_reopen', 'android_covers_retained', 'android_physical_device',
                   'windows_same_path_install', 'windows_data_unchanged', 'windows_settings_retained',
                   'windows_edit_save_reopen', 'portable_same_path_update', 'portable_user_files_retained',
                   'flutter_test', 'flutter_analyze', 'release_guard_test')


CALENDAR_CHECKS = ('home_sections', 'calendar_crud', 'calendar_recurrence',
                   'calendar_persistence', 'calendar_backup_restore', 'calendar_today_indicator')

AUDIO_CHECKS = ('audio_capture_playback', 'offline_transcription', 'recording_persistence',
                'recording_backup_restore', 'ai_custom_style_prompt', 'ai_recording_summary',
                'recording_interruption_recovery', 'android_physical_recording')

BOOKS_CHECKS = ('books_hierarchy', 'books_migration', 'mixed_manual_order',
                'drag_cross_level', 'breadcrumb_navigation', 'move_recovery',
                'performance_profile', 'performance_targets', 'size_inventory',
                'physical_refresh_profile')

SCAN_CHECKS = ('scan_camera', 'scan_gallery', 'ocr_chinese', 'ocr_english',
               'ocr_mixed', 'ocr_offline_no_gms', 'ocr_insert_undo_save',
               'scan_ai_capabilities', 'scan_ai_real_response', 'calendar_resize',
               'view_settings_persistence', 'calendar_long_press', 'toolbar_accessibility')

PHASE1_CHECKS = ('editor_colors_roundtrip', 'annotation_anchors_recovery', 'long_note_navigation',
                 'ai_table_stream_render', 'chat_reopen_recovery', 'chat_history_delete',
                 'photo_crop_redaction_pixels', 'ocr_photograph_quality', 'focus_recovery_statistics',
                 'android_phase1_interactions', 'windows_phase1_interactions')


def gate(evidence, contract):
    missing = [key for key in REQUIRED_CHECKS if evidence.get('checks', {}).get(key) is not True]
    old, new = evidence.get('old_apk', {}), evidence.get('new_apk', {})
    if isinstance(new.get('version_code'), int) and new['version_code'] >= 6:
        missing += [key for key in CALENDAR_CHECKS if evidence.get('checks', {}).get(key) is not True]
    if isinstance(new.get('version_code'), int) and new['version_code'] >= 9:
        missing += [key for key in AUDIO_CHECKS if evidence.get('checks', {}).get(key) is not True]
    if isinstance(new.get('version_code'), int) and new['version_code'] >= 13:
        missing += [key for key in BOOKS_CHECKS if evidence.get('checks', {}).get(key) is not True]
    if isinstance(new.get('version_code'), int) and new['version_code'] >= 16:
        missing += [key for key in SCAN_CHECKS if evidence.get('checks', {}).get(key) is not True]
    if isinstance(new.get('version_code'), int) and new['version_code'] >= 23:
        missing += [key for key in PHASE1_CHECKS if evidence.get('checks', {}).get(key) is not True]
    if old.get('application_id') != contract['android_application_id'] or new.get('application_id') != old.get('application_id'):
        missing.append('stable_application_id')
    if old.get('certificate_sha256') != contract['android_certificate_sha256'] or new.get('certificate_sha256') != old.get('certificate_sha256'):
        missing.append('stable_certificate')
    if not isinstance(new.get('version_code'), int) or new.get('version_code', 0) <= old.get('version_code', 0):
        missing.append('increasing_version_code')
    return {'status': 'deliverable' if not missing else 'candidate_not_accepted', 'pending': missing}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    p = sub.add_parser('reserve'); p.add_argument('version')
    sub.add_parser('contract')
    p = sub.add_parser('snapshot'); p.add_argument('directory'); p.add_argument('output')
    p = sub.add_parser('android-snapshot'); p.add_argument('adb'); p.add_argument('serial'); p.add_argument('remote'); p.add_argument('output')
    p = sub.add_parser('compare'); p.add_argument('before'); p.add_argument('after'); p.add_argument('output')
    p = sub.add_parser('portable-apply'); p.add_argument('archive'); p.add_argument('target')
    p = sub.add_parser('payload'); p.add_argument('directory')
    p = sub.add_parser('apk'); p.add_argument('apk'); p.add_argument('apksigner'); p.add_argument('aapt'); p.add_argument('output')
    p = sub.add_parser('gate'); p.add_argument('evidence'); p.add_argument('output')
    args = parser.parse_args()
    command = args.command
    result = None
    if command == 'reserve': result = reserve(ROOT, args.version)
    elif command == 'contract': check_contract(ROOT); result = {'contract': 'passed'}
    elif command == 'snapshot': write_json(args.output, directory_snapshot(args.directory))
    elif command == 'android-snapshot': write_json(args.output, android_snapshot(args.adb, args.serial, args.remote))
    elif command == 'compare':
        result = compare(read_json(args.before), read_json(args.after)); write_json(args.output, result)
    elif command == 'portable-apply': portable_apply(args.archive, args.target); result = {'applied': True}
    elif command == 'payload': result = {'payload_files': len(validate_payload(args.directory))}
    elif command == 'apk':
        result = verify_apk(ROOT, args.apk, args.apksigner, args.aapt); write_json(args.output, result)
    elif command == 'gate':
        result = gate(read_json(args.evidence), read_json(ROOT / 'release/upgrade_contract.json')); write_json(args.output, result)
    if result: print(json.dumps(result, ensure_ascii=False))
    if result and (result.get('passed') is False or result.get('status') == 'candidate_not_accepted'):
        raise SystemExit(2)


if __name__ == '__main__': main()
