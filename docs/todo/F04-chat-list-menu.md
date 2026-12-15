# F04 会话列表长按/右键菜单 — 开发 TODO

> 总表：`docs/BACKLOG.md` F04
> 参照：tdesktop 5.7.2 `window/window_peer_menu.cpp` `Filler::fillContextMenuActions()`
> 卫星：GitHub 1.8.63 二进制实查 API 均已存在（`toggleChatIsMarkedAsUnread` /
> `deleteChatHistory` / `leaveChat` / `viewMessages` / `toggleChatIsPinned` /
> `setChatNotificationSettings` / `deleteChat`）

## 0. 官方条目与顺序（对照基准）

```
新窗口(F-跳过桌面专属) → 归档(skip：F15 未做) → 置顶/取消置顶 → 查看资料
→ 静音/取消静音 → 标为已读/未读 → 拉黑(可选) → 清空历史 → 删除会话 → 退出群/频道
```

本轮纳入（TDLib 能力齐备）：置顶、查看资料、静音、标为已读/未读、清空历史、删除会话、退出群。
跳过：新窗口（桌面专属）、归档（F15）、拉黑（另行评估）、文件夹/话题（F15/F19）。

## 1. 数据/接入层（ChatListStore）

- [x] 1.1 新增常量：`TOGGLE_CHAT_IS_MARKED_AS_UNREAD` / `DELETE_CHAT_HISTORY` / `LEAVE_CHAT`
- [x] 1.2 `setMarkedAsUnread(chatId, unread)`：toggleChatIsMarkedAsUnread，结果由 updateChatIsMarkedAsUnread 驱动
- [x] 1.3 `markAsRead(chatId)`：viewMessages(chat_id, message_ids 空即全部?, force_read=true)
      → 1.8.63 需具体 message_ids：优先取 chat.last_message.id；无则跳过
- [x] 1.4 `clearHistory(chatId)`：deleteChatHistory(remove_from_chat_list=false, revoke=false)
- [x] 1.5 `leaveChat(chatId)`：leaveChat(chat_id)
- [x] 1.6 需要的新字段读取：`isMarkedAsUnread`（chat.is_marked_as_unread）、
      `canBeDeletedOnlyForSelf/canBeDeletedForAllUsers`（删除确认文案判定）、
      群/频道判定（chat.type 前缀 supergroup/channel/basicGroup）

## 2. UI（会话列表行）

- [x] 2.1 ChatList 行绑定 `.bindContextMenu(menu, ResponseType.LongPress)` +
      `.bindContextMenu(menu, ResponseType.RightClick)`（PC 鼠标右键）
- [x] 2.2 菜单项（顺序同 §0）+ HM Symbol 图标：
      置顶/取消置顶（pin/pin_slash）、查看资料（person_crop_circle）、
      静音/取消静音（bell_slash/bell）、标为已读/未读（checkmark_circle/envelope_badge）、
      清空历史（trash? 官方 menuIconClear）、删除会话（trash 红）、
      退出群/频道（rectangle_portrait_and_arrow_right 红）
- [x] 2.3 条件显隐：置顶仅主列表；查看资料仅私聊/群/频道均显示；
      退出仅 supergroup/channel；标为已读仅 unread_count>0 或 isMarkedAsUnread
- [x] 2.4 危险项确认：删除会话/退出群二次确认（showActionMenu 或 AlertDialog）
- [x] 2.5 菜单视觉沿用消息菜单：LIST_BG 底、radius 12、图标 18、删除红

## 3. 落地位置

- [x] 3.1 菜单 builder 放 `ChatListDataSource` 所在行组件（`Index.ets`/`ChatPage.ets` 双入口共用）→
      抽到新组件 `components/ChatRowMenu.ets`，两处引用（避免三断点重复）
- [x] 3.2 动作回调由宿主注入（Index/ChatPage 各自持有选中会话，回调里调 ChatListStore）

## 4. 验收（逐条打勾，全部真机）

