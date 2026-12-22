# PureNote

> **Pure —— 纯净、本地优先的跨平台笔记、PDF 与扫描工作台（Windows / Android）。**
>
> **版本规范**：每次正式改动发布时，对外 `versionName` 的最后一位（patch）`+1`（本次 `1.0.0` → `1.0.1`），并在 GitHub Release 与应用内更新弹窗中提醒旧安装包覆盖更新及列明改动内容。

**开源许可 · [GNU AGPL 第 3 版](LICENSE)（AGPL-3.0-only）**　个人和企业均可使用、修改与再分发 PureNote；分发和提供修改版网络服务时须遵守相应许可条件。第三方组件与字体保留各自权利及许可声明（见 `app/assets/licenses/`）。

---

## 下载与安装

前往本仓库 **[Releases](https://github.com/3308693396adc-lang/PureNote/releases)** 页面下载最新正式版本（`v1.0.1`）：

> **旧版升级提醒**：已安装 `1.0.0`（Windows / Android）的用户请直接下载下方 `1.0.1` 安装包**原位覆盖安装**，原有笔记、批注与设置会完整保留。自 `1.0.1` 起，应用内置只读更新提醒（每天最多自动静默查询一次公开 Release，也可在「设置 → 诊断与关于 → 检查更新」手动检查，不自动下载或安装）。

| 平台 | 文件 | 说明 |
| --- | --- | --- |
| Windows x64 | `PureNote-windows-x64-setup.exe` | 安装包支持原位覆盖升级（`1.0.0` 用户可直接覆盖安装）；本版未做 Windows 代码签名。 |
| Android ARM64 | `PureNote-android-arm64.apk` | 已签名 APK（`applicationId`: `app.recording.recording`，`versionCode`: `212`）。`1.0.0` 用户可直接覆盖更新，原有笔记与批注会完整保留。 |
| 完整源码 | `PureNote-1.0.1-source.zip` | 当前发布版本的干净源码压缩包。 |
| 校验清单 | `SHA256SUMS.txt` | 可使用 `Get-FileHash .\PureNote-windows-x64-setup.exe -Algorithm SHA256` 核验。 |

---

## 为什么是 PureNote？

- **纯净格式，永不锁定**：以标准 Markdown 与普通文件夹作为正式存储格式（记录库完全由你掌控），随时可用任何编辑器打开、备份或迁移。
- **纯粹聚焦，克制做减法**：专注写笔记、理导图、读 PDF 与扫文档，界面干净通透，主页零常驻同步转圈与闪烁胶囊。
- **本地优先，离线可用**：所有编辑、批注、思维导图、离线文档 OCR 扫描、日历与专注计时均在本地直接运行，无需登录账号。
- **私有同步，数据归己**：支持直连个人网盘或经 [PureCloud](https://github.com/3308693396adc-lang/PureCloud) 静默同步至你的网盘目录 `Pure Series/PureNote`，元数据快轨与附件慢轨解耦。

---

## 核心能力

- **书本与 Markdown / Word 笔记**：多层级 Books 与根目录速记、所见即所得与 Markdown 源码双模式编辑、图片 OCR 识别转文字/表格、多档字号与 5 款表格样式、选区气泡与桌面端定制右键菜单（加批注 / 翻译 / 剪切 / 复制 / 粘贴 / 全选）。
- **零破坏伴随批注**：Markdown 与 Word（`.docx`）均支持选字加批注与翻译一键存为批注；`.docx` 批注通过伴随文件持久化，不改写原始 Word 文档。
- **结合语境翻译（可选）**：用户自行配置 DeepSeek API Key 后支持结合上下文的划词翻译，原文、译文与语境说明均支持自由划词复制。
- **个性化外观与主题色**：内置 48 款精选色板与全色域 HSV 自定义调色，外观卡片固定 6 格并动态保留最近替换的 6 种主题色。
- **PDF 学习工作台与思维导图**：流畅阅读、自由缩放、高亮批注、离线 OCR、原样式导出，以及与笔记联动的四向思维导图。

---

## 隐私与构建说明

- 本仓库源码与发行安装包均经过隐私审计，不含任何预置账号、API Key、Cookie、Token、私钥或个人数据库。
- 源码构建说明见 [BUILD.md](BUILD.md)，数据兼容与无损升级说明见 [docs/UPGRADE_COMPATIBILITY.md](docs/UPGRADE_COMPATIBILITY.md)。
