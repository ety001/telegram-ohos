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
| 发送按钮 | t572：发送钮继承 `historyAttach` = 44×46（chat_helpers.style:1046；新版符号名 historySendSize） | 44×46 ✓（c95c103，dumpLayout 复测） |

## 五、列表/设置类页面的骨架约定（F35）

用户反馈"对齐不行、分组不合理、每项效果不一致"时，先量化再动手：用
`hdc shell uitest dumpLayout -p /data/local/tmp/x.json` 抓同类节点的 `bounds`，
把**左缘 x** 和**行高**列出来，参差会立刻暴露（F35 实测发现 14 vs 16 两种左缩进、10/12/14 三种行 padding）。

统一骨架（一页一页照着套，别再手改行内 padding）：

```
Scroll → Column(padding left/right 12)
  ├ sectionHeader  13 号次级色；padding {left:16,right:16,top:20,bottom:8}
  └ Card           bg LIST_BG, radius 12, clip(true), width('100%')  ← 不带 margin
      ├ 单行行      height 52，内容垂直居中，卡内 padding left/right 16
      ├ divider     0.5vp DIVIDER，左缩进 16（不与文字左缘错开）
      └ 两行行      constraintSize(minHeight 52) + padding top/bottom 10
```

- 屏幕左缘 = 12（卡外）+ 16（卡内）= 28vp；**分组标题与行标题同左缘**（标题用同样的 left:16）；
- 破坏性动作（登出/删除）用**整宽按钮**：高 46、`borderRadius 12`、底色红色 16% 叠加、文字居中
  15 号 Medium —— 纯红字整行可点会被用户读成超链接；
- 同组内所有行共用卡底，**不要给单个行挂 `backgroundColor`**（一挂就成"补丁"）。

### 两个必踩的通用坑

1. **`width('100%')` + `margin({left,right})` → 右侧溢出被父件裁掉**。
   100% 指父内容区宽度，margin 不参与内容区计算 → 实占 100%+24。
   症状：卡片右缘贴屏幕、右侧箭头/数值/开关位置异常。
   正解：左右留白提到父容器 `padding`，子项只写 `width('100%')`。
2. **`ChatUi.SEARCH_BG` 当按钮底色不跨主题**：深色 `#242F3D` 在 `#17212B` 卡上可见，
   浅色 `#F1F1F1` 在 `#FFFFFF` 卡上几乎不可见 → 按钮"退化成纯文字"。
   要跨主题就用**与底色无关的淡色叠加**：危险 `#2AEF5959`、主色 `#265288C1`；
   自检方法：浅色主题下截图看按钮边界是否还存在。

## 六、day 主题实值速查（F20 §8 落地，勿重复推导）

解包副本：`/data/storage/el2/base/cache/deveco/theme_extract/day-base/colors.tdesktop-theme`
（Night 同目录 night-base；官方深浅两套都在里面，键名一致，直接 grep 对比即可，别猜"浅色下
这个色应该是什么"）：

| 键 | day | night |
|---|---|---|
| historyTextIn/OutFg | windowFg（=黑/白） | 浅蓝白系 |
| historyFileIn/OutIconFg | msgInBg/msgOutBg | 同左 |
| msgWaveformInActive | windowBgActive | #549cd7 |
| msgWaveformInInactive | #d4dee6 | #4c5661 |
| msgWaveformOutActive | #5ebd66 | #ffffff |
| msgWaveformOutInactive | #ade3ae | #ffffff2d |
| msgInShadow / msgOutShadow | #748ea229 / #3ac3461d | alpha=00（无投影） |
| shadowFg | #00000018 | #04080e56 |

气泡投影形态（cached_round_corners.cpp `FillRoundShadow`）：`msgShadow=2px` **无模糊**实色带
画在气泡正下方 + 底角圆角图。ArkUI 落地 `.shadow({radius:2, offsetY:2, color})`——
**radius:0 在真机不渲染任何像素**（必 >0）；radius 2 ≈ 3.2px 羽化带，像素实测 5px 渐变带，
起点色与官方 alpha 混合值一致。

## 七、浅色适配的"白字假定"陷阱（F20 §8.3 扫描法）

深色主题时代写的 `isOutgoing ? '#FFFFFF' : X` / `'#E4ECF2' : X` 一类**假定 out 气泡是深底**的
条件色，切浅色后全部踩雷（白字叠 #EFFDDE 不可见——像素采样 darkest=#E4ECF2 实证过）。
清扫分类三问：

1. 出现在注释还是代码？（grep 行内 `//` 前置判断）
2. 是否 `isOutgoing` 条件色？→ 假定深底的分支需换 token（dark 值=原硬编码，light 值查
   day-base 对应键）
3. 是否黑 scrim 遮罩上的白字（媒体时长/播放钮/选中染色等）？→ 两主题通用，**保留不 token 化**
   （别过度改造）。

判定保留清单：媒体遮罩白字/时长胶囊、投票对错绿、位置卡深底、错误红点白字、
主题无关按钮叠加色（F35：#265288C1 / #2AEF5959）。

## 八、输入区实值补遗（2026-12-22 落地，勿重复推导）

| 对象 | 官方符号 = 值（t572 pin 实证，勿引新版符号名） | 我们的落地 |
|---|---|---|
| 输入区上下 padding | `historySendPadding: 9px`（ui/chat/chat.style:314；compose_controls.cpp:2594 使用） | 容器 padding top/bottom 9 ✓（dumpLayout 62vp=44+9×2 / 64vp=46+9×2 复测） |
| 发送钮 | 无 historySendSize 符号——t572 里发送钮继承 `historyAttach: IconButton` `width:44px height:46px`（chat_helpers.style:1046-1048）；"historySendSize" 是新版才有的名字 | 44×46 ✓（dumpLayout 71×74px） |

**查 style 符号先 grep 本地 pin 快照**：本地两份副本（deveco/tdesktop 为新 master、
t572 为 pin 版）符号名不同（新版才有 historySendSize），写进文档前必须在 t572 里
grep 确认符号存在，否则后人复核会扑空。

注意：`bubbleTimeRow`（F08 相册时间行）自带 `.width('100%')`——放进 **hug 容器**会把气泡拉满
全宽（F25 媒体尾巴踩坑：captioned 气泡被拉到聊天区全宽，color-bisect 上色定位）。复用前先确认
宿主容器是定宽（album/location 均定宽 padding 容器所以没问题）。
