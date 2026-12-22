# AI 助手可执行操作 V1（Agent Tools）

## 范围

AI 助手通过 OpenAI 兼容的 `tools` / `tool_calls` 协议（DeepSeek 已支持）调用本地工具，真正执行操作：

| 类别 | 工具 | 执行策略 |
| --- | --- | --- |
| 日程 | `calendar_list_events` / `calendar_create_event` / `calendar_set_completed` | 直接执行 |
| 日程 | `calendar_update_event` / `calendar_delete_event` | 聊天内确认卡片 |
| 系统日历 | `calendar_create_event(sync_system_calendar=true)` | 直接写入 `CalendarContract`；无权限或无可写账户时打开系统日历新建页 |
| 闹钟 | `phone_set_alarm` / `phone_set_timer` | `AlarmClock` Intent，优先 `EXTRA_SKIP_UI`，失败时打开时钟界面 |
| 短信 | `phone_send_sms` | 确认卡片（可选号码、可改正文）→ `SmsManager` 直发；无权限/失败时打开系统短信并预填 |
| 电话 | `phone_call` | 确认卡片 → `ACTION_CALL`；无权限时打开拨号盘 |
| 记录 | `notes_list_books` / `notes_search` / `notes_read` / `notes_create` / `notes_append` / `books_create` | 直接执行 |
| 记录 | `notes_replace_content` / `notes_trash` | 确认卡片；删除只移入回收站 |
| 专注 | `focus_status` / `focus_start` / `focus_finish` | 直接执行 |

手机类工具仅在 Android 提供给模型；Windows 只提供记录库类工具。

## 数据兼容

- 日程、记录、专注全部复用既有 Store/Repository API（`CalendarController.save`、`VaultRepository.createNote/saveNote/trashEntry`、`FocusController`），不新增文件格式，不改写旧结构。保存冲突（`SaveConflict`）和受保护记录（`protected`）直接拒绝并告知模型。
- 聊天记录的 assistant 消息新增可选字段 `agentActions`（`[{tool,status,title,detail}]`）。旧记录无此字段时正常显示；未知字段由既有 `extra` 机制原样保留。
- 设置新增 `aiAgentTools`（bool，缺失时为 `true`）；`AppSettings` 保留未知字段。可在“回答风格与提示词”页关闭。
- 路径参数拒绝 `..`、绝对路径及以 `.` 开头的段（如 `.recording`），只允许操作 `.md` 记录。

## 隐私

- 通讯录只在本机匹配：模型只得到用户自己说出的姓名，号码不进入任何发往 AI 的请求（测试断言）。
- 发短信/打电话、修改或删除已有内容只能由用户点击确认卡片触发；模型无法绕过（执行器内强制）。停止生成或关闭面板会自动按“取消”处理。
- `notes_read` 会把内容发送给当前 AI 服务（单次截断 6000 字），结果卡片会显示读取了哪篇。
- 含图片的请求不附带 tools；服务端返回 400/422 且提示不支持 tools 时自动退回普通对话。

## Android 权限

新增 `READ_CONTACTS`、`SEND_SMS`、`CALL_PHONE`、`READ_CALENDAR`、`WRITE_CALENDAR`、`SET_ALARM`，以及 `<queries>` 中的 SENDTO/DIAL/SET_ALARM/SET_TIMER/INSERT。运行时权限均在首次使用对应功能时申请，拒绝后自动回退到系统界面。`android.hardware.telephony` 声明为非必需，平板可安装。

> 注意：`SEND_SMS`/`CALL_PHONE` 属于敏感权限；若将来上架 Google Play 需另行申报，侧载与国内渠道不受影响。

## 自动化验证

- `test/ai_agent_tools_test.dart`：协议解析、请求体、设置兼容、全部工具的存储结果与确认/拒绝路径、号码不回传模型、路径穿越拒绝。
- `test/ai_agent_transport_test.dart`：真实 HTTP 下不支持 tools 时的回退。
- `test/ai_agent_panel_test.dart`：面板内工具往返、结果卡片持久化、确认卡片批准/取消、关闭开关后不发送 tools。

## 真机验收（待用户执行，未完成前不得标记可交付）

### 2026-11-17 接手验证

- 接手前 Git 检查点：`refs/checkpoints/ai-phone-agent-takeover-20261117`（`0f466c1`），保留原 AI 工具与手机桥接实现。
- 修复小屏大字体设置页回归测试的滚动定位；“恢复默认”现在同时恢复 AI 操作开关，仍须点击保存才生效。
- 补充开关取消编辑、保存、重新打开与恢复默认的回归验证。
- 全量 `flutter test --no-pub --reporter expanded --concurrency=1`：444 通过、8 跳过、0 失败。
- `flutter analyze --no-pub`：无问题。
- `python -m unittest discover -s tool -p test_release_guard.py`：14 通过。
- Android `:app:compileReleaseKotlin -x compileFlutterBuildRelease --no-configuration-cache`：通过；只验证原生编译，不生成 APK，也不替代完整发布构建。
- 初轮接手只修复并验证代码；后续已通过 `tool/build_release.ps1 -Version 1.9.5` 生成 build 90 候选安装包。APK 身份、证书、CRC、ABI、校验和及真实 build 89 便携版覆盖保留历史数据均通过，结果见 `dist/codex-1.9.5-build90/evidence/`。
- 真机权限、真实短信/电话/闹钟、真机旧版覆盖以及 Windows 安装版交互仍未验收；下列项目仍待验收，不能标记可交付。模拟器自动化结果单列在 `EMULATOR_ACCEPTANCE.json`，不作为真机证据。

1. 旧 APK + 历史数据 `adb install -r` 覆盖后，确认记录、日程、设置不变，设置页开关默认开启。
2. “明天下午三点开会，同步到手机日历”：Recording 日历出现日程；系统日历出现日程且有提醒。拒绝日历权限时打开系统新建页。
3. “明早 7 点叫我起床”“10 分钟后提醒我”：系统时钟出现闹钟/倒计时并真实响铃。
4. “给 XX 发短信说……”：出现确认卡片，可选号码、可改正文；确认后对方收到；拒绝短信权限时打开系统短信。双卡机型记录实际发卡情况。
5. “打电话给 XX”：确认后拨出；取消后不拨。
6. 新建/追加/改写/删除记录、开始/结束专注，分别在对应页面核对并编辑-保存-重开。
7. 断网或关闭 AI 开关时，普通笔记功能不受影响。
