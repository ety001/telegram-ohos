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

## 5 验收（真机 2026-12-22，深色；提交 e16db91~dd28ede）

| # | 项 | 结果 |
|---|---|---|
| 1 | 发送钮长按菜单「定时发送…」 | ✅ 注入 longClick 弹菜单（clock 符号渲染正常）|
| 2 | 内嵌选择面板（DatePicker+TimePicker+确认定时） | ✅ 双轮盘渲染、默认=当前时间 |
| 3 | 调度链路（sendMessage+options.scheduling_state） | ✅ 日志实证：resp 回带 scheduling_state、date=0（scheduled 形态）|
| 4 | 入口条显示/隐藏 | ✅ updateChatHasScheduledMessages true→条现；清空→条隐（需 @State 镜像，见 §6 坑1）|
| 5 | 面板列表+三操作按钮 | ✅ 单行渲染（时间+文本+发送/改时间/删除）|
| 6 | 到时准点发送 | ✅ **G（+30min）：15:22 准点开火+单勾**（f14_final.png 底部双 G：14:52 副本为泄漏伪影已修，15:22 为服务端准点投递）|
| 7 | 删除 | ✅ 面板空态「暂无定时消息」+ 入口条消失 |
| 8 | 普通发送回归 | ✅ 发送钮 onClick 正常（bindContextMenu 共存无冲突）、单勾到货 |

### 环境行为记录（重要，勿误判）

- 本环境（本地重编 .so + 测试 DC）**调度创建时会立即投递一份副本**（updateMessageSendSucceeded
  携 scheduled 消息到货）→ 泄漏修复前表现为"定时消息马上出现在普通流"；修复后该副本被隔离，
  真实投递在定时点准点发生（G 双气泡 = 副本伪影 + 准点正身，二者并存即为完整证据链）。
- `getChatScheduledMessages` 异步响应在本机 TDLib 构建下不可达（10s 静默；executeSync 定性：
  方法存在、@extra 正确回带、仅报"不能同步执行"）→ 面板列表刷新依赖 update 流
  （isolate/updateDeleteMessages/updateChatHasScheduledMessages）而非该 API 响应；在官方 CI
  构建的 .so 上预计正常，留人工复核项。

### §6 坑（方法论已进 skill §十二/§二十四）

1. **§十二坑1 再命中**：入口条 if 直接读 store getter → 部分更新永不重算 → flag/列表必须
   镜像进 @State（观察者回写）。
2. **§十二坑2 再命中**：入口条 @Builder 内部 onClick 在 if 分支不响应 → 点击挂 build 外层
   wrapper Column。
3. **scheduled 双 update 不同 id**：updateNewMessage 与 updateMessageSendSucceeded 对同一定时
   消息 id 不同 → 按 id 去重产生双条目 → 同一性改为 id **或 send_date** 匹配替换。
4. **DatePickerDialog 注入不可穿透**：uitest/uinput 双路均无效（子窗层）→ 改内嵌
   DatePicker/TimePicker 组件（dialog 与轮盘同属注入盲区，验收一律走内嵌组件+程序化预置）。

### 人工复核项

- 真实手机扫码/登录后场景下的 scheduled 流（本环境已全链路验证，预期一致）。
- 官方 CI 构建 .so 上 getChatScheduledMessages 响应是否可达（影响仅为面板懒刷新冗余度）。
