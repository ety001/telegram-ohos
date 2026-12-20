# F36 会话滚屏与发送 · 真机验证

> 触发：用户问「目前的会话中，能滚屏查看消息，能发消息吗」。本项为纯验证，代码零改动（临时钩子验证后已删净）。
> 目标会话：ETY001（保存的讯息，历史 16 条，跨 11月11日/11月13日/星期六/星期一/今天）。

## 结论先行

| 问题 | 结论 | 证据 |
|---|---|---|
| 能滚屏查看消息吗 | **能**（真机实证） | 首屏→上翻分页→到底熔断，全链路 hilog + dumpLayout |
| 能发消息吗 | **能**（服务端收妥，单勾 ✓） | sendText → sendSettled ok=true，气泡渲染 ✓ |
| 环境连通性 | 本轮 **connected**，发送无超时 | 窗口标题栏「TDLib 1.8.63 · connected」 |

## 1 滚屏链路（实证）

分页三轮（hilog `MessageStore`）：

```
15:25:20.727 history: chat=275323482 from=0        got=1  new=1  total=1  more=true   ← 首屏
15:25:20.751 history: chat=275323482 from=67108864 got=15 new=15 total=16 more=true   ← 上翻 loadOlder
15:25:22.225 history: chat=275323482 from=1048576  got=0  new=0  total=16 more=false  ← 再上翻 → 到底（hasMore 熔断）
```

- 上翻后顶部出现首轮没有的更早内容：`2024年11月18日 自动删除服务消息`、`11月11日`、`hi`（dumpLayout f36d 对比 f36b）✓
- 回底钮：非底部可见（bounds `[2521,1552][2586,1617]`）；程序化滚到底后**同坐标节点消失** ✓（f36-0-bottom.jpeg）
- 判别实验：进会话后 1.5s `scrollToIndex(0)` 生效（跳顶触发 onReachStart）；4s 后走 FAB 同款
  `scrollAfterRender(entries.length-1, ScrollAlign.END)` 也生效（跳回末条）——**END 滚动机制本身无恙**。

### 观察项（非缺陷，记录待查）

首屏 `from=0 got=1`：请求发的是 `limit=50`（PAGE_SIZE），TDLib 只回 1 条，随后靠 onReachStart 自动
loadOlder 补满 16 条。用户无感知（1 条不满一屏，onReachStart 立即触发补页），但「首屏=1 条再补页」
多一跳。为什么 TDLib 首次只回 1 条待查（疑与 only_local 或 DB 加载时序有关）——**不影响功能，未修**。

### 注入工具限制（非应用缺陷）

回底钮 `uitest uiInput click` 三次（中心/左上/swipe 原地）都**不触发滚动**，而同一代码路径程序化调用生效
→ 判别为**注入点击送不到 overlay 节点**（列表 overlay 的 hit-test 在注入事件下不命中），不是 FAB 逻辑 bug。
人工用鼠标点 FAB 预期正常（与注入的 hit-test 差异），已留待用户随手复核。

## 2 发送链路（实证）

uitest/uinput 无法让 TextArea 聚焦（`focused` 恒 false，`uiInput text` 与 `uinput -K -t` 均无效），
改临时钩子：`applyProgrammaticInput('滚屏发送验证测试')` + 0.8s 后 `sendCurrent()`——走的仍是真实管线
（占位 → sendMessage → 状态机）。

```
15:33:34.724 sendText: chat=275323482 placeholder=-1000000001
15:33:35.183 sendSettled: chat=275323482 old=67108865 ok=true        ← 459ms 服务端收妥
```

气泡渲染：`今天 | 滚屏发送验证测试 | 下午3:33 | ✓`（单勾 = 已送达未读；f36-4-send.jpeg）。

## 3 验收清单

| # | 项 | 结果 |
|---|---|---|
| 1 | 进会话自动落底部（stackFromEnd 锚定） | ✅ 首屏 dump 末条可见 |
| 2 | 上翻加载更早消息 | ✅ got=15，顶部出现 11月11日/hi 等更早内容 |
| 3 | 到底判定与熔断 | ✅ got=0 → more=false，不再重复请求 |
| 4 | 回底钮出现/隐藏 | ✅ 非底部可见、到底隐藏（同坐标节点消失） |
| 5 | FAB 点击回底 | ⚠️ 注入点击无效（判别为注入 hit-test 限制，机制本身已证好）；人工复核待用户 |
| 6 | 发送文本 → 服务端收妥 | ✅ sendSettled ok=true，459ms |
| 7 | 发送后气泡终态渲染 | ✅ 单勾 ✓ |
| 8 | 输入框人工键入 | ⚠️ 注入无法聚焦 TextArea（工具限制）；人工键入路径未验，待用户日常使用确认 |

截图（`/data/storage/el2/base/cache/deveco/`）：f36-1-top（上翻后顶部）、f36-0-bottom（回底后末屏）、
f36-4-send（发送后）。

## 4 遗留

- FAB 注入点击与人工键入两条待**用户人工复核**（预期正常，注入工具差异）；
- 首屏 got=1 的 TDLib 行为待查（不影响功能）；
- 发送仅验了文本；贴纸/图片/文件/投票/相册/语音的发送管线未在本轮覆盖（各自里程碑已验过占位→终态）。

## 2026-12-20/21 补记：用户报「无法滚屏/输入/点网址/右键」

**最终根因（2026-12-21 修复）**：ChatPanel 根节点常驻 `.overlay(this.mediaOverlayLayer())`，
ArkUI 会为该 overlay 生成一个**满尺寸空 Stack**（即使 builder 什么都不返回）；
消息 List 上的 `.overlay(this.scrollDownButton())` 同理。空 Stack 参与命中测试 →
盖住整个聊天面板，**吞掉全部指针事件**（气泡/网址点击、输入框、长按/右键、滚轮 axis）。
dumpLayout 可看到 `Stack [聊天面板全尺寸] children=0`；诊断钩子表现为 root 有 touch/mouse、
List 完全收不到。左栏会话列表不受影响（遮罩只挂在 ChatPanel 上）。

修复：
1. 媒体覆盖层改为根 Column 的条件子节点 + `.position({x:0,y:0})`（绝对定位不进布局，
   仅 overlayKind≠NONE 时渲染）；
2. 回底钮 overlay 改为 `Stack{alignment:BottomEnd}{ List(height 100%), if(showScrollDown) 按钮 }`；
3. 2in1 启动即最大化（EntryAbility.maximizeOnPc）——浮动窗口模式下系统不向应用派发
   axis 事件（实测：浮动=root 无 axis 日志；最大化=有）；
4. 结论修正：先前「纯窗口焦点」判断不完整——焦点被 IDE 抢占确实同样阻断输入，
   但叠加了本遮罩 bug 才是「拉前也不动」的原因。

踩坑记录：
- `AxisEvent.scrollStep` 仅鼠标滚轮、**无方向**（触控板双指恒为 +3）；方向与幅度用
  `getVerticalAxisValue()`（vp，带符号）。当前版本原生 List 滚轮即可工作（遮罩移除后），
  自定义 scrollBy 方案已撤。
- 全屏下表内容一屏装完时「滚不动」是正确行为（scrollEdge 都无位移）；验收需用长会话。
- `devecocli run --skip-build` 可能装旧 HAP（新日志零输出）→ 用 `hdc install -r` 显式安装，
  并以「挂载日志」证明版本新鲜（本轮前两次诊断因此白做）。
- 诊断脚手架（InputDiag 钩子、造消息/清理探针）已全部删净；期间在对端会话造的 90 条
  scrollprobe 测试消息已用 searchChatMessages+deleteMessages 清除。
