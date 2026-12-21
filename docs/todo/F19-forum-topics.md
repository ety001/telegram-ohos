# F19 论坛话题（forum topics）——P0 服务端链路打通

> 授权：用户批准在真实账号上建测试群做验证素材。

## 1 服务端链路全绿（探针实证，代码已删净）

```
createNewSupergroupChat('F19 forum v2', is_channel:false) = chat   ← 普通 megagroup
getSupergroup: is_forum=false is_channel=false                     ← 确为 megagroup
toggleSupergroupIsForum(sg_id, true, has_forum_tabs:true) = ok     ← 开通论坛
getForumTopics(chat_id,'',0,0,0,20) = forumTopics                  ← General(id=1) 自动存在
createForumTopic(chat_id,'验证话题A',false,icon{color:7322096}) = forumTopicInfo(id=2)
sendMessage(chat_id, topic_id:messageTopicForum{2}, inputMessageText) = message(msgid=2097153)
searchChatMessages(chat_id, topic_id, '',0,0,10) = foundChatMessages(total=1)
```

测试群：`F19 forum v2`（chat id 不入库，见沙盒 TDLib 库；General + 验证话题A 两话题），留作后续 UI 验证素材。

## 2 关键事实（锁定 commit 实测/源码核对）

1. **TDLib 缺陷（ChatManager.cpp:126-128）**：`createNewSupergroupChat(is_forum:true)` 时
   megagroup 标志按 `is_megagroup && !is_forum` 计算——forum=true 恒 false → 服务端按缺省建成
   **广播频道**（实测 supergroup.is_channel=true），forum 被丢弃。**绕法：先建普通 megagroup
   （is_channel:false、不带 is_forum），再 toggleSupergroupIsForum(true,true)**（条件仅
   ChannelType::Megagroup + creator，ChatManager.cpp:3607-3611）。
2. `toggleForumIsOn` 不存在于 1.8.63 schema，正确名字是 `toggleSupergroupIsForum
   (supergroup_id:int53, is_forum:Bool, has_forum_tabs:Bool)`。
3. `forumTopicIcon.color` 只接受 0x6FB9F0/0xFFD67E/0xCB86DB/0x8EEE98/0xFF93B2/0xFB6F5F
   （0x6FB9F0=7322096 已用）；传 2 之类非法值 → createForumTopic 秒回 error。
4. 话题内消息：列表走 `searchChatMessages(chat_id, topic_id:MessageTopic, ...)`（**不是**
   getChatHistory——无线程过滤参数）；发送走 `sendMessage.topic_id = messageTopicForum
   {forum_topic_id:int32}`；线程详情 `messageThreadInfo` 存在。
5. 更新流：`updateForumTopicInfo`（info 整体）、`updateForumTopic`（read/pin/unread 增量）。
6. 新 forum 群 General 话题由服务端自动建（id=1），getForumTopics 立即可见。
7. getForumTopics.total_count 与实际条数可能不一致（=1 但返回 2 条含 General）——分页别依赖它。
8. sendMessage 的 input 内容类型是 `inputMessageText`（写 `messageText` 会报
   Unknown class——messageText 是 MessageContent 侧类型）。
9. 探针误建的广播频道 `F19 forum test` 已随探针 deleteChat 清理。

## 3 下一步（UI，未开工）

- ChatListStore：`isForumChat(chatId)`（getSupergroup.is_forum，chatTypeSupergroup 门控）+ 行标识。
- TopicListStore：getForumTopics 首屏 + loadMore（offset 三元组）+ updateForumTopicInfo/ForumTopic 路由。
- TopicListPanel：话题列表页（forum 群点击进此页替代 ChatPanel）。
- 点话题 → ChatPanel 复用，消息源切 searchChatMessages(topic_id)，发送带 topic_id。
- 验收素材：`F19 forum v2` 群已在账号上。

## 4 UI 切片（本轮落地）

- ChatListStore：超群 is_forum 标志缓存（onNewChat 触发 getSupergroup，forumChatIds + notifyChanged）；`isForumChat(chatId)`。
- Index.openChat：forum 群统一推 ForumPage（md/lg 右栏内嵌话题面板留待后续，属偏差）。
- TopicListStore（新）：getForumTopics 首屏 + forumTopics 响应路由；更新流挂接留待后续（重进即重拉兜底）。
- ForumTopicsPanel（新）：色块+话题名（General 加粗、其余 `# 名`）+未读徽标；点击推 ChatPage{threadId}。
- ChatPage/ChatPanel：threadId 参数贯通；MessageStore.activateChat(chatId, threadId)——同群切话题缓存重置
  （世代自增沿 stale 套路）；requestHistory 在 threadId>0 时走 searchChatMessages(topic_id)（响应同为
  messages 数组，解析复用）；sendText 按 activeThreadId 附 topic_id。

