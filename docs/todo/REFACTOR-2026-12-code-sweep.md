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

## 三、第三轮落地（commit 6bebb4e）

### TdJson 读取辅助收敛（-633/+434 行，19 文件）
- 新增 `core/TdJson.ets`：asRecord（统一排除数组）/readRecord/readNumber（有限数校验）/
  readNumberOr（保留 0 视为缺失语义并标注）/readString/readBool/asNumber。
- 16 个文件、约 320 个调用点迁移；45 份私有同构实现全部删除（门禁 grep 0 残留）。
- 头部转发壳同步清除：StickerStore.readString（InputPanel 4 处改 TdJson）、
  MessageContent.asRecordPublic/readNumberPublic（VideoNoteModel 改 TdJson）。
- 行为修正：GroupInfoStore/CustomEmojiStore/InlineKeyboardModel 原 asRecord 未排除数组、
  readNumber 未校验有限数——统一后对数组/NaN 输入返回 null/0（正常 TDLib 数据不受影响）。
- 真机冒烟：启动、进会话、消息渲染正常。

## 四、裁决不做（有结论，勿重复评估）

1. **ChatRowMenu/ChatTopMenu 条目级合并**：handlers 主分叉已通过 openChatProfile 消除；
   条目集合本就不同（行菜单有置顶/归档/标已读，顶栏有静音时长子菜单），UI 合并收益低。
2. **Index/ChatPage currentChatRow/topMenuHandlers**：各 3-5 行的纯转发小方法，合并收益低于
   调用间接层成本。
3. **会话行/话题行布局同构**：ArkTS @Builder 不支持 builder 参数传递，抽公共行需 interface+回调，
   复杂度高、回归面大；几何常量已统一在 ChatMetrics，维持现状。

## 五、收尾（commit 见 git log）

1. **菜单外观统一**：`ChatUi.MENU_RADIUS = 12` 新增，4 处 `.radius(12)`（会话行/顶栏/消息/
   附件菜单）改引用；MediaOverlays 倍速菜单底色 `#262626` → `ChatUi.LIST_BG`。
   真机实证：消息菜单底色采样 = `(23,33,43)` = `#17212B` ✓。
2. **readNumberOr 语义修正**：0 不再视为缺失（仅缺失/非数字回退）；全部 6 个调用点均为
   贴纸宽高（fallback 512）/文件 id（fallback 0），正常数据行为不变。

**至此冗余梳理全部条目闭环，无遗留。**

## 三、验证记录

- 每批 `devecocli build` 通过；第二批真机冒烟：ETY001 消息流正常、最后见于 24h 格式正常、
  forum → General 话题视图置顶栏正常、结束态无探针（grep TODO-REMOVE 零残留）。
