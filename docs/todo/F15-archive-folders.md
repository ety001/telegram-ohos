# F15 归档会话（+ 会话文件夹：未做）

> BACKLOG 条目：`F15 | 归档会话 + 会话文件夹 | 需 chat list 分列表支持`

## 1 数据层（已完成部分）

TDLib 的「归档」不是会话属性，而是**另一个 chat list**：`chatListArchive`。
同一会话在两个列表各有一条 `chatPosition{list, order, is_pinned}`，`order == 0` 表示不在该列表。

`ChatListStore` 改造（泛化到"多列表"）：

- `listKey(position)` → `'main' | 'archive' | 'folder:<id>' | ''`，替换原 `isMainList` 二值判定；
- `readOrderIn(chat, key)` / `compareChat(a, b, key)` / `insertIntoList(chatId, key)` 取代单一主列表实现；
- 新增 `archivedIds` 与 `orderedIds` 平行维护，`rebuildOrdered()` 一次重建两个列表；
- `handleChatPosition` 现在接受 main 与 archive 两种 position；
- `replacePosition` 按 **listKey** 比对（原按 isMain 布尔比对，归档/文件夹 position 会互相覆盖）；
- 新接口：`getArchivedIds()` / `archivedCount()` / `isArchived(chatId)` /
  `setArchived(chatId, bool)`（`addChatToList{chat_id, chat_list}`，结果由 updateChatPosition 驱动）。

## 2 UI

- 列表上方「已归档会话」入口行（图标 + 标题 + 数量），仅在无搜索关键词且有归档会话时出现；
- 点开进入**归档面板**（占满左列）：返回箭头 + 「已归档会话」标题 + 归档会话列表，点行进入会话；
- 会话行菜单新增「归档 / 取消归档」（置于「查看资料」之前，官方顺序）。
- 选中校验放宽：`refreshVisibleCount` 里原先把"不在主列表"的选中会话清空，
  归档会话点开会立刻被清掉 → 改为 main ∪ archive 都算有效。

## 3 验收（真机，服务端写操作在本环境超时，用本地注入替代）

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 有归档会话时列表上方出现入口行 | ✅ sb1c.png（图标 + 「已归档会话」） |
| 2 | 点入口打开归档面板，列出归档会话 | ✅ sc1c.png（标题 + ETY001 行） |
| 3 | 点归档会话进入聊天（md 右侧面板） | ✅ sh1f.png（消息流正常渲染） |
| 4 | 归档会话不出现在主列表 | ✅ 注入后主列表少了该会话 |
| 5 | 无归档会话时入口不显示（回归） | ✅ si1c.png（4 个会话全在主列表） |
| 6 | 菜单「归档」真实生效 | ⚠️ 本环境写请求超时；且长按/右键注入不触发菜单（同 F23） |
| 7 | 取消归档回主列表 | ⚠️ 同上（走 `addChatToList(chatListMain)`，逻辑对称） |

## 4 遗留

- **会话文件夹（chat folders）未做**：`listKey` 已预留 `folder:<id>`，但还缺
  `updateChatFolders` 路由、文件夹 tab 栏、`getChats(chatListFolder)` 分页切换。
- 归档入口是列表上方固定行，官方是列表内首行并随滚动（小偏差）。
- 归档会话的未读角标未在入口行聚合显示（官方显示总数）。
