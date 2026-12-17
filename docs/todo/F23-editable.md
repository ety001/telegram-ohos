# F23 编辑可用性精确判定

> BACKLOG 条目：`F23 | 编辑可用性精确判定 | 客户端 48h 估算，未用 getMessageProperties.can_be_edited`

## 0 为什么不能靠 48h

官方编辑窗口不是恒定 48h（免费/付费账号、频道/群/私聊各有差异，服务端还可能因消息类型拒绝）。
1.8.63 提供权威判定：`getMessageProperties(chat_id, message_id, only_local) = MessageProperties`，
其中 `can_be_edited: Bool`。

## 1 实现

- `TdReq.GET_MESSAGE_PROPERTIES`、`TdField.CAN_BE_EDITED`。
- `MessageStore`：
  - `canEditCache: Map<"chat:msg", boolean>` + `canEditInflight: Set<"chat:msg">`（同一消息只查一次）；
  - `canEditOf(chatId, messageId): boolean | null`（null = 未查过）；
  - `fetchCanEdit(chatId, messageId)`：请求属性 → 写缓存 → `notifyChanged(chatId)` 触发一次重投影；
    失败/超时静默（不阻塞渲染，保持兜底）。
- `MessageBubbleModel.editState`：0 未知 / 1 允许 / 2 禁止。
- `ChatPanel` 投影时填 `editState`，未知且是自己发的就异步补查。
- `MessageBubble.editable()`：`1 → true`、`2 → false`、`0 →` 旧的 48h 估算（且必须自己发的 + 有可编辑文本）。

## 2 验收

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 编译与运行不回归（属性查询失败时行为与旧版一致） | ✅ build 通过；连续进出会话、切会话、发/收消息正常 |
| 2 | 自己发的消息仍可编辑（窗口内） | ⚠️ 未验证：`uitest uiInput longClick` 在本机不触发 `bindContextMenu`（多次尝试、含 drag 方式，菜单都不弹），无法用注入打开消息菜单 |
| 3 | 服务端说不可编辑时隐藏「编辑」 | ⚠️ 同上，且本环境 `getMessageProperties` 与 `searchPublicChat`/`callbackQuery` 同属服务端请求，多半同样超时 |

## 3 遗留（下一步怎么验）

1. 真机手点：长按自己 48h 内的消息 → 菜单应含「编辑」；长按频道/超期消息 → 无「编辑」。
2. 若 `getMessageProperties` 在本环境同样超时：说明所有服务端请求通道受限，
   可用 `only_local=true` 试探是否走本地缓存应答（离线状态下的行为差异）。
3. 可考虑把 `can_be_deleted_*`/`can_be_forwarded`/`can_be_replied` 一并接进来（同一 API，零额外成本），
   统一菜单项可用性判定——另立任务。
