# F13 语音消息转写

> BACKLOG 条目：`F13 | 语音消息转写 | 无`

## 1 API 事实（本机实测确认）

- TDLib 方法名 **`recognizeSpeech { chat_id, message_id }`** —— 实测调用返回
  `Message not found`（我们传的是注入的假消息 id），而不是「Request type not found」，
  说明方法名/参数正确，转写由服务端 LRO 处理。
- 结果**不由请求返回**，而是 TDLib 通过 `updateMessageContent` 把
  `voiceNote.speech_recognition_result` 推回来：
  - `speechRecognitionResultPending { partial_text }` → 转写中（含部分结果）
  - `speechRecognitionResultText { text }` → 完整文本
  - `speechRecognitionResultError { error }` → 失败
- tdesktop 参照：`api/api_transcribes.cpp` 走 MTProto `messages.transcribeAudio`
  + `updateTranscribedAudio`；TDLib 内部已封装，客户端只认上面的 result 对象。
  免费/试用（trial）与群组等级（`groupFreeTranscribeLevel`）限制在服务端，客户端只处理错误。

## 2 实现

- `MessageContent.VoiceInfo` 增 `transcriptState`（'none'|'pending'|'text'|'error'）+ `transcript`；
  `fillTranscript()` 解析三种 result 类型。
- `MessageStore.recognizeSpeech(chatId, messageId)` → `requestRecord`（错误 toast 透传）。
- `MessageBubble`：语音气泡内、时长行之下加转写区（细分隔线 + 文本，`copyOption` 可复制，
  最多 8 行，超出省略）；pending 显示「部分文本…」或「转写中…」，error 显示「转写失败」。
- 菜单项「转写语音」：仅 `MediaKind.VOICE` 且当前状态不是 pending/text 时出现。

## 3 验收（真机，@1.6125 density）

| # | 验收项 | 方式 |
|---|---|---|
| 1 | `recognizeSpeech` 方法被 TDLib 接受 | ✅ hilog：`recognizeSpeech: chat=… id=… rejected: Message not found`（非 Request type not found），toast 同步显示 |
| 2 | `speechRecognitionResultText` 渲染为气泡内转写文本 | ✅ 注入消息实测 qb1f.png：0:04 语音气泡下方出现分隔线 + 两行文本 |
| 3 | `speechRecognitionResultPending` 渲染「部分文本…」 | ✅ 注入实测 qc1f.png：显示「这是一段正在转写中的…」 |
| 4 | `speechRecognitionResultError` 渲染「转写失败」 | ⚠️ 代码路径同一处理，未单独注入（risk 低） |
| 5 | 菜单「转写语音」点击发出请求 | ⚠️ 本机长按/右键注入不触发 bindContextMenu，菜单项未能交互点击（同 F23） |
| 6 | 真实转写文本落回 | ⚠️ 本环境所有服务端请求超时，无法跑通端到端 |

## 4 遗留

- 端到端待真实网络环境验证（关键：pending → text 的 updateMessageContent 是否带全量 content、
  是否需要额外 `getMessage` 补偿）。按 TDLib 行为推 updateMessageContent 是整条 content 覆盖，
  现有 `ChatPanel` 投影会重算整条气泡，理论上无需补偿，但**未经实测**。
- 未显示「试用/剩余次数」提示（官方 `transcribe_audio_trial_weekly_number` 来自 appConfig，
  本项目未接 appConfig 读取）。
