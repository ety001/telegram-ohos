# F32 视频播放倍速

> BACKLOG 条目：`F32 | 视频播放倍速 | 播放器仅 seek，无 0.5x–2x 倍速`

## 0 API（官方文档实证）

`devecocli docs read .../Interface_AVPlayer/arkts-apis-media-avplayer`：

```
setPlaybackRate(rate: number): void      // API 20+
  只能在 prepared | playing | paused | completed 调用；
  API ≥ 26.0.0 取值范围 [0.125, 8.0]（低于 26 为 [0.125, 4.0]）；
  生效经 on('playbackRateDone') 确认；直播场景不支持。

setSpeed(speed: PlaybackSpeed): void     // API 9+，固定枚举
  PlaybackSpeed 枚举只有 0.75/1.00/1.25/1.75/2.00，没有 1.5×，
  且枚举项随版本变动风险高 → 本项目改用 setPlaybackRate（目标 API 26）。
```

## 1 范围

- 播放器底部控制区新增倍速按钮，展示当前倍速（`1×` / `1.5×` / `2×` / `0.5×`）。
- 点击弹出菜单选择：`0.5×  1×  1.5×  2×`（当前项高亮）。
- 切换立即生效，并**在播放器重新准备（换视频/重开）时沿用用户上次选择**（会话内记忆）。
- **不做**：任意倍速滑杆、音频消息倍速（官方语音消息倍速另属一项）、长按临时加速。

## 2 任务

- [x] 0. `VideoPlayerController`：`rate` 字段 + `setRate(rate)`（状态门禁 + `setPlaybackRate` +
      `playbackRateDone` 日志）；`prepared` 时若 `rate !== 1` 自动补设（保证开播即生效）。
- [x] 1. `VideoPlayCover`：底部栏加倍速按钮（`Text` + `bindMenu`），`@State rate`，菜单项
      0.5/1/1.5/2，选中项高亮；按钮文案 `formatRate()`。
- [x] 2. 打开播放器时若已有记忆倍速，准备完成后自动应用。

## 3 验收

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 底部出现倍速按钮，默认 `1×` | ✅ 真机截图 q2.png |
| 2 | 菜单可展开，含 0.5×/1×/1.5×/2×，当前项高亮 | ✅ 真机截图 q6c.png（深色底，当前 `1×` 强调色） |
| 3 | 选 2× 后按钮变 `2×`，倍速真实生效 | ✅ 截图 q7c.png（按钮变 `2×`）+ 日志 `setRate ok rate=2` / `playbackRateDone rate=2`（官方事件确认生效）；⚠️ 逐帧节奏对比未做（素材只有 2s，且真机截图为整屏快照，延迟大于素材时长） |
| 4 | 切回 1× 恢复正常速度 | ⚠️ 同一菜单逻辑，未单独点测（只验证了 2× 分支） |
| 5 | 暂停/播放、seek 后倍速保持 | ⚠️ 未点测；代码层面 AVPlayer 的 playbackRate 与 pause/seek 独立，且 `prepared` 会补设 |

## 4 已知偏差

- 未做 `playbackRateDone` 失败回滚（失败仅日志 + UI 保持选择值）；
- 倍速不跨应用重启持久化（官方也只在播放器会话内）。

## 5 验证记录（2026-12-17）

### 5.1 顺带修掉的既有缺陷（重要）

加倍速按钮时发现**播放器底部控制区整个不可见**（Slider、播放/暂停、关闭都不在窗口内）：
`uitest dumpLayout` 里连节点都没有 —— 不是绘制问题，是**被挤出了容器**。

根因：视频层用 `XComponent(SURFACE)` + **`height('100%')` / `layoutWeight(1)`**。
XComponent 的 surface 会把自身撑到「窗口高度」，外层 Stack/Column 随之被撑高，
排在它后面的控制区就被顶到窗口外（实测视频区 1222vp 高、控制区起始 y=1702，窗口底 1724）。

修法：**不要给 XComponent 所在容器用百分比高度或 layoutWeight**。
- 根 Column 加 `.onAreaChange` 取面板高度 `paneH`；
- 视频区 `.height(paneH - 56(顶栏) - 96(控制区))`，`paneH<=0` 时给 320 占位；
- 控制区回到 Column 正常纵向排列（不再叠在视频上）。

修复后 q2.png：进度条 + 播放钮 + `已播完 · 0:02` + `1×` + `关闭` 全部可见。

### 5.2 倍速本身

- `setPlaybackRate`（API 20+，API 26 取值 [0.125, 8.0]）→ 支持 0.5/1/1.5/2 任意值；
  `setSpeed(PlaybackSpeed)` 枚举没有 1.5×，故不用。
- 状态门禁：仅 prepared/playing/paused/completed 调用；其它态只记 `rate`，
  在 `prepared` 回调里补设（`setRate reapply on prepared`），保证换片/重开沿用上次选择。
- 生效确认：`on('playbackRateDone')`，实测 `playbackRateDone rate=2`。
- 菜单默认浅色主题（浅底 + 白字几乎看不清），显式 `.backgroundColor('#262626')` 深色底。

### 5.3 遗留

- 逐帧节奏对比（建议素材 ≥10s）；1× 回切与暂停/seek 后保持的真机点测；
- 倍速不跨进程持久化（官方亦无）。
