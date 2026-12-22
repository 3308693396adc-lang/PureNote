# 构建与隐私验收

PureNote 原创代码采用 [GNU AGPL 第 3 版](LICENSE)（AGPL-3.0-only）。第三方组件和字体遵循各自许可（见 `app/assets/licenses/`）。

## 环境准备

- Flutter（stable，需支持 Windows x64 与 Android arm64）
- Node.js 20+（用于打包与测试 `app/editor_web`）
- Go 1.22+（如需自行重新编译 `native/tsnet_bridge`）
- JDK 17、Android SDK / NDK（Android 构建）
- Visual Studio C++ 构建工具与 Inno Setup 6（Windows 安装包构建）
- Python 3.10+（发布检查脚本）

> 仓库内不包含任何签名密钥、密码或个人配置文件。自行构建 Android Release APK 时，请在仓外目录 `%USERPROFILE%\.recording-release\` 配置自己的签名材料与 `key.properties`（严禁提交进任何仓库）。

## 快速检查与测试

```powershell
# 1. 打包并测试 Web 富文本编辑器
cd app/editor_web
npm ci
./node_modules/.bin/esbuild src/editor.js --bundle --format=iife --minify --outfile=../assets/editor/editor.js
Copy-Item -LiteralPath index.html -Destination ../assets/editor/index.html -Force
node run_tests.mjs

# 2. Flutter 静态分析与单元测试
cd ..
flutter pub get
flutter analyze --no-pub
flutter test --no-pub

# 3. 发布守卫单元测试
cd ..
python -m unittest tool/test_release_guard.py
```

## 构建发行包

请确保路径中不含空格（如必要可使用 `subst` 虚拟盘），并提前配置环境变量 `ANDROID_HOME`、`JAVA_HOME`、`GRADLE_USER_HOME`：

```powershell
powershell -ExecutionPolicy Bypass -File tool/build_release.ps1 `
  -Flutter flutter -Python python -AndroidSdk $env:ANDROID_HOME -Java $env:JAVA_HOME -Inno ISCC.exe
```

构建产物默认包括 `PureNote-windows-x64-setup.exe`、`PureNote-android-arm64.apk` 及对应 `SHA256SUMS.txt`。
