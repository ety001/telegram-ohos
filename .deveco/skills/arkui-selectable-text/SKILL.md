---
name: arkui-selectable-text
description: "Use when making ArkUI Text selectable (copyOption) or building text-selection menus on HarmonyOS — covers the four PC/2in1 traps: bindSelectionMenu vs bindContextMenu dual-menu conflict, system default right-click text menu causing menu-flicker, TextSelectionClearPolicy KEEP vs CLEAR sticky-selection trade-off, and Text({controller}) overload resolution. All verified on real 2in1 (API 26, HAD-W32)."
---

# ArkUI 可选文本与选区菜单：四个实测坑（F30 沉淀）

给消息气泡开文本可选（`copyOption`）+ 自定义选区菜单时，文档不够用，以下是 PC/2in1
真机实证（API 26，HarmonyOS 7.0.0.136）。完整实现见 `MessageBubble.ets` 选区翻译段。

## 坑一：bindSelectionMenu 与 bindContextMenu 右键双弹（文档只写了长按优先级）

文档只声明「长按时 bindSelectionMenu(600ms) 优先于 bindContextMenu(800ms)」，右键**没有
优先级规则**。实测：Text 上绑 `bindSelectionMenu(RIGHT_CLICK)` + 外层 Row 绑
`bindContextMenu(RightClick)` → **两个菜单同时弹出**（自定义选区菜单被消息菜单遮挡）。

结论：**不要用 bindSelectionMenu 承载业务菜单**（右键场景）。把「有无选区」的分流放进
`bindContextMenu` 的 builder：构建时判定选区有效性 → 有效渲染「复制片段/翻译片段」，
否则渲染完整消息菜单。builder 惰性求值，构建时读到的选区字段是新鲜的。

## 坑二：可选文本右键会先弹系统默认文本菜单 → 菜单闪现

文档说「未绑 bindSelectionMenu 时默认菜单 response type 是 LONG_PRESS」。PC 实测：
**右键可选文本也会弹系统默认文本菜单**，随后被气泡 bindContextMenu 菜单顶掉——用户看到
「旧菜单闪现一瞬 → 新菜单出现」。

修复：绑一个**空的** bindSelectionMenu 占位接管右键触发槽位（官方语义：接管后样式与触发
条件完全自定义，系统默认不再渲染）：

```ts
@Builder
export function emptySelectionMenu() {
  Row().width(0).height(0)
}
// Text 上：
.bindSelectionMenu(TextSpanType.TEXT, emptySelectionMenu(), TextResponseType.RIGHT_CLICK)
```

## 坑三：TextSelectionClearPolicy 的 KEEP/CLEAR 取舍（API 26.0.0 新增）

默认 `CLEAR_SELECTED_TEXT_ON_EXTERNAL_TOUCH`（外部触摸清选区）。改 `KEEP` 可让选区在
点别处后保持（桌面语义），但 ArkUI 层**没有任何「选区被清除」的可靠信号**——配合
「忽略空 onTextSelectionChange 回报」会让选区字段永久粘滞（菜单回不去完整版）。

结论：**保持默认 CLEAR + 忠实更新选区字段**（含空回报），粘滞与闪现都不是它的锅
（闪现的真凶是坑二）。除非确有「右键后选区必须保留」的产品需求，不要动这个策略。

## 坑四：Text({controller}) 构造重载解析

`.d.ts` 声明 `(content?: string | Resource, value?: TextOptions)`，但单参形式
`Text({ controller })` 会把对象字面量落进 content 槽位编译失败（"not assignable to
string | Resource"）。**双参形式可用**：`Text('', { controller })`（富文本分支内容传空串，
Span 优先级更高不受影响）。另注意 TextMenuController 只有 setMenuOptions/disable 系列，
**没有 close**——程序化关闭选区菜单只能走 TextController.closeSelectionMenu()。

## 验证清单（改选区相关代码必测）

1. 拖拽选中 → 右键：单菜单、无闪现；
2. 复制片段粘贴 = 选中文本；翻译片段 → 面板预览 = 选中文本；
3. 点空白取消选区 → 同一气泡右键恢复完整消息菜单（粘滞回归测试）；
4. 富文本气泡链接点击不破（可选模式下 Span onClick 行为需回归）；
5. 长按触屏路径仍可用（系统选择菜单 + editMenuOptions 追加项）。
