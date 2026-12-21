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

## 4 会话文件夹（下半，2106eb5 之后）

### 4.1 事实

- 文件夹由 `updateChatFolders{chat_folders:[chatFolderInfo{id,title,icon…}], …}` 下发，
  **登录后 TDLib 主动推**，无 getChatFolders 请求；`chat_folders` 不含「全部」，
  官方「全部」= 主列表（folder_id 0 的语义只存在于 chat list 层面）。
- 每个会话的 `chat.positions` 里，文件夹成员是一条 `chatPosition{list: chatListFolder{folder_id}, order}`，
  与主列表 position 并存 → `order==0` 表示"不在该文件夹"。
- 首次进入某文件夹需 `getChats{chat_list: chatListFolder, limit}` 触发拉取；之后靠 updateChatPosition 增量。

### 4.2 实现

- `ChatListStore`：`folders: ChatFolder[]`、`folderChatIds: Map<number, number[]>`、
  `activeFolderId`、`getActiveIds()`（0 → orderedIds）、`setActiveFolder(id)`（首次发 getChats）、
  `requestFolderChats(id)`；`insertIntoList` 认 `folder:<id>` 桶；`handleChatPosition` 接受 folder 列表。
- **`rebuildOrdered` 改为全量重建**：遍历所有 chat 的 positions 收集 main/archive/folder 三路，
  文件夹桶每次整体替换（旧实现只对已存在的桶排序，新桶只能靠 insert 路径建 → 注入/离线场景为空桶）。
- `ChatListDataSource.rebuild` 改读 `store.getActiveIds()`（唯一入口，搜索仍在当前列表内过滤）。
- UI：搜索框下方 `folderTabs()`（「全部」+ 各文件夹，选中态主色字 + 3vp 圆角下划线，
  宽度按标题长度 layoutWeight 1/2），`@State folders/activeFolderId` 由 `syncFolders()` 同步；
  有文件夹且非搜索态才显示。

### 4.3 验收（注入，测试账号本身无文件夹）

| # | 验收项 | 结果 |
|---|---|---|
| 1 | 有文件夹时搜索框下方出现 tab 栏「全部/工作/未读」 | ✅ tf1f.png |
| 2 | 点「工作」→ 只显示注入的 2 个会话，下划线移到工作 | ✅ tg1c/th1c.png |
| 3 | 点「未读」→ 只显示 1 个会话 | ✅ ti1c.png |
| 4 | 点「全部」→ 恢复完整列表 | ✅ tj1c.png |
| 5 | 无文件夹（真实账号）时不显示 tab 栏（回归） | ✅ tk1c.png |
| 6 | 真实 `getChats(folder)` 端到端 | ⚠️ 本环境 getChats/写请求全部超时 |

## 5 遗留

- 归档入口是列表上方固定行，官方是列表内首行并随滚动（小偏差）。
- 归档会话的未读角标未在入口行聚合显示（官方显示总数）。
- 文件夹：未做 tab 上的未读角标；未做 `updateChatFolders` 里的 icon/`has_my_invite_links`；
  未做文件夹内分页 `loadMore`（当前 loadMore 仍只发 main）；真实文件夹需账号建文件夹才能验证。

## 6 角标与分页补全（2026-12-21）

- **归档入口未读聚合**：`ChatListStore.archivedUnreadTotal()`（归档列表 unread_count 求和）；
  入口行在数量文本前显示未读角标（dialogsUnread* 同款，>99 显示 99+）。
- **文件夹 tab 未读角标**：`folderUnreadTotal(folderId)`（0=主列表）；tab 内 label 右侧紧凑角标
  （11 号/16 高/圆 8）；刷新依赖：listObserver 自增 `unreadRev`，`folderUnreadOf()` 哨兵读取建立
  build 依赖（同 albumTick 手法）。
- **文件夹分页**：`loadMore` 按当前列表发 `loadChats`（文件夹带 chatListFolder）；
  新增 `folderLoadedAll` 熔断集合（404 只熔断对应列表，主列表仍用 hasMore）；
  `canLoadMore` 按激活列表判定。
- ⚠️ 本账号无会话文件夹、无归档会话，角标与分页未做真机视觉验收（代码路径与主列表同构，
  构建通过；待有真实文件夹后补截图）。
- 仍未做：文件夹 icon / has_my_invite_links（updateChatFolders 字段未投影，视觉影响小）。
- **归档面板分页**（本轮补）：`loadChats(chatListArchive)` + 404 熔断（`archiveLoadedAll/archiveLoading`），
  归档列表 onReachEnd 触发；与主列表/文件夹分页同构。无大量归档会话，未做真机验证。

## 7 角标/分页真机验收（2026-12-22，注入法）

注入手段（临时钩子已删净）：`TdUpdateRouter.dispatch()` 是公开分发入口，伪造
`updateChatFolders`/`updateChatPosition`/`updateChatReadInbox` 记录即可让数据走**真实路由**
（handleChatFolders/handleChatPosition/handleChatReadInbox 全链路）。

| # | 验收项 | 结果 |
|---|---|---|
| 1 | 归档入口未读聚合角标 | ✅ f15_1_list.png：入口行「已归档会话 7 1」（蓝底角标 7 = 归档列表 unread 求和 + 数量 1） |
| 2 | 文件夹 tab 未读角标 | ✅ f15_1_list.png：「全部 10 / 工作 3 / 未读(无角标)」——10=主列表 7+3 求和，未读 tab 0 时正确隐藏角标 |
| 3 | tab 切换过滤 + 下划线 | ✅ f15_2_work.png（工作：仅 kollerfat、下划线迁移）、f15_3_unread.png（未读：仅 F19、无角标） |
| 4 | 文件夹分页 `loadChats(folder)` | ✅ hilog：点工作 tab → `getChats folder=1`，点未读 tab → `getChats folder=2` |
| 5 | 归档面板打开 + 点行进会话 | ✅ f15_4_archive.png（标题+ETY001 行）；从面板点 ETY001 正常进入会话 |
| 6 | 归档分页 `loadChats(chatListArchive)` | ⚠️ 未实测：单条注入数据下 onReachEnd 不满足；404 熔断同构未跑。真实大量归档会话仍缺 |

### 7.1 注入伪影（防误判，非应用缺陷）

真实 `updateChatLastMessage` 会**整体覆写** `chat.positions`（handleChatLastMessage:1049）。
注入后一旦打开会话/发消息（触发真实 lastMessage 推送），注入的 archive/folder position 被
真实 positions（仅 main）抹掉 → 归档面板/文件夹桶瞬间清空。真实归档会话不受影响——
服务端下发的 positions 每次都自带真实 archive 位，数据自洽。判据：注入数据"自己消失"且
日志有真实 lastMessage 推送 = 注入伪影。

### 7.2 已知偏差（§5 仍有效）

- 归档入口行是列表上方固定行（官方为列表内首行随滚动）；文件夹 tab 激活时入口行仍显示
  （官方归档行只属于主列表）。均为此前记录的小偏差，本轮未改。
