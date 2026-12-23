# F35 设置页视觉重构（分组骨架 / 对齐 / 控件一致性）

> 触发：用户反馈「垂直方向对齐不行；分组不合理；登出像超链接；浅色主题那项带背景色，每个 item 实际效果不一致」。

## 1 体检结论（改前的真实问题，逐条对得上反馈）

| # | 问题 | 证据 |
|---|---|---|
| 1 | 左缩进不统一 | 浅色主题/通知预览行 `padding.left=14`，其余行 `16` → 文字左缘差 2vp，肉眼即见"参差" |
| 2 | 上下留白不统一 | 各行 `top/bottom` 混用 10 / 12 / 14 → 行高从 ~44 到 ~52 跳变，节奏乱 |
| 3 | 单行有底色 | 浅色主题行单独挂 `backgroundColor(LIST_BG)`，其余透明 → 只有第一项"亮一块" |
| 4 | 无分组语义 | 六类配置平铺在一个 List，只有靠空白区分，没有任何分组标题 |
| 5 | 登出像链接 | 红色文本行 + 整行可点，无按钮外观 |
| 6 | 控件外观不统一 | 有的行右侧是 Toggle、有的是 `>` 字符、有的是文本按钮、有的是输入框，且各自 padding 不同 |

## 2 重构后的骨架（全部页面共用同一套常量语义）

```
Scroll
└─ Column(padding left/right 12)
   ├─ sectionHeader('外观与通知')  // 13 号次级色，卡内左缩进 16（父 12 → 屏幕 28）
   ├─ Card(Column, bg LIST_BG, radius 12, clip true)
   │   ├─ toggleRow(标题, 副标题)   // minHeight 52, 内容垂直居中
   │   ├─ rowDivider()             // 0.5vp DIVIDER，左缩进 16
   │   └─ toggleRow(...)
   ├─ sectionHeader('位置') → Card(输入框 + 保存按钮)
   ├─ sectionHeader('网络') → Card(navRow 代理设置 + ›)
   ├─ sectionHeader('存储') → Card(总占用 + 3 明细 + 底部按钮行)
   ├─ sectionHeader('关于') → Card(valueRow ×2)
   └─ sectionHeader('账号') → 登出按钮（46 高，红色 16% 淡底，文字居中）
```

- 行高：单行行 = 52；两行行 = `constraintSize(minHeight 52)` + `padding top/bottom 10`，内容整体居中；
- 左缘：屏幕 12（卡外）+16（卡内）= 28，**分组标题与行标题同一左缘**（实测 dumpLayout 全部 `x=559`）；
- 分组标题间距：`top 20 / bottom 8`，组与组之间节奏一致。

## 3 两个通用坑（写进 skill）

1. **`width('100%')` + `margin({left,right})` = 右侧溢出被裁**：子项 100% 是父内容区宽度，margin 再不进内容区，
   实际占位 100%+24，右侧超出部分被父件裁掉——表现是"卡片右缘贴屏幕、箭头/值消失"。
   正解：把左右留白提到父容器 `padding`，子项只 `width('100%')` 不带 margin。
2. **`SEARCH_BG` 当按钮底色不跨主题**：深色 #242F3D 在 #17212B 卡上可见；浅色 #F1F1F1 在 #FFFFFF 卡上几乎不可见
   → 按钮"消失成纯文字"。要用与主题无关的淡色叠加：`#2AEF5959`（危险）/ `#265288C1`（主色），
   在深/浅两种卡底上都成立。

## 4 验收

| # | 项 | 结果 |
|---|---|---|
| 1 | 所有行标题左缘一致 | ✅ dumpLayout `浅色主题/通知预览/静态地图 Key（高德）/代理设置/占用空间/应用版本` 均为 `x=559` |
| 2 | 卡片左右留白一致 | ✅ 卡片右缘 2584、窗口右缘 ~2604 → 20px ≈ 12vp；左侧同 |
| 3 | 行间分隔线存在且不越角 | ✅ y=638 取到 (54,64,74) 单像素线，卡片 `clip(true)` |
| 4 | 开关垂直居中 | ✅ Toggle 中心 y=592，标签块（标题 564..592 + 副标题）中心 ≈594 |
| 5 | 浅色主题项不再单独有底色 | ✅ 与其余行同在卡底上（s3f 深色 / s8c 浅色） |
| 6 | 登出是按钮 | ✅ s13c：整宽 46 高、红色 16% 淡底、文字居中 |
| 7 | 深/浅两主题下按钮都可见 | ✅ 深色 s13c / 浅色 s8c（清除缓存、保存、登出） |
| 8 | 分组合理（外观与通知 / 位置 / 网络 / 存储 / 关于 / 账号） | ✅ s8c、s3f |

截图：`s3f`（深色全页）、`s8c`（浅色全页）、`s13c`（深色底部：清除缓存 + 关于 + 登出按钮）。

## 5 遗留

- 「浅色主题」切换仍走 `router.clear() + replaceUrl(Index)` 重建整树（ArkUI V1 无脏检查），用户当前所见
  "切主题会跳回会话列表"是既有设计，未在本次改动；
- 无滚动位置记忆（设置页很短，暂不需要）；
- 未做无障碍/键盘焦点态（桌面端 Tab 走查未覆盖）。

## 附：登出按钮点击无反应 bug（2026-12-23 修复，e5b090e）

用户真机报：登出整宽红底钮点击无任何反应（对话框不弹）。

**取证**：三点探针（onClick/confirmLogout/showAlertDialog）+ 注入点击——因会话恰处于已登出态
（用户 F17 验收前置），设置页不可达，取证改为确定性探针（aboutToAppear 直调）+ 静态对照分析。

**双根因**：
1. §十二坑2 变体：登出 Text 的 onClick 位于 sectionAccount @Builder 深处，部分更新场景偶发
   不响应（同轮 F14 面板条目条 onClick 偶发失效实证同款）→ 修：点击上移到 wrapper Column
   （坑2 处方）。同构的清除缓存钮（:77）同批加固。
2. 顺带实锤独立缺陷：AuthService.sendAction 的 reject 一律传 **string**（"qr timeout"/error msg），
   调用方 `catch((err: Error) => err.message)` 全部拿到 **undefined**（F17 二维码登录
   "请求失败: undefined" 直证）→ 修：reject 统一 `new Error(msg)`（ExtraWaiter.reject 类型
   放宽为 Object）。

**requestQrCode 改 fire-and-forget**：TDLib 生成 QR token 需联网，慢网络下 Ok 响应可能远超
15s；官方语义只发请求，状态机推进（WAIT_OTHER_DEVICE 到达 → Index 路由 QR 页）才是 UI 信号，
不等待响应。

**遗留验证完成 ✅（2026-12-24，真实登出全链路）**：用户扫码登录后点登出钮 → 对话框弹出 ✓；
确认「登出」后曾暴露**第二层缺陷**（logOut → LoggingOut → Closed 后 TDLib 实例死亡、无重建、
LOGGING_OUT/CLOSED 无路由 → UI 停设置页）→ 修：TdClient.restart()（换新 client）、Index
LOGGING_OUT/CLOSED 路由回登录页（2862969）。真机闭环验证：logOut → 登录页自动返回 ✓。
另确认：sendAction reject string 陷阱的 err.message=undefined 同样影响 logOut 超时反馈（已随
reject(new Error) 修复）。
