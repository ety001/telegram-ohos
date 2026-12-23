# F38 2in1 桌面窗口与登录页形态

> 起因：用户真机截图报三个 2in1 桌面形态问题（登录页）：窗口强制全屏、登录卡片窄条居中于
> 大片空背景、手机号输入框 placeholder 黑色不可见。

## 1 窗口总是全屏 → 2in1 自由窗口 + 记住尺寸

- 根因：`EntryAbility.maximizeOnPc()`（2026-12-20 workaround：浮动窗口不派发 axis 事件的
  规避——当时消息列表滚不动）。现代码已无 onAxisEvent 依赖，列表滚动由 ArkUI 系统滚轮链路
  承担，该规避失去存在意义且与官方桌面"自由窗口"形态冲突。
- 修复（`applyDesktopWindow`，仅 2in1 生效）：
  - 默认窗口 900×720vp（参照官方桌面登录窗量级），`mainWindow.resize()`；
  - `windowSizeChange` 持久化到 `filesDir/window.json`（fileIo，vp 记录）；
  - 启动恢复上次窗口化尺寸；≈满屏（width ≥ 0.9 屏宽，最大化）不持久化——退出时最大化者
    下次回落默认；
  - 合法区间护栏（w/h ≥ 480）。
- 遗留观察：resize(900vp) 被系统 clamp 到 520×683vp 实测生效值——窗口管理器对自由窗口
  初始尺寸有约束，非全屏自由窗口目标已达成（520×683 接近手机竖屏比例，可用性正常）；
  若后续发现可调，用 `setWindowRect` 再试。
- 回归风险：axis workaround 移除后，浮窗模式触摸板滚动理论上不受影响（滚动走 ArkUI 系统
  链路）；若用户实测浮窗滚动异常，回退方案=窗口按钮最大化（仍支持）。

## 2 登录卡片窄条 → 自适应宽度

- `AuthUi.CARD_MAX_WIDTH = 520` 新常量；五张 AuthUi 卡片（Login/Verify/Password/Proxy/
  Credentials/QrLogin）统一 `width('100%').constraintSize({ maxWidth: 520 })`：
  窄窗口撑满-边距、宽窗口封顶居中（官方桌面登录窗形态）。

## 3 placeholder 黑色不可见 → 主题色

- 五页全部 TextInput 补 `.placeholderColor(AuthUi.TEXT_SECONDARY)`（深色浅灰 / 浅色中灰），
  对齐官方 hint 色。此前该属性全缺省（默认黑色，深色卡片上不可见）。

## 4 验收（真机 2in1，登录页）

| # | 项 | 结果 |
|---|---|---|
| 1 | 非全屏自由窗口 | ✅ f38_a.png：520×683vp 浮动窗（旧 build 为全屏） |
| 2 | 卡片填满窗口 | ✅ f38_a_thumb.png：内容撑满窗口宽，无窄条居中空背景 |
| 3 | placeholder 深色可读 | ✅ f38_a_thumb.png："例如 +86 138 0000 0000" 浅灰清晰 |
| 4 | placeholder 浅色可读 | ✅ f38_light_zoom.png：中灰清晰 |
| 5 | 深浅两主题 | ✅ 双主题截图（f38_a / f38_light_zoom）|
| 6 | 手机形态不回归 | 未回归验证（resize/maximize 逻辑仅 2in1 分支；phone 行为零改动）——待人工 |

## 5 提交

- 窗口自由化+卡片自适应+placeholder 主题化（一次提交）
- window resize 被 clamp 至 520×683 的系统行为待观察（F38 §1）
