# F22 草稿持久化 + 输入栏消失缺陷

> BACKLOG 条目：`F22 | 草稿持久化 | 重启后输入框内容丢失（DraftStore 仅内存）`

## 0 背景

`DraftStore`（M6-1）此前只在内存保存草稿：切会话能记住，**重启即失**。
备注：TDLib 1.8.63 无 saveDraft，云端草稿只能读不能写，所以本地持久化是唯一出路。

## 1 实现

- 落盘位置：`context.filesDir/drafts.json`，内容为整份 JSON 快照 `{ "<chatId>": "<text>" }`。
- `init(context)`：`EntryAbility.onCreate` 调用（与会话列表行渲染同序），**同步**读盘 + 回填 + 通知。
- `save/clear/reset` 后同步重写整份文件（草稿只在切会话/发送时变，频率低）。
- 脏数据逐条跳过；文件不存在/读失败一律当空，不影响启动。

### 为什么不用 preferences

先按 `@ohos.data.preferences`（独立文件 + 单键 JSON）实现，实测：`put/flush` 的 Promise
**在此设备上不 resolve**，落盘文件永远停在 `'{}'`（诊断用 AppStorage 记录到 `persist=go` 之后再无更新）。
文件 I/O（`fileIo.openSync/writeSync`）行为确定，改为文件方案后才跑通。

## 2 三个把草稿"抹掉"的坑（都已修）

1. **启动期状态流转误清**：`Index.syncChatStoreLifecycle` 在非 READY 分支调 `DraftStore.reset()`，
   而 App 启动时会先经过 `init/waitXxx` 等非 READY 状态 → 刚 `init` 加载的草稿立刻被清成 `{}`。
   修：只在「上一次是 READY 且这次不是」时清（`lastAuthState`）。
2. **空文本回写抹草稿**：切会话/销毁时无条件 `save(activatedChatId, inputText)`，当恢复时序里
   `inputText` 还是空串时会把已加载的草稿删掉。修：加 `inputDirty`（`TextArea.onChange` 命中
   非回声值才置位），保存条件 = `inputDirty || inputText.trim().length > 0`。
3. **`Stack` 高度测量不确定 → 输入栏被挤出窗口**（顺带修的既有缺陷，见下节）。

## 3 顺带修复：聊天输入栏消失

现象：进入会话后窗口底部看不到输入栏，`dumpLayout` 里只有 `Column [1168,1722][2605,1724]`（2~3px），
也正因为如此，本任务最初连"打字测草稿"都做不到。

排查过程（全部靠 dumpLayout 量几何，不看眼）：

| 试验 | 结果 | 结论 |
|---|---|---|
| 给 List 固定 `height(600)` | 输入栏出现 | 输入栏本身能渲染，是被挤没的 |
| 去掉包裹 List 的 `Stack`（改用 `.overlay`） | 仍消失 | 不是内层 Stack 的锅 |
| `stackFromEnd(true)` 关闭 | 仍消失 | 不是 List 的这个属性 |
| 把根容器 `height('100%')` 换成 `height(773)`（实测值） | 输入栏出现 | 根容器高度解析错 |
| 根容器改 `layoutWeight(1)` | **输入栏正常** | 用父容器分配的高度，别用百分比 |

最终改法：`ChatPanel` 根容器 `Stack` → `Column` + `.overlay(this.mediaOverlayLayer())`，
根 Column 用 `.layoutWeight(1)`；回底浮钮从 `Stack` 子项改为 `List.overlay()`。
（媒体覆盖层/回底钮都用 overlay，不参与布局测量。）

## 4 验收（真机，MateBook Pro / density 1.6125）

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 输入栏在窗口内正常显示（回形针/输入框/笑脸/麦克风） | ✅ 截图 bm1c.png、cf1c.png |
| 2 | 切会话保存草稿并在会话列表显示「草稿: …」 | ✅ 截图 br1c.png（草稿: 草稿测试ABC） |
| 3 | 重启后草稿仍在列表显示 | ✅ 截图 ce1l.png（草稿: 手工草稿XYZ，文件 system 侧读到同样内容） |
| 4 | 重启后进入会话，草稿恢复到输入框 | ✅ 截图 cf1c.png |
| 5 | 未改动输入时切走不清草稿 | ✅ 切到 ETY001 后 `drafts.json` 内容不变 |
| 6 | 落盘文件内容正确 | ✅ `cat .../haps/entry/files/drafts.json` → `{"7411988007":"手工草稿XYZ"}` |

> 本机 `uitest uiInput text/inputText` 注入全部失效（搜索框也打不进字），
> 所以第 2/4 项用「临时 AppStorage 钩子注入 inputText」代替真实打字，验证后钩子已删除
> （`grep dbgDraft22` 为空）；第 3/5/6 项是纯数据链路，用真实重启 + 直接读沙盒文件验证。

## 5 遗留

- 发送成功清草稿走原有 `clear()`，未单独回归。
- 草稿文件为明文（沙盒内），未加密；如需与 TDLib 同级保护另立任务。
- 未做「草稿随会话删除/退出群自动清理」。
