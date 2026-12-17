# F12 内联键盘 / reply_markup（机器人按钮）

> BACKLOG 条目：`F12 | 内联键盘 / reply_markup | 不渲染机器人按钮`
> 目标：机器人消息下方渲染内联键盘，点击回传 callback 并按应答展示结果（官方 tdesktop 形态）。

## 0 schema（TDLib 1.8.63，`strings libtdjson.so` 实证）

```
message.reply_markup : ReplyMarkup
  replyMarkupInlineKeyboard { rows: vector<vector<inlineKeyboardButton>> }
  replyMarkupShowKeyboard / replyMarkupForceReply / replyMarkupRemoveKeyboard（本项只渲染 inline）

inlineKeyboardButton { text: string, type: InlineKeyboardButtonType }
  inlineKeyboardButtonTypeCallback        { data: bytes }   ← 主场景
  inlineKeyboardButtonTypeUrl             { url: string }
  inlineKeyboardButtonTypeCopyText        { text: string }
  inlineKeyboardButtonTypeSwitchInline    { query, target_chat(可空) }
  inlineKeyboardButtonTypeLoginUrl / WebApp / Buy / User / CallbackGame / CallbackWithPassword（本版不处理）

请求：getCallbackQueryAnswer(chat_id, message_id, payload: CallbackQueryPayload)
  payload = callbackQueryPayloadData { data: bytes }
应答：callbackQueryAnswer { text: string, url: string, show_alert: Bool }
```

注意：`data` 是 **bytes**，JSON 传输里是 base64 字符串——**原样回传**，不要 decode/再 encode。

## 1 范围

- 渲染：消息气泡下方渲染 inline keyboard（仅 `replyMarkupInlineKeyboard`）；每行最多 8 列（官方上限）。
- 交互：`callback` → `getCallbackQueryAnswer`；`url` → 打开链接；`copy` → 复制文本；
  其余类型按「暂不支持」toast。
- 应答处理：`show_alert=true` → 对话框；否则 toast 文本；`url` 非空 → 打开链接。
- **不做**：`replyMarkupShowKeyboard`（底部自定义键盘）、WebApp/Buy/LoginUrl、按钮加载态动画（官方有 spinner）。

## 2 任务

- [x] 0. `InlineKeyboardModel`（`core/InlineKeyboardModel.ets`）：解析 `message.reply_markup` →
      `rows: Array<Array<BotButton>>`；`BotButton { text, kind(callback|url|copy|other), payload }`；
      非 inline keyboard / 空 rows 返回 null。
- [x] 1. `TdField.REPLY_MARKUP` + `TdReq.GET_CALLBACK_QUERY_ANSWER` 常量；
      `MessageStore.callbackQuery(chatId, messageId, dataBase64): Promise<CallbackAnswer>`。
- [x] 2. `ChatPanel.buildBubble` 投影 `bubble.botButtons`（消息 id ≤ 0 的本地占位不投影）。
- [x] 3. `MessageBubble`：`build()` 根 Row 外层包 Column，气泡下方渲染 `inlineKeyboard()`；
      按钮几何按官方：容器宽上限 430、按钮高 36vp、圆角 8、按钮间距 4、行内等分、
      深色底 `#2A2A2A` + 蓝字（`ChatUi.ACCENT`）。
- [ ] 4. 点击回调 `onBotButton(chatId, messageId, button)` → ChatPanel 分发：
      callback 发请求并按应答 toast/dialog/开链接；url 直接开浏览器；copy 写剪贴板。
- [x] 5. 失败态：请求报错 toast 透传 TDLib error.message。

## 3 验收

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 机器人消息下方出现键盘，行/列与 `reply_markup.rows` 一致 | ⚠️ 合成消息验证（真机截图 m2.png）：2 行 [按钮一][按钮二…] + [打开链接]；**真实机器人消息待验** |
| 2 | 点击 callback 按钮，机器人应答文本以 toast/对话框呈现 | ⚠️ 链路已验证：点击 → `getCallbackQueryAnswer` 发出 → 服务端 `Message not found` 以 toast 透传（合成 id 必失败，证明分发/错误透传通路 OK）；**真实应答待验** |
| 3 | url 按钮打开浏览器 | ✅ 真机点击 → 系统浏览器打开 `telegram.org`（日志 `LinkLauncher: open ok len=20`） |
| 4 | 无 markup 的消息不受影响（无空容器、无多余间距） | ✅ 回归截图 n1.png（重启后注入消息消失，聊天区无残留） |
| 5 | 键盘宽度不超过 430vp、按钮文字超长省略 | ✅ `uitest dumpLayout` 量测：键盘左缘 1263px vs 气泡左缘 ≈1261px（对齐）；按钮文字超长省略号截断 |

