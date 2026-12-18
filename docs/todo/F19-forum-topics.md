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