**真机实证**：列表行点击 → ForumPage（话题标题栏 + 2 话题渲染）→ 点 General →
`history: from=0 got=1`（searchChatMessages 生效）+ 服务消息气泡「已创建」渲染。

**疑点待查**：General 视图 dump 里多渲染一条「F19 topic send test」（属话题A）——history got=1 仅
服务消息，多余气泡来源待查（疑 updateNewMessage 对 forum 群无 topic 区分、或 searchChatMessages
本地缓存路径）。topic 内发送 UI 未测（注入无法聚焦输入框，沿 F36 判别惯例人工复核）。

**遗留**：话题 last_message 预览、未读数实时（updateForumTopic* 路由）、话题置顶/图标 emoji、
md/lg 右栏内嵌、General 服务消息转"已创建"系统行样式。

## 5 话题列表样式对齐 tdesktop（用户反馈"样式完全不对"返工）

根因：首版 ForumTopicsPanel/ForumPage 用了 sys.color 临时样式（sys.color.font_primary/背景、
56 高行、26 圆、文字‹ 返回、"话题"角标），与全 app 的 tdesktop Night 风格完全脱节。

**tdesktop 事实**：`Data::ForumTopic` 就是 `Dialogs::Entry`（dialogs_entry.cpp/inner_widget 引用，
dialogs_row.cpp 零提及）→ 话题列表=会话列表行骨架 defaultDialogRow，唯一差异是 46 槽内画
话题色圆而非头像。因此直接复用 ChatMetrics 全套常量，不发明新值。

| 官方符号 | 值 | 落地 | 实测（dump bounds ÷1.6125） |
|---|---|---|---|
| defaultDialogRow height | 62 | ChatMetrics.ROW_HEIGHT | 行距 100px=62 ✓ |
| photoSize | 46 | ROW_AVATAR 槽画 Circle(fill=iconColor) | 圆 74px=46 ✓ |
| padding.left + nameLeft | 10+12=68 | ROW_PAD_H+ROW_TEXT_SKIP | 文字列起点 624px≈68vp ✓ |
| nameTop / textTop | 10 / 34 | ROW_NAME_TOP/ROW_TEXT_TOP | 标题 y495、预览 y531 ✓ |
| dialogsUnread* | 19/9.5/5/12bold | BADGE_*（unread>0 才画） | 无未读场景未测 ⚠️ |
| 话题图标色 forumTopicIcon.color | `c|0xFF000000` | Circle().fill | 实测 #70B9F0=0xFF6FB9F0 ✓ |
| Night dialogsBg | #17212B | 页面背景 ChatUi.LIST_BG | 采样 #17212B ✓ |

其余改动：TopicRow 增加 preview/timeText（last_message → MessageContent.previewTextOf +
TimeFormat.formatChatListTime，与会话列表同源）；ForumPage 顶栏照抄 ChatPage 规格
（54 高/padding(14,16)/BackIcon 20/标题 15 Medium）。非 General 话题名保留「# 」前缀（沿 §4 口径）。

**已验证**：列表→ForumPage（两行话题，样式如上）→点 General→ChatPage{threadId:1}
（hilog `history got=1` 仅服务消息，topic 过滤生效；probe 消息被正确排除）→Back 返回 ForumPage。
返回键层级：Index→ForumPage→ChatPage→back→ForumPage ✓。

**新疑点**：ChatPage{threadId} 在 md/lg 的 dump 里出现 `置顶` chip + 全宽预览文本（y≈494，
顶栏之下第一行），来源不明——疑 ChatPage md/lg 分支自带列表列或置顶栏，与本切片无关，
归入"md/lg 右栏内嵌"遗留一起查。

**遗留（不变+新增）**：General 话题圆内白色 megaphone 图形未画（官方 General 图标细节未读
data_forum_icons.cpp，暂纯色圆）；未读徽标实测、emoji 话题图标、updateForumTopic* 实时更新。

## 6 md/lg 右栏内嵌话题视图（用户反馈"点讨论组左栏消失"返工）

tdesktop 事实：桌面端左栏会话列表常驻，打开 forum = 主区显示话题列表（ForumTopic 是
Dialogs::Entry，话题视图与普通会话视图同层级切换）。首版实现 sm/md 统一 router 推
ForumPage 全页 → md/lg 左栏被顶掉，不符合官方形态。

落地（Index.md/lg）：
- openChat forum 分支只在 sm 推页；md/lg 改 selectedChatId+selectedChatIsForum 内嵌。
- chatArea 按 `selectedChatIsForum && selectedThreadId===0` 分支：话题列表视图 =
  ForumTopicsPanel（onTopicSelected 回调置 selectedThreadId）；话题视图 = ChatPanel
  （新增 threadId 传参）+ 顶栏返回键（selectedThreadId 归 0）+ 标题切话题名
  （topicTitleOf()，列表未拉到回退群名）。
