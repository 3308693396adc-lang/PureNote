# Recording Flutter 工程

本地优先的 Windows / Android 记录工具，继续使用 Grok 原有 Flutter、TipTap、Markdown、OOXML 与 SAF 架构。

- [接管记录](CODEX_HANDOVER.md)：首次检查与检查点。
- [验收报告](CODEX_FINAL_ACCEPTANCE_REPORT.md)：实际证据、候选包和未通过项。
- [1.0.2 UI/UX 验收](CODEX_UI_UX_ACCEPTANCE_1.0.2.md)：统一设置、菜单、界面规范及真实交互结果。
- [无损升级规范](../docs/UPGRADE_COMPATIBILITY.md)：固定身份、版本号分配、同目录更新、实际升级证据与发布门禁。
- [日历数据规范](../docs/CALENDAR_DATA_V1.md)：本地日期、重复与完成状态、整库备份及兼容边界。

在此目录执行 `flutter test`、`flutter analyze`。正式构建应从上层项目目录执行 `./tool/build_release.ps1 -Version 1.1.0`，自动分配新的 versionCode 并同步三端版本；失败编号也不复用，不能直接运行旧的 APK 发布命令。本机 Flutter、JDK、Android SDK 分别位于 `F:\dev\flutter`、`F:\dev\jdk17`、`F:\dev\android-sdk`。Android 构建复用项目外既有签名配置，缺少签名时失败，不回退 debug；不得生成或覆盖用户密钥。

修改编辑器后在 `editor_web` 执行：

```powershell
& .\node_modules\.bin\esbuild.cmd src/editor.js --bundle --format=iife --minify --outfile=../assets/editor/editor.js
node roundtrip.mjs
```

当前版本 1.0.0。构建脚本把安装器、便携 ZIP、ARM64 主 APK 与三架构通用 APK 保存到独立的 `dist/codex-<版本>-build<编号>/`，并同步至 `F:\Pure series\Release\note\`。便携 ZIP 保留 `windows/` 顶层目录。API Key 仅由用户在应用内配置。Books 层级、排序、移动日志、缓存、打包与性能规范见 [Books / Notes](../docs/BOOKS_NOTES_V1.md)。