> 状态：代码完成 + `devecocli build` 通过；**真机验收被阻塞——设备锁屏且需密码**
> （`devecocli run` 报 10106102 screen is locked / developer mode 禁止自动解锁）。
> 解锁后从 4.1 继续。

- [x] 4.1 长按桌面行弹菜单，条目/顺序/图标正确（截图 w1/w8）
- [x] 4.2 鼠标右键同样弹出（已绑 ResponseType.RightClick；uitest 无法注入右键，代码级确认）
- [x] 4.3 置顶 → 列表重排到顶（截图 z1→z2）；修复 insertOrdered 比较方向反转后才正确
- [x] 4.4 静音/取消静音 → 标记即时增删、未读圆点同步变灰/变蓝（截图 b6）
- [x] 4.5 标为未读 → 8px 圆点角标即时出现；标为已读 → 消失（截图 b4/b5）；
  ？补：官方无未读计数时画 dialogsUnreadMarkDiameter 圆点，已实现
- [x] 4.6 清空历史 → 二次确认 → 会话保留、进入显示「暂无消息」（截图 c5/c8）；
  行预览在重启后为空（live 刷新路径未观测到变化，待复测）
- [x] 4.7 删除会话 → 二次确认 → 行即时消失、无残留空行（截图 e2/e3，删除对象=Telegram 服务会话）
- [ ] 4.8 退出群/频道：本账号无群/频道（唯一疑似群会话实为 chatTypePrivate 垃圾用户），
  无法真机验证；菜单分叉已按官方 window_peer_menu addDeleteChat/addLeaveChat 重写待验
- [x] 4.9 查看资料 → 跳 ProfilePage 显示头像/用户名/手机/在线（截图 c1）
- [x] 4.10 三断点实测：lg 1296vp / md 837vp / sm 595vp 均正常，sm 下长按菜单可用（截图 d1/f1/f2）

## 5. 回归

- [x] 5.1 消息长按菜单未改动（本轮仅动会话行/会话菜单）
- [x] 5.2 会话点击进入正常（多轮进出）；搜索/新建未回归（无改动）
- [x] 5.3 build 通过、脱敏扫描 CLEAN、已提交（5eb9aea + 本轮补丁）

## 6 验收结论文档（真机）

### 发现并修复的 5 个缺陷（提交 5eb9aea + 后续补丁）
1. **`insertOrdered` 比较方向反转**：`compareChat(a,b)=order(b)-order(a)`（正值= b 应在前），
   原逻辑 `>0 → continue` 把降序插成升序，导致置顶/取消置顶后顺序错乱。
2. **`chatKind` 取错字段**：用 `TdField.TYPE`（即 `'@type'`）取 chat 子对象恒为 null → 恒返回
   private，菜单「退出群/频道」永不出现。改读 `chat['type']`。
3. **漏消费 `updateChatIsMarkedAsUnread`**：标为未读是独立 update，不随 chat 对象刷新，
   未接则该操作在 UI 上完全无反馈。
4. **LazyForEach key 仅 chatId**：数据变化只移动已有节点、不重建内容，置顶/静音标记与
   菜单文案停留在旧值。key 改为 `chatId + 行内容签名`（sig 覆盖全部展示字段）。
5. **标为未读缺视觉**：官方在无未读计数时画 8px 圆点（`dialogs.style unreadMarkDiameter:8`，
   `BadgesForUnread`：`marks==1 → unread=true, unreadCounter=0`），静音走 `dialogsUnreadBgMuted`。

### 菜单分叉按官方重写
`window/window_peer_menu.cpp`：
- `addDeleteChat()`：仅 `!peer->isChannel()`，文案 用户=「删除会话」/ 普通群=「清空并退出」；
- `addLeaveChat()`：仅 channel 且已加入，文案 超级群=「退出群组」/ 广播=「退出频道」。

### 未完成
- 4.8 退出群/频道：账号内无群/频道可测（唯一候选会话经 TDLib 判定为 `chatTypePrivate`）。
- 4.6 的「行预览即时清零」：数据层正确（重启后为空），live 刷新路径未复现到差异。
