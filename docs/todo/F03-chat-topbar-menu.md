# F03 聊天顶栏「更多」会话菜单

> 关联：`docs/BACKLOG.md` F03；官方参照 `window/window_peer_menu.cpp`（tdesktop 5.7.2，路径 `Telegram/SourceFiles/`）。
> 现状：md/lg 顶栏与 sm 聊天页顶栏均已接「⋯」菜单（2026-12-15 完成并真机验收）。

## 0 官方口径（tdesktop 5.7.2）

聊天顶栏「⋯」→ `history/view/history_view_top_bar_widget.cpp: showPeerMenu()`
→ `Window::FillDialogsEntryMenu(controller, activeChat, addAction)`
→ `Filler::fill()` 按 `_request.section` 分派，聊天内为 `Section::History` → `fillHistoryActions()`：

| 顺序 | 动作 | 条件（官方） |
|---|---|---|
| 1 | 静音子菜单 `addToggleMuteSubmenu` | `!_thread->peer()->isSelf()` |
| 2 | 查看资料/群组/频道 `addInfo` | 非 self / replies / verifyCodes |
| 3 | 论坛话题、管理群、故事存档、Boost、创建投票、主题、讨论组 | 各自权限/特性 |
| 4 | 导出聊天记录 `addExportChat` | — |
| 5 | 翻译聊天 `addTranslate` | 仅 premium 且未开启自动翻译 |
| 6 | 举报 `addReport` | 非群主/频道主 |
| 7 | 清空历史 `addClearHistory` | 群/频道需有删消息权限 |
| 8 | 删除会话 `addDeleteChat`（用户「删除会话」/普通群「清空并退出」） | `!peer->isChannel()` |
| 9 | 退出群/频道 `addLeaveChat` | channel 且已加入 |

静音子菜单 `MuteMenu::FillMuteMenu`：选择提示音 → 关闭/开启提示音 → 用户自定义时长列表 → 自定义时长 → 永久静音（已静音则「取消静音」）。

## 1 本期范围（明确裁剪）

| 项 | 做 | 说明 |
|---|---|---|
| 静音时长子菜单 | ✅ 5 项：1 小时 / 4 小时 / 8 小时 / 1 天 / 永久静音；已静音点首项直接「取消静音」 | 视觉退化为居中 `CustomDialog`：ArkUI 的 `Menu` 内不能再嵌 `Menu`（`MenuItem.bindMenu` 实测会让整个菜单不渲染），故不用二级菜单。不做「自定义时长」「选择提示音/关闭提示音」（需 ringtones/自定义时长 UI，另立任务） |
| 查看资料 | ✅ | 复用 ProfilePage |
| 清空历史 | ✅ 二次确认 | 复用 F04 逻辑（抽公共工具） |
| 删除会话 / 清空并退出 / 退出群组·频道 | ✅ 二次确认 | 与 F04 同一分叉（chatKind 四态） |
| 创建投票 / 导出 / 翻译聊天 / Boost / 管理群 / 论坛 | ❌ 不做 | 依赖未实现特性（F05/F19/F30 等），菜单不出现，不占位 |

## 2 任务

- [x] 2.1 `ChatListStore.setMuteFor(chatId, seconds)`：`setChatNotificationSettings` 写 `use_default_mute_for=false` + `mute_for=seconds`；`setMuted` 改为其特例（0 / 永久）。
- [x] 2.2 新增 `components/ChatMenuConfirm.ets`：把「清空历史 / 删除会话 / 退出群·频道 / 清空并退出」的 AlertDialog 确认抽为宿主无关函数（入参 `UIContext` + `ChatRowModel`），Index 与 ChatPanel 共用（消除重复文案）。
- [x] 2.3 新增 `components/ChatTopMenu.ets`：`@Builder chatTopMenuBuilder(item, handlers)`；顺序＝查看资料 → 静音（二级菜单）→ 清空历史 → 删除/退出；图标沿用 HM Symbol（person_crop_circle_fill / bell·bell_slash / arrow_counterclockwise / trash / arrow_right_to_line）。
- [x] 2.4 静音时长选择 `@CustomDialog MuteDurationDialog`：1 小时 / 4 小时 / 8 小时 / 1 天 / 永久静音（已静音时菜单项直接取消，不再开框）。
- [x] 2.5 Index 顶栏 `MoreIcon` 接 `.bindMenu(chatTopMenuBuilder(...))`（替代 toast）；`currentChatRow()` 由 `ChatUi.buildRow(ChatListStore.getChat(chatId))` 生成，随 `notifyChanged` 刷新。
- [x] 2.6 移除 `toastNotImplemented('会话菜单')` 调用；通话/视频占位保留（F01/F02）。
- [x] 2.7 抽出 `buildChatTopMenuHandlers(ui, onOpenMuteDialog)`，Index（md/lg 内嵌面板）与 ChatPage（sm 单栏）共用同一份菜单与回调。
- [x] 2.8 sm 聊天页顶栏补「⋯」入口（此前只有返回/会话名/搜索，sm 下菜单不可达）。

## 3 验收（每条都要可观察证据）

- [x] 3.1 点击顶栏「⋯」弹出菜单，条目/顺序/图标符合 §1（截图）
- [x] 3.2 「静音」→ 时长选择出现 5 项（截图）
- [x] 3.3 选「8 小时」→ 行内「静音」标记出现、菜单变「取消静音」（截图 + `setMuteFor: chat=... sec=28800` 日志）
- [x] 3.4 「取消静音」→ 标记消失（截图 + `sec=0` + `chat action done: type=ok` 日志）
- [x] 3.5 「查看资料」→ 跳 ProfilePage（kollerfat 资料页截图）
- [x] 3.6 「清空历史」→ 二次确认框（文案含会话名，截图）；实际清空动作复用 F04 已验证路径
- [x] 3.7 「删除会话」→ 二次确认框（文案含会话名，截图）；实际删除动作复用 F04 已验证路径
- [x] 3.8 三断点不越界：lg（1296vp）/sm 顶栏菜单均贴窗口右缘内侧（截图；sm 布局用临时阈值构建同一分支验证，验证后阈值已还原 600vp）
- [x] 3.9 会话列表长按菜单（F04）与消息上下文菜单无回归（截图：消息菜单 回复/置顶/复制文本/翻译/转发/反应/删除/举报/选择 完整）
- [x] 3.10 `devecocli build` 通过、脱敏扫描 CLEAN、提交

## 4 已知偏差与后续

- 静音时长选择是居中对话框而非官方二级子菜单（原因见 §1）。若要还原子菜单，需 ArkUI 支持 Menu 嵌套或改用自定义 `bindPopup` 面板。
- 「已静音」状态下点菜单项直接取消静音（不再弹出时长列表），与官方「取消静音」单项一致。
- 系统会话（Saved Messages / 收藏）`setChatNotificationSettings` 会被 TDLib 拒绝：`Notification settings of the Saved Messages chat can't be changed`，已在 `sendChatAction` 记 warn（含 err 原文），UI 不改标记。
