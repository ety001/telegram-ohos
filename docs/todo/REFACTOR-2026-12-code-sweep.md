# 代码冗余梳理（2026-12-21）

> 触发：用户要求「梳理所有代码，移除冗余设计，检查自洽」。范围 entry/src/main/ets
> （69 文件 / 2.6 万行）。审计用三个并行探查（未用代码 / 重复实现 / 死代码与脚手架）后分批落地。

## 一、已落地（commit f27f45d、08fe80e）

### 第一批：零风险删除
- **未用导入 19 处**：ChatPanel(2)、MessageBubble(1)、InputPanel(2)、MediaViewer(1)、
  CustomEmojiStore(1)、MessageContent(1)、StickerStore(1)、UserStore(1)、EntryAbility(1)、
  ChatPage(1)、GroupInfoPage(1)、MediaPage(2)、ProfilePage(3) + 后续重构产生的 3 处菜单图标导入。
- **死方法**：`ChatPanel.indexOfKey()`、`ChatListStore.readMainOrder()`（零调用）。
- **死字段**：`ChatPanel.overlayImageSrc`（全无读写）、`ChatPanel.firstVisibleIndex`（只写不读）、
  `InputPanel.@Link panelKind`（组件内零引用，父级传参一并删）。
- **退役组件**：`MediaOverlays.PhotoPreview`（无实例化；单图预览已由 MediaViewer 接管），
  MediaOverlays 头注释同步改写。
- **未用常量**：`VoiceNoteRecorder.REQUESTING`、`AuthUi.BG`、`ChatUi.ONE_COLUMN_MAX`，
  以及 `TdConstants` 中 39 个零引用字段常量（清理前逐个全工程 grep -w 验证）。
- **导出降级**：13 个仅文件内使用的符号去掉 export（观察者类型 7、内部数据类/常量 6）。
- **注释自洽修正**：Index `toastNotImplemented` 注释错位且过期（会话菜单已实现）；
  InputPanel「贴纸/GIF 占位禁用」→ 三 tab 已启用；ChatRowMenu「归档未实现」→ 已实现。

### 第二批：重复实现合并
- **话题行解析**：`TopicListStore.handleTopics` 内联副本删除，统一走 `applyInfo`。
- **MessageStore 话题逻辑**：新增 `forumTopicRef()`（MessageTopic 字面量唯一出处）与
  `isForeignTopic()`（过滤条件唯一出处），顺带消除日志里 `messageTopicId` 的重复调用。
- **预览转发壳**：`ChatUi.previewText` 删除，直接调 `MessageContent.previewTextOf`。
- **媒体占位文案**：新增 `MessageContent.mediaPlaceholderOf(kind, detail)`（以
  `contentPlaceholderOf` 为唯一文案源），ChatPanel 搜索命中分支 8 处手写文案收敛；
  **口径修正**：animation 统一为「[动画]」（此前搜索显示「[动图]」、列表显示「[动画]」漂移）。
- **时间格式化**：TimeFormat 新增 `formatClock24/formatRelative24/formatDateTime`；
  `UserStore.formatWasOnline`、`ChatPanel.formatReadTime` 改为委托（输出口径保持不变：
  最后见于 24h、已读时间 YYYY-MM-DD HH:mm）。
- **菜单图标**：三份同构 helper（rowMenuIcon/topMenuIcon/menuIcon）收敛到
  `components/MenuIcons.ets::menuIconModifier`。
- **置顶消息查询**：Index.queryChatPinned / ChatPage.queryPinned 逐行相同的两份实现
  下沉为 `MessageStore.queryPinnedMessage(chatId)`；真机回归：General 话题视图置顶栏正常。

## 二、登记但未做（收益大/改动面广，建议独立切片）

1. **TdJson 公共读取辅助**：`asRecord` 18 份、`readNumber` 11 份、`readString` 8 份等
   共 45 份私有同构实现，散布 15 个文件；且语义已分叉（部分 asRecord 未排除数组）。
   建议新建 `core/TdJson.ets` 统一后逐文件替换（注意 `readNumberOr` 的 0 值判定坑）。
2. **头像渲染统一**：ChatAvatar 组件已存在，但 ProfilePage.ProfileAvatar、GroupInfoPage（2 处）、
   ForwardPicker、MessageBubble.senderAvatar 各自内联重画 + 各自下载逻辑；
   `GroupInfoPage.initialOf(charAt)` 与 `ChatUi.avatarLetter(codePointAt)` 行为不一致（emoji/CJK）。
3. **菜单条目与 handlers 合并**：ChatRowMenu 与 ChatTopMenu 5 个条目重复；
   Index.rowMenuHandlers 与 ChatTopMenu.buildChatTopMenuHandlers 重复且已分叉
   （「查看资料」：行菜单 group→GroupInfoPage，顶栏统一 ProfilePage——应统一策略）。
4. **删除消息「三选」ActionMenu 三份**（ChatPanel 单条/批量、MediaPage）→ 抽
   `ChatMenuConfirm.showDeleteMessagesMenu`。
5. **当前会话行/顶栏 handlers**：Index 与 ChatPage 的 `currentChatRow()`、`topMenuHandlers()`
   完全相同，可下沉 ChatUi/公共工厂。
6. **会话行/话题行布局同构**（chatRow vs topicRow，62/46/68 骨架）→ 可抽 ChatRowLayout。
7. **菜单外观**：背景/圆角 5 处重复，MediaOverlays 倍速菜单底色 `#262626` 与其余
   `ChatUi.LIST_BG` 不一致（疑似视觉 bug，建议终验时顺手统一）。
8. **疑似缺陷待查（非冗余）**：MessageBubble.albumTick、StickerCell.ready/thumbReady
   只写不读 → 下载完成后可能不重绘；需实机验证相册/贴纸下载刷新路径后再决定补依赖或删除。
9. **themeRev 订阅链**：35 处 `@StorageProp('uiThemeRev')` 声明均未在 build 读取，
   实际主题切换靠 SettingsPage 整页重建；要么接通依赖，要么删除声明并修正 ThemeStore 注释。
10. **MediaPage 4 个 struct 各自复制 asRecord/asNumber** → 并入第 1 项。

## 三、验证记录

- 每批 `devecocli build` 通过；第二批真机冒烟：ETY001 消息流正常、最后见于 24h 格式正常、
  forum → General 话题视图置顶栏正常、结束态无探针（grep TODO-REMOVE 零残留）。
