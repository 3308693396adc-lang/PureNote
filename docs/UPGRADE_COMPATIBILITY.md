# 无损升级与发布流程

本规范适用于后续每个 Android 和 Windows 版本，优先级高于新增功能。固定身份、证书指纹和目录约定记录于 `release/upgrade_contract.json`。私钥和密码仍保存在项目外，不能复制到证据目录。

## 构建前

1. 保存 Git 检查点和真实记录库备份。保留实际旧安装包，不使用空白模拟数据代替全部历史数据。
2. 在旧版本通过软件创建测试小册子、记录，插入图片和附件，修改主题等设置。保留已有历史目录，包括空小册子。
3. 执行 `python tool/release_guard.py snapshot <记录库> <before.json>`；另对 AppData 设置目录做快照（只记录加密文件的哈希，不输出内容）。Android 执行 `android-snapshot <adb> <serial> /sdcard/Documents/Recording <before.json>`。
4. `tool/build_release.ps1` 自动分配新 versionCode，并同步 pubspec、关于页和安装器版本，执行 Flutter 测试、分析和升级工具测试，校验 APK 的实际包名/证书/版本。构建失败仍保留已分配版本号，不重新使用。不要直接运行无版本管理的正式 APK 构建。

## 实际覆盖验收

- Android 对真实旧版本执行 `adb -s <serial> install -r <新APK>`。签名不一致、版本降低或安装失败必须中止并报告，禁止卸载规避。记录实际设备类型、旧新版本及安装命令结果。
- 覆盖后、打开软件前再次快照并运行 `compare <before.json> <after.json> <result.json>`。任何旧文件缺失、字节变化、空目录丢失均失败。若确需迁移，另行编写可回滚迁移及语义内容验证，不能跳过此检查。
- 打开软件核对设置、图片、附件、图标和关联。编辑旧记录、保存、关闭重开，再确认新增内容。不可把“安装成功”写为“编辑成功”。Android 需真机结果；模拟器结果独立列示。
- Windows 在相同安装目录依次安装旧版与新版，AppId 不变。仅正常关闭自己的测试进程；不得自动结束用户进程。确认旧记录及 AppData 设置字节未变化，再实际编辑保存重开。
- 便携升级可执行 `portable-apply <新ZIP> <已有windows目录>`。工具只覆盖明确允许的程序文件，预检路径和 CRC，保留未知文件及目录。禁止先删除旧便携目录。在目录中放用户记录哨兵，核对更新后仍在。
- 对带自定义图标/封面的旧版本再进行一次覆盖验证，图片源文件移走后封面仍应存在。

## 发布门禁

构建目录中的初始状态固定为 `candidate_not_accepted`。填写真实证据 JSON（`old_apk`、`new_apk` 及 `release_guard.REQUIRED_CHECKS`），执行 `gate <evidence.json> <RELEASE_STATUS.json>`。任一必需检查缺失、真机未测、证书/包名不一致或 versionCode 未递增，返回非零并保持候选状态。手工布尔项必须附测试日志、截图和操作者说明；不得伪造。

发布自动化回归：`python -m unittest discover -s tool -p test_release_guard.py`，覆盖文件/空目录丢失检测、便携更新哨兵与路径穿越保护、版本号连续分配、证书与证据不全拒绝放行。

## 图标数据兼容

旧 Markdown 和 DOCX 内容无需迁移。每个小册子可增加 `.recording/appearance.json`（version 1）及 `.recording/covers/<SHA256>.png`；封面是居中裁剪的独立 PNG 副本，采用相对路径。改名、移动、回收站与 ZIP 恢复维护引用。未知版本/损坏元数据只回退显示，不覆盖。保留尚未引用的封面，避免误删；完整记录库/小册子备份携带这些文件。单独复制一个 Markdown 文件不会携带自定义封面，应使用小册子 ZIP 或完整备份搬迁。

## 日程数据兼容（1.0.4 起）

日程作为 `.recording/calendar/events/<UUID>.json` 独立保存，旧记录不迁移、不清空。实际覆盖验收必须把已有日程、重复规则和按天完成状态一起纳入旧文件哈希对比，冷启动后再核对。versionCode 6 起门禁要求 `CALENDAR_CHECKS` 的全部日历检查通过。日期与备份冲突规则见 `CALENDAR_DATA_V1.md`。


## 历史录音功能移除说明（2026-12-04 起）

本地录音、离线转文字及对应第三方依赖（`record`、`audioplayers`、`sherpa_onnx`）已从 PureNote 中彻底移除。旧记录库中若遗留 `.recording/recordings/` 目录，升级与运行期间将静默保留、绝不主动删除；旧便携包（含 `LEGACY_PAYLOAD` 至 `PDF_CJK_FONT_BASE_PAYLOAD`）仍保留在 `tool/release_guard.py` 兼容列表中以支持无损原地覆盖升级。
