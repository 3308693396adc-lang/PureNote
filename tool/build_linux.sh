#!/usr/bin/env bash
# Run inside Linux. Build in a fresh native filesystem, never in the Windows
# checkout's .dart_tool or build directory.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
# WSL inherits the Windows PATH, including a flutter shell shim pointing at
# a Windows Dart SDK. Only use a Flutter installation with a native Dart ELF.
export PATH="${PURENOTE_LINUX_FLUTTER_BIN:-/opt/purenote-build/flutter/bin}:$PATH"
export FLUTTER_SUPPRESS_ANALYTICS=true
flutter_bin=$(readlink -f "$(command -v flutter)")
dart_bin="$(dirname "$flutter_bin")/cache/dart-sdk/bin/dart"
if [[ ! -x "$dart_bin" ]] || ! file "$dart_bin" | grep -q 'ELF 64-bit.*x86-64'; then
  echo 'Set PURENOTE_LINUX_FLUTTER_BIN to the Linux x64 Flutter bin directory' >&2
  exit 1
fi
for cmd in dpkg-deb dpkg-shlibdeps clang++ cmake ninja pkg-config; do
  command -v "$cmd" >/dev/null
done
pkg-config --exists gtk+-3.0
if [[ ${1:-} == --check ]]; then
  flutter --no-version-check --version
  exit 0
fi
code=${1:?expected a reserved build number}
[[ "$code" =~ ^[1-9][0-9]*$ && $(dpkg --print-architecture) == amd64 ]]
version=$(sed -nE 's/^version: ([0-9.]+)\+([0-9]+)\r?$/\1+\2/p' "$repo/app/pubspec.yaml")
[[ "$version" == "1.0.0+$code" ]]
out="$repo/dist/codex-1.0.0-build$code"
[[ -d "$out/evidence" && ! -e "$out/PureNote-linux-amd64.deb" ]]
work=$(mktemp -d /tmp/purenote-linux.XXXXXXXX)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
mkdir app
cp -R "$repo"/app/{assets,lib,pubspec.yaml,pubspec.lock} app/
# Only take the runner source; plugin symlinks may point outside the checkout.
mkdir -p app/linux/flutter
cp -R "$repo"/app/linux/{CMakeLists.txt,runner} app/linux/
cp "$repo/app/linux/flutter/CMakeLists.txt" app/linux/flutter/
(
  cd app
  flutter --no-version-check pub get --enforce-lockfile
  flutter --no-version-check build linux --release --no-pub \
    --split-debug-info="$work/symbols"
)
bundle=app/build/linux/x64/release/bundle
test -x "$bundle/purenote"
test -s "$bundle/lib/libapp.so"
test -s "$bundle/data/flutter_assets/fonts/MaterialIcons-Regular.otf"
cmp app/assets/editor/editor.js "$bundle/data/flutter_assets/assets/editor/editor.js"
if find "$bundle" \( -iname '*.gguf' -o -iname '*.db' -o -iname '*.sqlite*' -o -iname '*.key' -o -iname '*.pem' -o -iname '*.jks' -o -iname '*.keystore' -o -name '.recording' -o -name 'app.json' \) -print -quit | grep -q .; then
  echo 'Unexpected application data in Linux payload' >&2
  exit 1
fi
mkdir -p pkg/{DEBIAN,opt/purenote,usr/bin,usr/share/applications,usr/share/pixmaps} debian
cp -a "$bundle/." pkg/opt/purenote/
ln -s ../../opt/purenote/purenote pkg/usr/bin/purenote
install -m644 app/assets/icon/app_icon.png pkg/usr/share/pixmaps/purenote.png
cat >pkg/usr/share/applications/purenote.desktop <<'DESKTOP'
[Desktop Entry]
Name=PureNote
Type=Application
Exec=/opt/purenote/purenote
Icon=purenote
Categories=Office;Utility;
Terminal=false
DESKTOP
cat >debian/control <<'SOURCE'
Source: purenote
Section: utils
Priority: optional
Maintainer: PureNote <purenote@localhost>

Package: purenote
Architecture: amd64
Description: PureNote local notebook
SOURCE
# Private Flutter libraries ship with the program. Require all system
# libraries to resolve, then derive their package/version requirements.
ldd pkg/opt/purenote/purenote pkg/opt/purenote/lib/*.so >ldd.log
if grep 'not found' ldd.log; then exit 1; fi
deps=$(dpkg-shlibdeps -O --ignore-missing-info -lpkg/opt/purenote/lib \
  pkg/opt/purenote/purenote pkg/opt/purenote/lib/*.so)
[[ "$deps" == shlibs:Depends=*libgtk-3* ]]
cat >pkg/DEBIAN/control <<CONTROL
Package: purenote
Version: $version
Architecture: amd64
Section: utils
Priority: optional
Maintainer: PureNote <purenote@localhost>
Depends: ${deps#shlibs:Depends=}, libgl1, libegl1, xdg-utils
Recommends: fonts-noto-cjk
Description: PureNote local notebook with Markdown editing
CONTROL
dpkg-deb --root-owner-group --build pkg purenote.deb
test "$(dpkg-deb -f purenote.deb Version)" = "$version"
dpkg-deb -x purenote.deb extracted
diff -qr --no-dereference pkg/opt extracted/opt
test -x extracted/usr/bin/purenote
cp -R symbols "$out/evidence/debug-symbols/linux"
cp ldd.log "$out/evidence/linux-ldd.log"
cp purenote.deb "$out/PureNote-linux-amd64.deb.tmp"
cmp purenote.deb "$out/PureNote-linux-amd64.deb.tmp"
mv "$out/PureNote-linux-amd64.deb.tmp" "$out/PureNote-linux-amd64.deb"
