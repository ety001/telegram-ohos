---
name: tdesktop-fidelity
description: 从 telegram-desktop 源码取真实样式实值并核对我们 ArkUI 渲染。当需要 1:1 还原某个尺寸/圆角/字号、判断"官方到底是加号还是胶囊"、或核对某项已实现值是否符合官方时使用。
---

# 用 tdesktop 源码取实值（别猜、别凭肉眼）

## 一、实值在哪（参考源码布局）

参考副本：本机 `~/.../deveco/tdesktop`（或 `t572/Telegram`）。**`.style` 文件是唯一权威**，
`.cpp` 里只有"怎么用"，数值都回到 `.style`：

| 想查的东西 | 文件 |
|---|---|
| 消息气泡（内边距/最大宽/圆角/日期字体/尾巴/服务消息） | `SourceFiles/ui/chat/chat.style` |
| 会话列表行（行高/头像/文本列/角标/日期） | `SourceFiles/dialogs/dialogs.style` |
| 输入区（发送钮尺寸、图标位置、录音字体） | `SourceFiles/chat_helpers/chat_helpers.style` |
| 通用字体与颜色变量（`fsize`、`roundRadiusLarge`…） | `ui/td_common.style` / 引用方 `using` 链 |

## 二、三个必踩的坑

1. **`.style` 里的 `using "..."` 是继承链**：`bubbleRadiusSmall: roundRadiusLarge;` 这类是符号引用，
   值在别处（找不到就说明那份 style 不在快照里，别硬猜，改用可测量的几何反推）。
2. **数值 ≠ 渲染结果**：`msgPadding(11,8,11,8)` 是气泡内边距，`msgMargin(16,6,56,2)` 是**外层**边距；
   两者都"对"才等于官方观感，改前必须确认改的是哪一层。
3. **有些几何是算出来的**（最容易看错）：服务消息圆角不是常量，而是
   `HistoryServiceMsgRadius() = (padding.top + fontHeight + padding.bottom) / 2` = **半高胶囊**。
   碰到"半径/间距看起来怪"的，先去 `.cpp` 搜同名函数看是不是算出来的。

## 三、核对流程（改之前必做）

1. 在 `.style` 找到对应条目，记下**原始数值与单位**（px = 我们的 vp）；
2. 在 `.cpp` 确认它是被谁、按什么条件使用的（例如 `msgServiceBg` 走 `FillRoundRect` + 圆角数组）；
3. 改我们的 ArkTS，**只改有依据的那一项**，注释里写清楚"官方哪个符号 = 多少"；
4. 真机量测**墨迹/几何**而不是看截图：
   - 胶囊/圆角：量"顶行左端 x"与"中线左端 x"的差值，约等于半径 → 是圆角还是胶囊一测便知；
   - 行高/边距：`uitest dumpLayout` 拿节点 bounds，除以 density（本机 1.6125）得 vp。
5. 把"官方符号 → 数值 → 我们的落地值 → 实测"四列一起记进 `docs/todo/`，避免下次重复推导。

## 四、已核对过、勿重复推导的实值（截至 F28）

| 对象 | 官方符号 = 值 | 我们的落地 |
|---|---|---|
| 会话列表行高/头像 | `dialogsRowHeight 62` / `photoSize 46` | `ChatMetrics.ROW_HEIGHT/ROW_AVATAR` ✓ |
| 行内边距/文本列 | `padding(10,8,10,8)` / `nameLeft,textLeft 68` / `nameTop 10` / `textTop 34` | ✓ |
| 未读角标 | `dialogsUnreadFont 12 bold` / `height 19` / `padding 5`；标未读圆点 8 | ✓ |
| 气泡内边距/最大宽 | `msgPadding(11,8,11,8)` / `msgMaxWidth 430` | textBubble ✓ |
| 气泡圆角 | `bubbleRadiusLarge 16`；`bubbleRadiusSmall = roundRadiusLarge`(12) | `groupedRadius()` ✓ |
| 气泡尾巴 | 图标 `bubble_tail@2x` = 6×10vp，内下角对齐气泡外下角 | SVG + overlay ✓ |
| 服务消息 | `msgServicePadding(12,3,12,4)` / `msgServiceMargin(10,10,10,2)` / `semibold 14` / **胶囊(半高)** | ✓（F28） |
| 发送按钮 | `historySendSize size(44,46)`，图标位 (10,11) | 44×44 居中（近似，未逐 px 核） |
