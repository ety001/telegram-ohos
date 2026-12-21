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
| 2 | 自己发的消息仍可编辑（窗口内） | ✅ 2026-12-22 真机注入：长按今天 5:04 的自发消息 → 菜单含「编辑」（f23_2_menu.png）→ 点击进编辑态（「编辑消息」引用头 + 原文预填输入框，f23_3_editing.png）。**旧结论「长按注入不触发菜单」作废**——根因是 12-21 修复的空 overlay 吞指针事件，修复后 `uitest uiInput longClick` 稳定弹出 bindContextMenu |
| 3 | 服务端说不可编辑时隐藏「编辑」 | ✅ 2026-12-22 真机注入：长按对方消息 → 菜单无「编辑」（回复/置顶/复制文本/翻译/转发/反应/删除/举报/选择，f23_4_incoming_menu.png）；长按超 48h 自发消息（滚屏发送验证测试）→ 同样无「编辑」（f23_5_old_menu.png） |

### 2.1 权威判定实测（2026-12-22，临时日志已删）

`getMessageProperties(only_local=false)` 在本环境**真实往返成功**（不再超时）：

- 今天 5:04 的自发消息 → `can_be_edited=true`（日志 id=189792256 flag=true）
- 其余 7 条（对方消息 + 超窗自发消息）→ 全部 `flag=false`

结论：菜单「编辑」显隐走的是**服务端权威判定**，48h 估算仅作查询完成前的兜底——F23 的
核心目标（精确判定）已闭环。

### 2.2 顺带修复：取消编辑泄漏原文（9d5a01d）

验证中发现的交互缺陷：`startEdit` 用原文覆写输入框草稿（`applyProgrammaticInput`），
`cancelEdit` 只清编辑态不还原 → 点 × 取消后原文残留成新草稿（会话原草稿为空时表现为
"取消编辑却留下消息文本"）。修复：startEdit 记录编辑前草稿（`preEditDraft`），cancelEdit
仅在编辑态还原；发送路径（sendCurrent 编辑分支随后显式清空）与 startReply 复用路径
（非编辑态不动输入框）均不受影响。真机复测：× 取消后输入框回到空。

## 3 遗留

可考虑把 `can_be_deleted_*`/`can_be_forwarded`/`can_be_replied` 一并接进来（同一 API，零额外成本），
统一菜单项可用性判定——另立任务。
