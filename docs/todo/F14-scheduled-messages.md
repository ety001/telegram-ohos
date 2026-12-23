# F14 定时发送消息

> BACKLOG 条目：`F14 | 定时发送消息 | [ ] 无`

## 0 官方交互形态（tdesktop-fidelity 核对）

tdesktop compose_controls：**发送钮右键/长按菜单**「Schedule Message…」+「Send when online」
（私聊在线时才出现后者）；选择器为自绘月历 + 时段列表（整点/半点）。

我们的简化（偏差记录）：发送钮 `bindContextMenu`（LongPress+RightClick，沿消息气泡同款模式）
→「定时发送…」→ 系统 `DatePickerDialog`（min=当日）→ `TimePickerDialog` 两步选择；不做
SendWhenOnline（服务端语义独立，后续任务）。

## 1 TDLib 链路（1.8.63 schema 实证，td-src@f06b0bac6）

| 用途 | API（td_api.tl 行号） |
|---|---|
| 定时发送 | `sendMessage options.scheduling_state = messageSchedulingStateSendAtDate send_date:int32 repeat_period:int32`（:5427/:5459/:11386） |
| scheduled 列表 | `getChatScheduledMessages chat_id = Messages`（:11253） |
| 入口可见性 | update `updateChatHasScheduledMessages chat_id has_scheduled_messages:Bool`（:9929） |
| 立即发送 | `editMessageSchedulingState chat_id message_id scheduling_state:null`（:11549） |
| 改时间 | 同上，传新 `messageSchedulingStateSendAtDate`；适用性用 `messageProperties.can_edit_scheduling_state` |
| 编辑文本 | `editMessageText`（scheduled id 同样适用） |
| 删除 | `deleteMessages chat_id message_ids revoke`（:11451，scheduled 无投递对象 revoke=true） |
| 到时发送 | 服务端执行 → `updateNewMessage` 真消息到货（既有链路零改动）+ 入口 update 翻 false |

scheduled message 特征：`message.scheduling_state != null`、`date == 0`。

## 2 数据层设计（MessageStore）

- `scheduleText(chatId, text, sendDate)`：sendMessage + options.scheduling_state；**不走本地占位**
  （scheduled 消息由服务端/TDLib 持有，响应 message 即 scheduled 形态）。
- `scheduledCache: Map<chatId, Record[]>` + `hasScheduled: Map<chatId, boolean>` + scheduled 观察者。
- `loadScheduled(chatId)`：getChatScheduledMessages（waitForExtra 取回）。
- `sendScheduledNow / changeScheduledTime / editScheduledText / deleteScheduled`：上表四 API；
  完成后懒刷新（panel 打开时重拉 + updateChatHasScheduledMessages 到达时置 flag 并通知）。
- **隔离（关键）**：`handleNewMessage` 检测 `scheduling_state != null` → 写 scheduledCache
  并通知 scheduled 观察者，**不入正常历史 cache**（否则污染消息流/未读/草稿联动）。
  到时后的真消息（scheduling_state=null）走既有插入路径。
- `onDeleteMessages` 既有真删除路径兜底清理 scheduledCache 残留 id。

## 3 UI 设计（ChatPanel）

- 发送钮：`bindContextMenu`（LongPress+RightClick）→「定时发送…」（唯一项）。
- 会话顶部「定时消息」入口条（INPUT_BG 底 + 图标 + 文案，有 scheduled 时显示）→ 点击开
  bindSheet（sheetMode='scheduled'，height LARGE，复用举报/翻译的单 sheet 模式）。
- 面板：scheduled 列表（发送时间 + 单行文本简化渲染）+ 每条三操作
  **立即发送 / 编辑（改时间，DatePicker→TimePicker）/ 删除**；空态文案。
- 主题：全 ChatUi token（Task 包 D 验证深浅）。

## 4 验收清单

| # | 项 | 方式 |
|---|---|---|
| 1 | 真机定时 2 分钟 → 到时实际发送（单勾） | 发送钮菜单+选择器注入；updateNewMessage 到货像素/日志双证 |
| 2 | scheduled 面板 立即发送 | 立即发送后消息到货、列表缩短、入口条按 flag 消失 |
| 3 | scheduled 面板 编辑（改时间） | 面板重拉后时间变化 |
| 4 | scheduled 面板 删除 | 列表缩短、flag 翻 false |
| 5 | 深浅主题 | 面板/入口条/菜单三态截图 |
| 6 | 普通发送回归 | 正常发送 + 状态机 + 无定时副作用 |