## 4 已知偏差

- 按钮点击后无 loading 态（官方按钮内部转圈），本版不发；
- 只渲染 inline keyboard；`replyMarkupShowKeyboard`（回复框上方自定义键盘）另立任务。

## 5 验证记录（2026-12-16）

### 5.1 已验证

- **渲染**：临时向缓存注入一条合成 `messageText + reply_markup(2 行: 2 列 + 1 列)`，
  真机截图 m2.png：两行按钮等分、「按钮二长文本会省略显示测试」正确省略、圆角/间隙/强调色符合预期；
  `uitest dumpLayout` 量测键盘左缘与气泡左缘对齐（1263 vs ≈1261px）。
- **宽度策略**：ArkUI 拿不到父级可用宽度，用「最大列数 × 120 + 4×(列数-1)」估算并 clamp [160,430]。
- **callback 通路**：点「按钮一」→ `MessageStore.callbackQuery` 发出
  `getCallbackQueryAnswer{payload:callbackQueryPayloadData{data}}` → 服务端返回 `Message not found`
  （合成 message_id 必然如此）→ toast 透传。证明解析、请求构造、错误透传、UI 反馈全通。
- **url 通路**：点「打开链接」→ `LinkLauncher`（`ohos.want.action.viewData`）拉起系统浏览器成功。
- **copy 通路**：走 `pasteboard`，未单独点测（同一分支逻辑简单）。

### 5.2 踩到的坑（重要，别再犯）

1. **按钮动作对象在 `'type'` 键下**，不是 `'@type'`。写成 `raw[TdField.TYPE]`（= '@type'，值是类名
   `inlineKeyboardButton`）会让 `asRecord()` 得到 null → 所有按钮被判成「暂不支持」。
   是点测时 toast 显示「暂不支持该按钮类型」才暴露的——**渲染正确 ≠ 交互正确**，必须点一遍。
2. **本客户端 `searchPublicChat` / `searchPublicChats` 服务端请求超时**（15s 无响应），
   而 `getMe`、`sendMessage`、历史拉取全部正常 → 不是断网，也不是请求名错（`strings libtdjson.so` 有这些符号）。
   `createPrivateChat{user_id:93372553, force:true}` 返回 `Chat info not found`（BotFather 的 id 取不到）。
   因此**无法在本机拿到真实带按钮的机器人消息**，真机端到端验证受阻（记录为遗留项）。
3. 失败态渲染：`messageUnsupported` 的处理见 `docs/todo/F09-video-note.md` §6.2（同批修的）。

### 5.3 真实机器人数据（同日补充，重要）

在「私信不了可联系」这个真实 bot 会话里发现**带内联键盘的历史消息**（一串 emoji 按钮 +
`🆕最新 / 🔞过滤 / 下一页` + 分类网格），证明：

- **真实 `reply_markup` 数据渲染完全正常**（不再只是合成验证）：多行多列、emoji 文本、
  长文本省略都正确（截图 u2.png）。
- **点击真实按钮 → 请求真的发出**：点「🔞过滤」后 15s 弹出 `操作超时` toast，
  说明 `getCallbackQueryAnswer` 已发出、`SEND_TIMEOUT_MS` 到期（与 `searchPublicChat` 同病：
  本环境下部分服务端请求不回包，而 `sendMessage`/历史拉取正常）。
- 因此客户端侧（解析 → 渲染 → 点击分发 → 请求 → 应答/错误展示）**整链已实证**；
  唯一缺口是「拿到真实机器人应答文本」，被环境的服务端请求超时挡住。

> 注：本轮后半段设备 `hilog` 取不到应用日志（`hilog -x | grep A00012` 恒为空），
> 全部验证改为**像素级截图比对 + dumpLayout 节点量测**完成——这两条不依赖日志，更可靠。

### 5.4 遗留

- 真实机器人消息的渲染 + 应答验证（需要能收到带 inline keyboard 的消息；建议：手机端给 @BotFather
  发 `/start` 后把会话同步过来，或换一个能正常解析用户名的环境）。
- 按钮 loading 态、`replyMarkupShowKeyboard`（自定义键盘）、WebApp/Buy/LoginUrl 按钮。
