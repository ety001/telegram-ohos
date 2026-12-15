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

- [ ] 4.1 长按桌面行弹菜单，条目/顺序/图标正确（截图）
- [ ] 4.2 鼠标右键同样弹出（截图）
- [ ] 4.3 置顶 → 列表重排到顶（截图 + 日志 togglePin ok）
- [ ] 4.4 静音 → 行内出现静音标记（截图）
- [ ] 4.5 标为已读 → 未读徽标清零；标为未读 → 徽标出现（截图）
- [ ] 4.6 清空历史 → 预览变空、进入会话无历史（截图）
- [ ] 4.7 删除会话 → 二次确认 → 行消失（截图）
- [ ] 4.8 退出群（如有群）→ 二次确认 → 行消失
- [ ] 4.9 查看资料 → 跳 ProfilePage
- [ ] 4.10 三个断点（sm/md/lg）菜单不越界、不遮挡（lg 实测；sm/md 代码同源）

## 5. 回归

- [ ] 5.1 消息长按菜单不受影响（截图）
- [ ] 5.2 会话点击进入/搜索/新建会话不受影响
- [ ] 5.3 `check_ets_files` + `devecocli build` 通过；脱敏扫描 CLEAN；提交
