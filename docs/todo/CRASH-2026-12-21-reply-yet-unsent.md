# cppcrash 复盘：回复未确认消息 → TDLib abort 崩溃循环（2026-12-21）

> 触发：用户提供两份 DevEco 导出的 cppcrash（08:25:10 / 08:25:16，v0.3.0）。
> 结果：已修复（TDLib 补丁 0004 + 客户端双保险），应用从「每次启动必崩」恢复可用。

## 现场

- 两份均 `SIGABRT(SI_TKILL)`，栈落在 libtdjson.so 内部线程（raise→abort→tdjson 帧），
  无 JS 栈；第一份发生在 `sendText` 后 2ms，第二份在重启后 6 秒（`authorizationStateWaitTdlibParameters` 之后）。
- 崩溃前日志（faultlog 尾部）：`MessageStore: sendText: chat=7411988007 placeholder=-1000000001`。

## 定位（关键手段：TDLib 日志回调）

本地未 strip 副本与崩溃库 BuildID 不一致（`3ab90408` vs `363be1ef`），GitHub 无 Release 资产，
符号化不可靠。改为给 NAPI 桥加 `initLog(verbosity)`：`td_set_log_message_callback` → `OH_LOG_Print`
（tag `TdlibNative`），verbosity 5 全量打开后复现，faultlog/hilog 直接带出：

```
[0][MessageInputReplyTo.cpp:149] local message 83.34 in not a topic in chat 7411988007 with flags 128
[3][MessagesManager.cpp:22308] Ready to send yet unsent message 87.1 to chat 7411988007
```

## 根因链

1. 用户对一条**尚未被服务器确认**的消息（yet-unsent，本地 id）发起「回复」，发送时带上非法 `reply_to`；
2. 该消息未能发出，留在 TDLib 的 unsent 队列（持久化在 DB）；
3. TDLib 每次启动加载后**自动重放 unsent 消息** → `MessageInputReplyTo::get_input_reply_to` 对
   非 server id 的回复目标执行 `LOG(FATAL)` → abort；
4. 毒消息永远发不出去 → 每次启动必崩（实测连崩 3 次，进程存活 ≤12s）。

## 修复

- **TDLib 补丁 0004**（`patches/0004-no-abort-on-invalid-reply-target.patch`）：
  `LOG(FATAL)` → `LOG(ERROR)` + `reply_to_message_id = MessageId()`（丢弃引用，消息照常发送）。
  本机增量重编（巡检：`ninja -C ~/DevEco/build/td-ohos-arm64 tdjson`，Cellar openssl 4.1.0 缺目录时
  以 4.1.1 软链补齐）→ strip → 等长脱敏（8 处 brew 路径）→ 替换入库库（sha256
  `6ad93967…`，BuildID `c4f774a8…`），SHA256SUMS 同步。
- **客户端双保险**：
  - 气泡菜单「回复」仅对已确认消息显示（`messageId > 0 && state ∉ {SENDING, FAILED}`）；
  - `MessageStore.sendText` 兜底：目标在缓存中且带 `sending_state` 时丢弃 reply 引用并告警。
- **诊断常开**：`EntryAbility.onCreate` 调 `initLog(1)`（WARN/ERROR/FATAL → hilog tag `TdlibNative`），
  崩溃时 faultlog 自动带致命原文；深度排查临时改 5。

## 验证

- 修复后启动：进程稳定存活；TDLib 日志显示毒消息被重放并成功送出
  （`Deleting yet unsent message 87.1 ... from add sent message`），unsent 队列清空，无 abort。
- 客户端：回复菜单对本地占位消息不显示；对正常消息回复不受影响（代码路径未变）。

### 回归验收（2026-12-22 真机，发送链路无回归）

崩溃修复后的发送链路端到端复测（临时钩子走真实管线：`applyProgrammaticInput` + `sendCurrent`，
钩子已删净）：

| # | 项 | 结果 |
|---|---|---|
| 1 | 普通发送 | ✅ `sendText: placeholder=-1000000001` → 气泡出现、单勾 ✓（send_1_result.png） |
| 2 | 回复已确认消息 | ✅ 回复目标 4.2s 内转为 SENT（reply-target=190840832）→ 第二次 sendText（placeholder=-1000000002）**未触发**「回复目标未确认，丢弃引用」告警，reply 引用保留；气泡带引用头「你 / 回归-普通发送」 |
| 3 | 无崩溃 | ✅ 全程无 `TdlibNative` fatal、无 SIGABRT，进程存活 |

结论：0004 补丁与客户端双保险对正常发送/回复路径零副作用；回复守卫只拦未确认目标。

## 教训

1. **不要用符号化赌**：BuildID 不匹配的 unstripped 库会给出完全误导的栈（本轮先是怀疑
   OpenSSL/媒体上传）。二进制按官方头文件断言 + 无符号时，直接开 TDLib 日志回调是最快路径。
2. **TDLib 的 LOG(FATAL) 都是进程级地雷**：客户端能构造出的非法输入（reply_to 等）应在客户端
   拦截；上游未见修复，已按仓库补丁机制固化 0004。
3. 崩溃日志（faultlog）里的 stderr 段不一定含 TDLib 输出；自建日志回调比事后抓现场可靠。
