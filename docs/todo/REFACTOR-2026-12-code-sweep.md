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

## 二、第二轮落地（commit 77235a5 / 6310d70 / 2ddccf9）

### 疑似缺陷修复（77235a5，真机/机制双确认）
- **相册不刷新（真缺陷）**：`albumTick` 只写不读 → `albumItemUri()` 加哨兵依赖（同 noteSrc 手法），
  下载完成即重绘；顺带删除每次 build 打一条的 hilog 噪音。
- **贴纸冷下载不刷新（真缺陷）**：`StickerCell.src()` 改为 `ready/thumbReady` 门控，
  建立 build 状态依赖。
- **themeRev 空转链清理**：V1 依赖是 build 读取追踪（官方文档三处佐证），34 处
  `@StorageProp('uiThemeRev')` 声明（此前误计 35，含注释一行）全部删除、ThemeStore 自增
  信号删除、注释改为「整页重建生效」。真机复验：设置里切浅色 → 全应用变浅、router 重建回列表；
  切回深色正常。

### 头像渲染统一（6310d70）
- ChatAvatar 扩展：`avatarBigFileId`（大图 PHOTO 链）/`warmSmallWithBig`/`bgColor`/
  `footprint`（33 外框 34 圆）/`letterFontSize`/`letterWeight`/`emptyLetter`，源字段
  `@Prop+@Watch`（updateChatPhoto 动态刷新）。
- 替换 5 处：ProfilePage（删 ProfileAvatar 及自有下载逻辑）、GroupInfoPage 概览+成员
  （删 avatarSrc/fileObserver/ensurePhoto）、ForwardPicker、MessageBubble.senderAvatar
  （保留组尾占位逻辑；ChatPanel 预载保留）。`initialOf` 删除，`avatarLetter` 增加 fallback 参数；
  ChatPanel.senderLetter 改调 avatarLetter。共 -244/+116 行。

### 菜单与路由统一（2ddccf9）
- `ChatMenuConfirm.showDeleteMessagesMenu(ui, title, onPick)`：ChatPanel 单条/批量、MediaPage
  三份「删除三选」收敛；真机验证三选菜单弹出。
- `ChatMenuConfirm.openChatProfile(chatId, chatKind)`：F18 路由策略唯一实现；
  行菜单与顶栏菜单共用（**行为修正**：顶栏「查看资料」此前对群一致走 ProfilePage，现与行菜单
  一致——群/频道/基础群进 GroupInfoPage）。

## 三、仍未做

1. **TdJson 公共读取辅助**（进行中）：45 份私有同构实现 → `core/TdJson.ets`。
2. **ChatRowMenu/ChatTopMenu 条目级合并**：两菜单 5 个条目（静音/资料/清空/退出/删除）仍各写一份，
   handlers 已通过 openChatProfile 消掉主要分叉；条目 UI 合并收益低（各自条目集合不同），暂缓。
3. **Index/ChatPage currentChatRow/topMenuHandlers**：两份相同的 3-5 行小方法，收益低，暂缓。
4. **会话行/话题行布局同构**：ArkTS @Builder 不支持 builder 参数传递，强行抽公共行需
   interface + 回调，复杂度高、回归面大；结论：**不做**，几何常量已统一在 ChatMetrics。
5. **菜单外观**（背景/圆角 5 处重复 + MediaOverlays 倍速菜单底色 `#262626` 不一致）：
   属视觉细节，待 UI 终验切片统一。
6. **MediaPage 4 struct 的 asRecord/asNumber** → 并入第 1 项。

## 三、验证记录

- 每批 `devecocli build` 通过；第二批真机冒烟：ETY001 消息流正常、最后见于 24h 格式正常、
  forum → General 话题视图置顶栏正常、结束态无探针（grep TODO-REMOVE 零残留）。