- ChatPanel.@Prop threadId 补 @Watch('onChatIdChanged')（原注释声称随 chatId 一起
  重激活但装饰器只挂在 chatId 上，本切片把注释变成事实）。
- 置顶栏在话题列表视图隐藏（话题视图保留，同官方 per-chat pinned bar）。
- 重置点三处补 selectedChatIsForum/selectedThreadId：登出、会话消失校验、
  openNotificationChat md/lg 直达。

真机验证（dumpLayout）：forum 行点击 → 左栏 3 行仍可见 + 右栏顶栏「群名」+ 两话题行；
点 General → 右栏标题「General」+ 顶栏左移出现返回键 + hilog `history got=1`（topic
过滤生效）；返回 → 话题列表恢复；点 ETY001 → 右栏切普通聊天（标题/状态/消息流齐全）。

**§5 疑点关闭**：f19f dump 里「置顶 chip + 全宽预览」= chatArea 既有 pinned bar
（chatPinnedId 非零正常渲染），非渲染异常。

## 7 更新流挂接 + General 混入修复（本切片）

**General 多渲染根因（§4 疑点关闭）**：MessageStore.handleNewMessage 无话题过滤，
updateNewMessage 把 forum 群任意话题的新消息插进当前缓存的激活话题视图。

修复与挂接：
1. MessageStore.messageTopicId(message)：message.topic_id（messageTopicForum →
   forum_topic_id）解析；handleNewMessage/handleSendSettled 缓存 threadId>0 时丢弃
   他话题消息（hilog `drop topic msg: chat.. topic.. active..`）。
2. TopicListStore.start() 挂四路由：forumTopics 响应、updateForumTopicInfo（新建/改名/
   图标/隐藏 → upsert，is_hidden 移除，General 恒排首位）、updateNewMessage 与
   updateMessageSendSucceeded（本群消息 → 防抖 1.5s 重拉，刷新 last_message 预览/时间/未读）。
3. **踩坑一（自激循环）**：updateForumTopic 随读状态高频触达，挂上防抖重拉会变成
   每 1.5s 无限重拉（hilog 实证）。不挂此事件；unread 实时留待读标记管线切片，
   进入列表 activate 全量校正。删除话题无事件，同靠重拉校正（is_hidden 除外）。
4. **踩坑二（临时消息抢跑）**：updateNewMessage 对发送中的临时消息（sending_state
   非空）也先触发本地回声，立即重拉拿到旧 last_message（实测预览差一条）。
   pending 跳过，确认后由 updateMessageSendSucceeded 补拉。

**真机实证**（定向探针向话题 A 发消息，验证后探针已删净）：
- General 视图（threadId=1）时两发话题 A 消息 → hilog `drop topic msg topic=2 active=1`
  ×2，右栏无气泡（仅服务消息）；
- 话题列表视图静置，探针消息到达 → 1.5~2.5s 后 topic 行预览变为新文本（send-succeeded
  路径），无循环日志；
- 新建/改名路径：每次进列表 updateForumTopicInfo 先于首拉到达，`topic added: id=.. total=..`。

**遗留**：unread 徽标实时（依赖读标记管线）、话题 emoji 图标（icon.custom_emoji_id 未读）、
General 圆内 megaphone 图形、删除话题后列表缩短的即时性（无事件，重进校正）。

## 8 话题图标补全（本轮）

- `TopicRow.emojiId`：解析 `forumTopicIcon.custom_emoji_id`（applyInfo 统一两处路径）。
- ForumTopicsPanel 图标槽升级为 Stack：有自定义 emoji 且图就绪 → 渲染 emoji 图（0.66×圆径）；
  General → `sys.symbol.horn_fill` 白色 20 号（tdesktop 喇叭/公告语义；HM 符号库无 megaphone，
  horn_fill 为最近语义）；其余保持纯色圆。
- 依赖正确性：`topicEmojiUri()` 读取 `emojiTick` 哨兵建立 build 依赖（同 albumTick 手法），
  CustomEmojiStore 回调后整行重绘；`ensureTopicEmoji()` 合并一次 getCustomEmojiStickers。
- 真机验证：General 行 SymbolGlyph 节点存在且像素白色占比 19.5%（蓝圆 #6FB9F0 上）；
  无 emoji 话题保持纯色圆（白像素 0%）。带 emoji 话题暂无测试数据（代码路径与消息内联
  emoji 渲染同源，留待真实话题出现时复核）。

**遗留修正**：unread 实时在现有设计下已覆盖——进入话题列表 activate() 全量重拉、新消息 1.5s
防抖重拉均会刷新 unread；`updateForumTopic` 直挂会自激（§7 实测），不再视为缺口。
剩余真正缺口仅「删除话题后列表即时缩短」（无事件，重进校正）。
