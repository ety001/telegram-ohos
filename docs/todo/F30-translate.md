# F30 翻译完善

> BACKLOG 条目：`F30 | 翻译完善 | tone 参数、目标语言选择器、按选中片段翻译`
>
> 2026-12-30：§2 的「按选中片段翻译」已实现并真机闭环（见 §5/§6）。

## 1 本次完成

1. **目标语言选择器**：译文面板标题下加横向 chips（中文 / English / 日本語 / 한국어 / Русский / Español），
   当前语言高亮，点选即用同一原文重译（`requestTranslation(lang)`），无需回查消息。
   首次翻译的目标语言 = 上次选择（`translateTargetLang`），否则系统语言。
2. **失败态留在面板内**：原来失败直接关面板 + toast，用户失去上下文。现在面板内显示错误
   （如「操作超时」）+ **重试** 按钮，语言 chips 仍可切。
3. **tone 参数打通**：`MessageStore.translateText(text, lang, tone = '')` 已支持透传。
   **未接 UI**：1.8.63 schema 未给出 tone 的取值集合（官方注释只说"语气"），
   传错值会被服务端拒，故先保默认空串。

## 2 未做（2026-12-30 更新）

- ~~**按选中片段翻译**~~ → **已完成**，见 §5（原判断「属文本交互子系统」成立，
  实际实现比预估多踩 4 个 ArkUI 选区坑，见 §5.2）。

## 3 验收（真机）

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 面板含目标语言 chips，当前语言高亮 | ✅ 截图 oa1f.png（中文高亮） |
| 2 | 点 English → 标题变「翻译为 English」、高亮切换、重新发起翻译 | ✅ 截图 of1c.png |
| 3 | 请求失败（本环境服务端超时）时面板不关，显示错误 + 重试 | ✅ dump 到「操作超时」+「重试」两个节点 |
| 4 | 真实译文返回 | ⚠️ 无法验证：`translateText` 属服务端请求，本环境与 `searchPublicChat` 同样超时 |

## 4 备注

翻译结果取 `formattedText.text` 纯文本，**丢弃 entities**（斜体/加粗/链接样式不保留）。
如需保留，可把 entities 映射成 `RichSegment` 复用富文本渲染——另立任务。

## 5 按选中片段翻译（2026-12-30 实现）

### 5.1 实现

- **气泡文本可选**：`richBody()` 两个分支（纯 Text / Text+Span+ImageSpan）统一加
  `copyOption(CopyOptions.LocalDevice)`——文本气泡正文与媒体 caption 三处调用点
  （:1348/:2025/:2137）一并获得可选能力（改动最小覆盖，未单独排除 caption）。
- **选区捕获**：`onTextSelectionChange(start, end)` 持续跟踪选区索引（组件私有字段）。
- **菜单分流**（bubbleMenu 内）：`selectionActive()` 判定有真实选中文字 → 只渲染
  「复制片段 / 翻译片段」两项；无选区回退完整消息菜单。右键/长按双入口同享分流。
- **选区→文本映射**：纯文本直接 `substring`；富文本按非表情 Span 拼接串坐标系相交取子串
  （ImageSpan 位丢弃——表情不可译，边界可能差 1-2 字符，可接受）。
- **宿主复用译文面板**：`onTranslateSelection(text)` → ChatPanel.`translateSelection()` →
  复用现有面板/chips/重试；新增 `translateSourcePreview`（@State）——选区路径在标题下显示
  **灰色原文预览**（maxLines 3），让用户一眼确认翻的是片段而非整条；整条翻译路径置空该字段。
- **译文面板关闭钮**（用户报障：系统 X 在应用内深色下不可辨且与内容重叠）：
  bindSheet `showClose: this.sheetMode !== TRANSLATE_SHEET_MODE`（仅译文面板关系统钮，
  其余弹层不受影响）+ translateSheet 顶部 Row 自绘 `sys.symbol.xmark`（主题色 TEXT_SECONDARY）。

### 5.2 SDK 坑（逐条实证，勿凭文档想当然）

| 坑 | 文档说法 | PC 实测 | 采用方案 |
|---|---|---|---|
| `bindSelectionMenu` 与 `bindContextMenu` 同触 | 长按时 bindSelectionMenu(600ms) 优先于 bindContextMenu(800ms)；**右键无优先级说明** | 右键时**两个菜单同时弹出**（自定义选区菜单被消息菜单遮挡） | 弃用 bindSelectionMenu 承载功能，分流并入 bubbleMenu |
| 可选文本右键弹系统默认菜单 | 「默认菜单 response type 为 LONG_PRESS」 | **右键也弹系统默认文本菜单**（先弹系统菜单→被气泡菜单顶掉 = 「旧菜单闪现后变新菜单」） | 绑**空的** `bindSelectionMenu(TextSpanType.TEXT, emptySelectionMenu(), TextResponseType.RIGHT_CLICK)` 占位接管该触发槽位，抑制系统默认菜单 |
| `TextSelectionClearPolicy`（API 26.0.0 新增） | 默认 CLEAR：外部触摸清选区 | 曾误判闪现根因改 KEEP + 忽略空选区回报 → 引发**选区粘滞**（选区永不清除，菜单回不去）；闪现真凶是上行的系统默认右键菜单 | 回退 KEEP/忽略空回报，保持默认 CLEAR + 忽略空菜单槽位；取消选区后菜单正确回退完整版 |
| `Text({controller})` 构造重载 | TextInterface 声明 `(content?, value?: TextOptions)` | 单参对象字面量落进 content 槽位编译失败；**双参形式可用**（本轮最终未用 controller） | ——（TextMenuController 无 close 方法，弃 controller 路线） |

### 5.3 验收（真机 2026-12-30，六轮迭代收敛）

| # | 验收项 | 结果 |
|---|---|---|
| 1 | 拖拽选中片段 → 右键只弹「复制片段/翻译片段」单菜单，无闪现 | ✅（六轮版用户实证「①全部正常」） |
| 2 | 「复制片段」粘贴 = 选中文字（纯文本+富文本气泡） | ✅ |
| 3 | 「翻译片段」→ 面板灰色原文预览 = 选区文字，✕ 关闭正常（深色可见） | ✅ |
| 4 | 点空白取消选区后右键 → 恢复完整消息菜单（粘滞解除） | ✅ |
| 5 | 无选区右键 → 完整消息菜单零回归；整条「翻译」仍打开面板（无预览行） | ✅ |
| 6 | 富文本气泡链接点击正常 | ✅ |
| 7 | 真实服务端译文返回 | ⚠️ 环境限制（`translateText` 服务端超时，面板显示「操作超时+重试」即证请求参数正确发出——与 §3 同口径） |

### 5.4 遗留

- tone 参数仍未接 UI（1.8.63 schema 无取值集合，不变）。
- 富文本选区含表情时映射丢弃表情位（边界 ±1-2 字符），未做精确 UTF-16 对齐。
- 真实译文依赖服务端，待网络环境恢复后按 §3#4 口径复验。
